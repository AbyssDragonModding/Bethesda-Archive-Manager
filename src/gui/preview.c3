<*
 Preview: the selected texture (.dds) or model (.nif) is shown in the details panel.

 The texture is read and decoded on the task pool, from the smallest mip
 level that still fills the preview (a 4K texture with mipmaps decodes a
 512 × 512 level, not the 4K one), then shrunk if needed. Transparent
 pixels are drawn over a checkerboard (textures::view_pixel); the large
 preview can also hide the alpha or show it alone, as in Bethesda's textures
 it is often a specular or gloss mask. A newer selection makes older results stale; they
 are dropped when they arrive.

 A model is read (bam::meshes) and drawn on the task pool too, lit as in
 the large preview (smooth normals, normal maps; Starfield physically based).
 Its triangles are kept while it is shown: dragging over the preview turns
 it, drawn again at each move by the UI thread with the pool's workers (in
 bands; one sample a pixel while dragging, smooth again when let go). A double click on the preview (texture or
 model) opens the large preview (preview_dialog.c3).
 It is shown plain first; the same task then looks for its textures in the
 model's Data folder (meshes::load_textures: the first time in a folder takes
 a moment), then its lighting maps (meshes::load_maps), and hands them over
 to be drawn on it (preview_textures_done).

 An archive being read for a preview is pinned (archive_in_use), so the
 cache cannot close it under the task.
*>
module bam::gui;
import std::io, std::io::file, std::collections::list, std::math;
import raven;
import bam::formats, bam::formats::dds, bam::core::threading, bam::core::jobs, bam::textures, bam::diagnostics, bam::meshes;

<* Longest side of the preview, in pixels. *>
const uint PREVIEW_MAX = 512;
<* Squares of the checkerboard behind transparent pixels, in preview pixels. *>
const uint PREVIEW_CHECKER = 16;
<* Side of a model's preview, in pixels (drawn at twice that and averaged down). *>
const uint MODEL_SIZE = 384;
const float[3] MODEL_COLOR = { 0.80f, 0.82f, 0.88f };
const float TURN_SPEED = 0.01f;      // radians per pixel dragged

struct PreviewTask @private
{
	int generation;
	Archive* archive;  // null: `file` is a file on disk (a project)
	sz index;
	String file;       // heap copy
	String name;       // its path in the archive or project (heap)
	bool model;        // a .nif
	String data_dir;   // a model: where its textures are looked for (heap; "" unknown)
	// the result
	Mesh mesh;         // a model: its triangles (handed to the shown model)
	char[] rgba;       // heap
	uint width;
	uint height;
}

int preview_generation @private;
String preview_key @private;            // what is shown or being loaded ("" none)
Texture preview_texture @private;

// the model on show: what dragging turns
bool model_shown @private;
Mesh model_mesh @private;
meshes::Bounds model_bounds @private;
float model_yaw @private;
float model_pitch @private;
char[] model_pixels @private;          // MODEL_SIZE² RGBA
bool model_dragging @private;
uint model_textures @private;          // found
uint model_textures_wanted @private;   // named by the model
float drag_last_x @private;            // window coordinates of the last drag event
float drag_last_y @private;
bool preview_events_set @private;
List{Archive*} preview_pins @private;   // archives read by preview tasks

<* What the preview shows, for the large preview: its source and name (heap; cleared when hidden). *>
struct ShownPreview
{
	bool shown;
	bool model;
	Archive* archive;   // null: `file` is on disk
	sz index;
	String file;
	String name;
	String data_dir;
}
ShownPreview shown_preview;

fn void clear_shown_preview() @private
{
	if (shown_preview.file.len) free(shown_preview.file.ptr);
	if (shown_preview.name.len) free(shown_preview.name.ptr);
	if (shown_preview.data_dir.len) free(shown_preview.data_dir.ptr);
	shown_preview = {};
}

<* The model on show in the details panel (null: none). *>
fn Mesh* shown_model() => model_shown ? &model_mesh : null;

fn uint shown_model_textures() => model_textures;
fn uint shown_model_textures_wanted() => model_textures_wanted;

fn bool preview_pinned(Archive* a)
{
	foreach (p : preview_pins) if (p == a) return true;
	return false;
}

<* Shows the preview of the focused node, or hides it when it is not a texture. *>
fn void render_preview(raven::Image image, Model* m)
{
	if (!preview_pins.allocator) preview_pins.init(mem);
	if (!preview_events_set)
	{
		image.set_hit_testable(true);
		image.set_event_callback(&preview_event, null);
		preview_events_set = true;
	}
	String key = "";
	PreviewTask* task = null;
	if (m.focus > 0 && m.focus < m.tree.len() && !m.tree.is_folder(m.focus))
	{
		sz entry = m.tree.node(m.focus).entry;
		String path = m.item_path(entry).to_lower_tcopy();
		bool model = path.ends_with(".nif");
		if (model || path.ends_with(".dds"))
		{
			task = mem::new(PreviewTask);
			task.model = model;
			task.name = m.item_path(entry).copy(mem);
			if (m.mode == ARCHIVE)
			{
				ExtractItem r = m.ref(entry);
				task.archive = r.archive;
				task.index = r.index;
				key = string::tformat("%s|%d", r.archive.file_path, r.index);
				if (model) task.data_dir = m.model_data_dir(entry);
			}
			else
			{
				task.file = m.project.location(m.project.files.get_ref(entry), mem);
				key = task.file;
				if (model) task.data_dir = m.model_data_dir(entry);
			}
		}
	}
	if (key == preview_key)
	{
		if (task)
		{
			if (task.file.len) free(task.file.ptr);
			if (task.name.len) free(task.name.ptr);
			if (task.data_dir.len) free(task.data_dir.ptr);
			free(task);
		}
		return;
	}
	if (preview_key.len) free(preview_key.ptr);
	preview_key = key.len ? key.copy(mem) : "";
	preview_generation++;
	if (!task)
	{
		drop_model();
		clear_shown_preview();
		image.set_visibility(Visibility.COLLAPSED);
		return;
	}
	// the previous image stays until this one is ready (no flicker while browsing)
	task.generation = preview_generation;
	if (task.archive) preview_pins.push(task.archive);
	if (task.model && m.mode == PROJECT) m.share_project_files();   // its textures may be the project's own
	threading::pool().submit(&preview_work, task);
}

fn void preview_work(void* ctx, sz unused) @private
{
	PreviewTask* t = ctx;
	TextureJob* job = null;
	if (t.generation == preview_generation)   // not stale already (a plain read: at worst one wasted decode)
	{
		@pool()
		{
			if (t.model)
			{
				if (catch err = preview_model(t)) diagnostics::log_info(string::tformat("model preview: %s", meshes::describe(err)));
				job = texture_job_for(t);
			}
			else
			{
				if (catch err = preview_decode(t)) diagnostics::log_info(string::tformat("preview: %s", err));
			}
		};
	}
	raven::task_post(&preview_done, t);   // `t` belongs to the UI thread from here
	if (!job) return;
	if (job.generation == preview_generation)
	{
		@pool()
		{
			job.found = meshes::load_textures(&job.textures, job.data_dir, null);
			job.maps = meshes::load_maps(&job.textures, job.data_dir, null);
			foreach (&p : job.textures.parts) if (p.material_alpha || p.material_effect || p.material_tint || p.material_look) job.alpha = true;
		};
	}
	raven::task_post(&preview_textures_done, job);
}

<* The textures a shown model waits for: their names as parts of a mesh of their own. *>
struct TextureJob @private
{
	int generation;
	String data_dir;     // heap
	Mesh textures;       // parts: one per texture name; images: what was found
	uint wanted;
	uint found;
	uint maps;           // lighting maps found
	bool alpha;          // material files gave alpha settings
}

fn TextureJob* texture_job_for(PreviewTask* t) @private
{
	if (!t.rgba.len || !t.data_dir.len) return null;
	uint wanted = meshes::texture_count(&t.mesh);
	if (!wanted) return null;
	TextureJob* job = mem::new(TextureJob);
	job.generation = t.generation;
	job.data_dir = t.data_dir.copy(mem);
	job.wanted = wanted;
	job.textures.init(mem);
	job.textures.pbr = t.mesh.pbr;
	foreach (&p : t.mesh.parts)
	{
		String key = p.key();
		if (!key.len) continue;
		bool listed;
		foreach (&q : job.textures.parts) if (q.key() == key) listed = true;
		if (listed) continue;
		// the texture (else the material) names the part; the material, normal map and other maps lead to the lighting maps
		job.textures.parts.push(p.copy_for_maps(mem));
	}
	return job;
}

<* UI thread: puts the textures found on the model, if it's still the one shown. *>
fn void preview_textures_done(void* ctx) @private
{
	TextureJob* job = ctx;
	defer
	{
		job.textures.free();
		free(job.data_dir.ptr);
		free(job);
	}
	if (job.generation != preview_generation || !model_shown) return;
	foreach (&p : job.textures.parts)
	{
		if (p.material_alpha) model_mesh.set_alpha(p.material, p.alpha_settings());
		if (p.material_tint) model_mesh.set_vertex_use(p.material, p.vertex_use);
		if (p.material_effect) model_mesh.set_effect(p.material, { p.effect_color, p.falloff, p.falloff_params });
		if (p.material_look) model_mesh.set_look(p.material, p.look);
		// the pixels move over (same allocator, mem)
		if (p.image >= 0)
		{
			Picture* pic = &job.textures.images[p.image];
			if (pic.rgba.len) model_mesh.attach(p.key(), *pic);
			*pic = {};
		}
		foreach (kind : LightMap::values) move_model_map(&job.textures, p, p.map(kind), kind);
	}
	model_textures = job.found;
	model_textures_wanted = job.wanted;
	if (job.found || job.maps || job.alpha) redraw_model();
	set_model_tooltip();
	big_preview_textures_changed();
}

fn void move_model_map(Mesh* from, Part* p, int index1, LightMap kind) @private
{
	if (index1 <= 0) return;
	Picture* pic = &from.images[(sz)index1 - 1];
	if (pic.rgba.len) model_mesh.attach_map(p.key(), kind, *pic);
	*pic = {};
}

<* The folder holding `file` (tmem; "" none). *>
fn String parent_dir(String file) @private
{
	for (sz i = file.len - 1; i >= 0; i--)
	{
		if (file[i] == '\\' || file[i] == '/') return file[:i].tcopy();
	}
	return "";
}

<* The Data folder of a loose model: the part of its path before "meshes" ("" none). *>
fn String data_dir_of(String file) @private
{
	String lower = file.to_lower_tcopy();
	char[] c = (char[])lower;
	foreach (&ch : c) if (*ch == '/') *ch = '\\';
	sz? at = lower.rindex_of("\\meshes\\");
	if (catch at) return "";
	return file[:at].tcopy();
}

fn void? preview_decode(PreviewTask* t) @private
{
	char[] bytes = t.archive ? t.archive.read(tmem, t.index)! : file::load(tmem, t.file)!;
	textures::Image img = textures::decode_for_view(bytes, PREVIEW_MAX, tmem)!;
	uint w = img.width;
	uint h = img.height;

	// shrink to PREVIEW_MAX (a texture without mipmaps), nearest pixel
	uint step = 1;
	while (math::max(w, h) / step > PREVIEW_MAX) step *= 2;
	uint ow = math::max(1u, w / step);
	uint oh = math::max(1u, h / step);
	char[] out = mem::new_array(char, (sz)ow * oh * 4);
	for (uint y = 0; y < oh; y++)
	{
		for (uint x = 0; x < ow; x++)
		{
			sz s = ((sz)(y * step) * w + (sz)(x * step)) * 4;
			sz d = ((sz)y * ow + x) * 4;
			textures::view_pixel(&img.px[s], &out[d], x, y, BLEND, PREVIEW_CHECKER);
		}
	}
	t.rgba = out;
	t.width = ow;
	t.height = oh;
}

<* Reads a model and draws it from the first view. *>
fn void? preview_model(PreviewTask* t) @private
{
	char[] bytes = t.archive ? t.archive.read(tmem, t.index)! : file::load(tmem, t.file)!;
	meshes::GeometrySource src = { t.data_dir, t.archive };   // Starfield: its .mesh files
	Mesh mesh = meshes::load(bytes, mem, &meshes::read_geometry, &src)!;
	if (!mesh.triangle_count())
	{
		mesh.free();
		return;
	}
	mesh.compute_shading();
	meshes::Bounds b = meshes::bounds(&mesh);
	char[] out = mem::new_array(char, (sz)MODEL_SIZE * MODEL_SIZE * 4);
	// on a pool worker: it and the others
	draw_model(&mesh, &b, meshes::default_view(), out, 2, (uint)threading::pool().worker_count());
	t.mesh = mesh;
	t.rgba = out;
	t.width = MODEL_SIZE;
	t.height = MODEL_SIZE;
}

fn void drop_model() @private
{
	if (!model_shown) return;
	model_mesh.free();
	model_shown = false;
	model_dragging = false;
}

<* Dragging over a model's preview turns it; a double click opens the large preview. *>
fn CInt preview_event(Id widget, Event* event, void* user_data) @private
{
	if (event.type == EventType.MOUSE_DOWN && event.button == MouseButton.LEFT && event.clicks == 2 && shown_preview.shown)
	{
		model_dragging = false;
		open_big_preview();
		return raven::TRUE;
	}
	if (!model_shown) return raven::FALSE;
	switch (event.type)
	{
		case EventType.MOUSE_DOWN:
			if (event.button != MouseButton.LEFT) return raven::FALSE;
			model_dragging = true;
			drag_last_x = event.x;
			drag_last_y = event.y;
			return raven::TRUE;
		case EventType.MOUSE_MOVE:
			if (!model_dragging) return raven::FALSE;
			model_yaw += (event.x - drag_last_x) * TURN_SPEED;
			model_pitch = math::clamp(model_pitch + (event.y - drag_last_y) * TURN_SPEED, -1.55f, 1.55f);
			drag_last_x = event.x;
			drag_last_y = event.y;
			redraw_model();
			return raven::TRUE;
		case EventType.MOUSE_UP:
			bool was_dragging = model_dragging;
			model_dragging = false;
			if (was_dragging) redraw_model();   // smooth again
			return raven::TRUE;
		default:
			return raven::FALSE;
	}
}

<* Draws a model the details panel's way: lit, in bands on `threads` threads. *>
fn void draw_model(Mesh* m, meshes::Bounds* b, meshes::View v, char[] out, uint samples, uint threads) @private
{
	meshes::Shading shading = m.pbr ? meshes::Shading.PBR : meshes::Shading.LIT;
	meshes::render_rect(m, b, v, MODEL_SIZE, MODEL_SIZE, out, MODEL_COLOR, samples, shading, threads);
}

<* UI thread: draws the shown model at its view, with the pool's workers (one sample a pixel while dragging). *>
fn void redraw_model() @private
{
	draw_model(&model_mesh, &model_bounds, meshes::turntable(model_yaw, model_pitch), model_pixels, model_dragging ? 1 : 2, (uint)threading::pool().worker_count() + 1);
	preview_texture.update(model_pixels.ptr, (CInt)MODEL_SIZE, (CInt)MODEL_SIZE);
	view.preview.invalidate();
}

<* UI thread: shows a finished preview, unless a newer one was asked for. *>
fn void preview_done(void* ctx) @private
{
	PreviewTask* t = ctx;
	defer
	{
		if (t.rgba.len) free(t.rgba.ptr);
		if (t.file.len) free(t.file.ptr);
		if (t.name.len) free(t.name.ptr);
		if (t.data_dir.len) free(t.data_dir.ptr);
		t.mesh.free();      // unless handed to the shown model below
		free(t);
	}
	if (t.archive)
	{
		foreach (i, p : preview_pins)
		{
			if (p != t.archive) continue;
			preview_pins.remove_at(i);
			break;
		}
		close_unused_archives();
	}
	if (t.generation != preview_generation) return;
	raven::Image image = view.preview;
	drop_model();
	clear_shown_preview();
	if (!t.rgba.len)
	{
		image.set_visibility(Visibility.COLLAPSED);
		return;
	}
	Texture? tex = raven::texture_create_from_pixels(t.rgba.ptr, (CInt)t.width, (CInt)t.height);
	if (catch tex)
	{
		image.set_visibility(Visibility.COLLAPSED);
		return;
	}
	shown_preview = {
		.shown = true,
		.model = t.model,
		.archive = t.archive,
		.index = t.index,
		.file = t.file.len ? t.file.copy(mem) : "",
		.name = t.name.len ? t.name.copy(mem) : "",
		.data_dir = t.data_dir.len ? t.data_dir.copy(mem) : "",
	};
	image.set_texture(tex);
	if (preview_texture) preview_texture.destroy();
	preview_texture = tex;
	image.set_visibility(Visibility.VISIBLE);
	if (t.model)
	{
		model_mesh = t.mesh;
		t.mesh = {};
		model_shown = true;
		model_bounds = meshes::bounds(&model_mesh);
		model_yaw = meshes::DEFAULT_YAW;
		model_pitch = meshes::DEFAULT_PITCH;
		if (!model_pixels.len) model_pixels = mem::new_array(char, (sz)MODEL_SIZE * MODEL_SIZE * 4);
		model_textures = 0;
		model_textures_wanted = 0;
		set_model_tooltip();
	}
	else
	{
		image.set_tooltip("Double click for a large view.");
	}
}

fn void set_model_tooltip() @private
{
	@pool()
	{
		String textures = "";
		if (model_textures_wanted)
		{
			textures = model_textures == model_textures_wanted
				? string::tformat(", %d %s", model_textures, model_textures == 1 ? "texture" : "textures")
				: string::tformat(", %d of %d textures found", model_textures, model_textures_wanted);
		}
		String partial = model_mesh.partial ? " Some of its parts couldn't be read." : "";
		view.preview.set_tooltip(string::tformat("%s triangles%s.%s Drag to turn the model, double click for a large view.",
			group_digits(model_mesh.triangle_count()), textures, partial).zstr_tcopy());
	};
}

fn String group_digits(sz n) @private
{
	String s = string::tformat("%d", n);
	if (s.len <= 3) return s;
	DString out = dstring::temp();
	foreach (i, c : s)
	{
		if (i && (s.len - i) % 3 == 0) out.append(',');
		out.append(c);
	}
	return out.str_view();
}
