<*
 The large preview (resources/ui/preview_dialog.xml): opens on a double
 click on the preview of the details panel, as a popup centred on the main
 window (a click outside it closes it, as Esc and its ✕ do).

 A texture is decoded again on the task pool, larger (up to BIG_TEXTURE),
 and shown fitted to the stage. The wheel zooms about the pointer, a drag
 moves the zoomed texture: both only change the part of the texture the
 Image shows (Image.set_region), so they cost nothing. A texture with alpha
 is shown over a checkerboard; its Alpha button (or A) cycles that, the
 colour alone, and the alpha alone (big_alpha_view, kept between openings).

 A model is copied from the details panel (it keeps its own), then drawn at
 the stage's size on the task pool, never on the UI thread: one drawing at a
 time, the newest view next. While the view moves it is drawn at one sample
 a pixel (quick); once it rests, once more at two (smooth edges). Left drag
 turns it freely (both axes), right or middle drag moves it, the wheel zooms
 about the pointer; R, Home or a double click bring back the first view.
 The model's textures are looked for again at a larger size (BIG_MODEL_TEXTURE)
 and put on it when they arrive, with the maps lighting needs (normal maps;
 for Starfield roughness and metalness too).

 The model is drawn lit, with smooth normals and its normal maps,
 physically based for Starfield (raster.c3, Shading), in bands on the task
 pool's threads.

 open_big_model opens any mesh the same way: Preview All (preview_all.c3)
 shows several models merged into one. A model's view cube (view_cube.c3)
 sits in the stage's top right corner and picks the side it is seen from.

 Esc, ✕ or a click outside closes it; a drawing still under way is dropped
 when it ends. The popup keeps its content, so it is destroyed once closed.
*>
module bam::gui;
import std::io, std::io::file, std::math;
import raven;
import bam::formats, bam::formats::dds, bam::core::threading, bam::textures, bam::diagnostics, bam::meshes;

const char[] PREVIEW_DIALOG_XML = $embed("../../resources/ui/preview_dialog.xml");
const String[*] PREVIEW_DIALOG_NAMES = { "title", "info", "alpha", "reset", "close", "stage", "image", "hint" };

const uint BIG_TEXTURE = 2048;          // longest side a texture is decoded at
const uint BIG_MODEL_TEXTURE = 1024;    // a model's textures, in the large view
const uint BIG_RENDER_MAX = 2200;       // longest side a model is drawn at (pixels)
const float BIG_TURN_SPEED = 0.008f;    // radians per logical unit dragged
const float BIG_ZOOM_STEP = 1.18f;      // per wheel line
const float BIG_ZOOM_MIN = 0.2f;
const float BIG_ZOOM_MAX = 40.0f;
const float TEX_ZOOM_MAX = 32.0f;

enum DragKind : char
{
	NONE,
	TURN,
	MOVE,
}

struct BigPreview
{
	bool open;
	int generation;          // a new one at each opening and closing: older results are dropped
	bool model;
	Widget card;
	raven::Image image;
	Label info;
	Label hint;
	float stage_w;           // logical units
	float stage_h;
	float scale;             // pixels per logical unit
	Texture texture;         // what the image shows (ours)
	uint tex_w;              // its size in pixels
	uint tex_h;
	char[] pixels;           // the decoded texture, straight alpha (heap), as shown at `shown_w` × `shown_h`
	uint shown_w;
	uint shown_h;
	Button alpha;            // shown for a texture with alpha: cycles big_alpha_view
	// a texture: the part shown (UV)
	float zoom;
	float u0;
	float v0;
	// a model
	Mesh mesh;
	meshes::Bounds bounds;
	meshes::View view;
	uint render_w;
	uint render_h;
	bool rendering;          // a drawing is under way (it reads `mesh`)
	bool dirty;              // the view changed since that drawing started
	bool smooth;             // the last drawing finished was the smooth one
	bool free_after_render;  // closed while drawing: the mesh goes when it ends
	Mesh pending;            // larger textures that arrived while drawing
	uint textures_found;
	uint textures_wanted;
	uint maps_found;         // normal, roughness and metalness maps on the model
	String data_dir;         // where its textures are looked for (heap; "" none)
	Custom cube;             // the view cube (a model): click a face, edge or corner to look from there
	bool has_cube;
	bool cube_hovering;
	int[3] cube_hover;       // the direction under the pointer (meshes::cube_pick)
	bool follows_details;    // the details panel's model (its textures arriving there count)
	// dragging
	DragKind drag;
	float last_x;
	float last_y;
}

BigPreview big;
<* How the large preview shows alpha; kept from one opening to the next. *>
AlphaView big_alpha_view = BLEND;
const uint BIG_CHECKER = 32;            // checkerboard squares, in texture pixels as shown

<* Opens the large preview of what the details panel shows. *>
fn void open_big_preview()
{
	// (a drawing for an earlier opening still under way reads `big.mesh`: wait for it)
	if (big.open || big.rendering || !view.window || !shown_preview.shown) return;
	if (shown_preview.archive && !archive_is_open(shown_preview.archive)) return;
	if (shown_preview.model)
	{
		Mesh* shown = shown_model();
		if (!shown) return;
		open_big_model(shown.copy(mem), shown_preview.name, shown_preview.data_dir, shown_model_textures(), shown_model_textures_wanted());
		big.follows_details = big.open;
		return;
	}
	if (!begin_big_card(shown_preview.name, false)) return;
	@pool()
	{
		big.info.set_text("Loading…");
		big.hint.set_text("Wheel: zoom · drag: move · R or double click: whole texture · Esc: close");
	};
	start_big_texture();
	show_big_card();
}

<*
 Opens the large preview of `mesh` (taken over: freed when the preview
 closes, or now if it cannot open), titled `title`. Its textures are looked
 for, larger, in `data_dir` ("" none); `found` of `wanted` are on it already.
*>
fn void open_big_model(Mesh mesh, String title, String data_dir, uint found, uint wanted)
{
	if (big.open || big.rendering || !view.window || !begin_big_card(title, true))
	{
		mesh.free();
		return;
	}
	big.mesh = mesh;
	big.mesh.compute_shading();
	big.bounds = meshes::bounds(&big.mesh);
	big.view = meshes::default_view();
	big.data_dir = data_dir.len ? data_dir.copy(mem) : "";
	big.textures_found = found;
	big.textures_wanted = wanted;
	big.render_w = (uint)math::min((float)BIG_RENDER_MAX, big.stage_w * big.scale);
	big.render_h = (uint)math::min((float)BIG_RENDER_MAX, big.stage_h * big.scale);
	big.hint.set_text("Left drag: turn · right or middle drag: move · wheel: zoom · cube: pick a side · R or double click: first view · Esc: close");
	big.image.set_cursor(Cursor.MOVE);
	set_big_model_info();
	show_view_cube();
	request_big_render();
	start_big_textures();
	show_big_card();
}

<* Makes the card of the large preview (not shown yet: show_big_card). *>
fn bool begin_big_card(String title, bool is_model) @private
{
	Widget? card = load_template(PREVIEW_DIALOG_XML);
	if (catch card) return false;
	big = { .open = true, .generation = big.generation + 1, .model = is_model, .card = card, .zoom = 1 };
	big.image = child(card, "image", raven::Image);
	big.info = child(card, "info", Label);
	big.hint = child(card, "hint", Label);
	big.alpha = child(card, "alpha", Button);
	// the ✕ turns red under the pointer, as a window's close button does
	Widget close = child(card, "close", Widget);
	close.set_color(ColorRole.CONTROL_HOVERED, 0.910f, 0.067f, 0.137f, 1);
	close.set_color(ColorRole.CONTROL_PRESSED, 0.945f, 0.439f, 0.478f, 1);

	// the stage: most of the window
	CInt ww;
	CInt wh;
	view.window.get_size(&ww, &wh);
	big.stage_w = math::max(480.0f, (float)ww * 0.84f);
	big.stage_h = math::max(320.0f, (float)wh * 0.80f - 120.0f);
	big.scale = math::max(1.0f, view.window.get_scale());
	child(card, "stage", Widget).set_size(big.stage_w, big.stage_h);
	big.image.set_size(big.stage_w, big.stage_h);
	big.image.set_hit_testable(true);
	big.image.set_focusable(true);
	big.image.set_event_callback(&big_event, null);
	@pool()
	{
		child(card, "title", Label).set_text(title.zstr_tcopy());
	};
	return true;
}

<* Opens the card made by begin_big_card, centred on the window. *>
fn void show_big_card() @private
{
	Widget card = big.card;
	CInt ww;
	CInt wh;
	view.window.get_size(&ww, &wh);
	// its own background (a popup draws none), centred on the window
	float r;
	float g;
	float b;
	float a;
	raven::theme_get_color(ColorRole.POPUP, &r, &g, &b, &a);
	Border frame = (Border)card;
	frame.set_background(r, g, b, 1);
	frame.set_corner_radius(10, 10, 10, 10);
	frame.set_shadow(24, 0, 6);
	float cw;
	float ch;
	card.get_desired_size(&cw, &ch);
	if (cw <= 0 || ch <= 0)
	{
		cw = big.stage_w + 32;
		ch = big.stage_h + 120;
	}
	float x = math::max(0.0f, ((float)ww - cw) / 2);
	float y = math::max(0.0f, ((float)wh - ch) / 2);
	raven::popup_open(view.window, card, x, y, &on_big_preview_closed, null);
	big.image.focus();
}

fn bool archive_is_open(Archive* a) @private
{
	foreach (o : model.open) if (o == a) return true;
	return false;
}

fn void on_big_preview_closed(Id content, CInt result, void* user_data)
{
	// a popup keeps its content: destroyed after this callback, not inside it
	raven::task_post(&destroy_big_card, (void*)(uptr)content);
	big.open = false;
	big.generation++;
	if (big.texture)
	{
		big.texture.destroy();
		big.texture = {};
	}
	if (big.pixels.len) free(big.pixels.ptr);
	big.pixels = {};
	big.pending.free();
	if (big.data_dir.len) free(big.data_dir.ptr);
	big.data_dir = "";
	hide_view_cube();
	if (big.rendering)
	{
		big.free_after_render = true;    // the drawing under way still reads it
	}
	else
	{
		big.mesh.free();
	}
}

fn void destroy_big_card(void* content) @private
{
	((Widget)(Id)(uptr)content).destroy();
}

<* Actions of the large preview. *>
fn bool on_big_preview_action(Id sender, String action)
{
	switch (action)
	{
		case "big.reset":
			reset_big_view();
			if (big.open) big.image.focus();
		case "big.close":
			raven::popup_close(sender, 0);
		case "big.alpha":
			cycle_big_alpha();
			if (big.open) big.image.focus();
		default:
			return false;
	}
	return true;
}

fn void reset_big_view() @private
{
	if (!big.open) return;
	if (big.model)
	{
		big.view = meshes::default_view();
		request_big_render();
	}
	else
	{
		big.zoom = 1;
		big.u0 = 0;
		big.v0 = 0;
		apply_big_region();
	}
}

// ---------------------------------------------------------------- input

fn CInt big_event(Id widget, Event* event, void* user_data) @private
{
	if (!big.open) return raven::FALSE;
	switch (event.type)
	{
		case EventType.MOUSE_DOWN:
			big.image.focus();
			if (event.button == MouseButton.LEFT && event.clicks == 2)
			{
				big.drag = NONE;
				reset_big_view();
				return raven::TRUE;
			}
			if (event.button == MouseButton.LEFT)
			{
				big.drag = big.model ? TURN : MOVE;
			}
			else if (event.button == MouseButton.RIGHT || event.button == MouseButton.MIDDLE)
			{
				big.drag = MOVE;
			}
			else
			{
				return raven::FALSE;
			}
			big.last_x = event.x;
			big.last_y = event.y;
			return raven::TRUE;
		case EventType.MOUSE_MOVE:
			if (big.drag == NONE) return raven::FALSE;
			float dx = event.x - big.last_x;
			float dy = event.y - big.last_y;
			big.last_x = event.x;
			big.last_y = event.y;
			if (dx == 0 && dy == 0) return raven::TRUE;
			if (big.model)
			{
				if (big.drag == TURN)
				{
					big.view.turn(dx * BIG_TURN_SPEED, dy * BIG_TURN_SPEED);
				}
				else
				{
					float side = math::min(big.stage_w, big.stage_h);
					big.view.pan_x += dx / side;
					big.view.pan_y += dy / side;
				}
				request_big_render();
			}
			else
			{
				move_big_texture(dx, dy);
			}
			return raven::TRUE;
		case EventType.MOUSE_UP:
			if (big.drag == NONE) return raven::FALSE;
			big.drag = NONE;
			return raven::TRUE;
		case EventType.MOUSE_WHEEL:
			if (event.wheel_y == 0) return raven::FALSE;
			float f = math::pow(BIG_ZOOM_STEP, event.wheel_y);
			if (big.model)
			{
				zoom_big_model(f, event.local_x, event.local_y);
			}
			else
			{
				zoom_big_texture(f, event.local_x, event.local_y);
			}
			return raven::TRUE;
		case EventType.KEY_DOWN:
			switch (event.key)
			{
				case Key.R:
				case Key.HOME:
				case Key.KP_0:
					reset_big_view();
				case Key.A:
					if (!big.pixels.len) return raven::FALSE;
					cycle_big_alpha();
				case Key.KP_ADD:
					if (big.model) { zoom_big_model(BIG_ZOOM_STEP, big.stage_w / 2, big.stage_h / 2); } else { zoom_big_texture(BIG_ZOOM_STEP, big.stage_w / 2, big.stage_h / 2); }
				case Key.KP_SUBTRACT:
					if (big.model) { zoom_big_model(1 / BIG_ZOOM_STEP, big.stage_w / 2, big.stage_h / 2); } else { zoom_big_texture(1 / BIG_ZOOM_STEP, big.stage_w / 2, big.stage_h / 2); }
				default:
					return raven::FALSE;    // Esc: the popup closes
			}
			return raven::TRUE;
		default:
			return raven::FALSE;
	}
}

<* Zooms by `f`, keeping the point under the pointer (local coordinates of the stage) where it is. *>
fn void zoom_big_model(float f, float x, float y) @private
{
	float zoom = math::clamp(big.view.zoom * f, BIG_ZOOM_MIN, BIG_ZOOM_MAX);
	f = zoom / big.view.zoom;
	float side = math::min(big.stage_w, big.stage_h);
	float px = (x - big.stage_w / 2) / side;
	float py = (y - big.stage_h / 2) / side;
	big.view.pan_x = px - (px - big.view.pan_x) * f;
	big.view.pan_y = py - (py - big.view.pan_y) * f;
	big.view.zoom = zoom;
	request_big_render();
}

// ---------------------------------------------------------------- a texture

<* Where the texture is drawn in the stage (Stretch="Fit"): offset and size in logical units. *>
fn float[4] big_texture_rect() @private
{
	if (!big.tex_w || !big.tex_h) return { 0, 0, big.stage_w, big.stage_h };
	float aspect = (float)big.tex_w / (float)big.tex_h;
	float w = big.stage_w;
	float h = big.stage_h;
	if (w / h > aspect) { w = h * aspect; } else { h = w / aspect; }
	return { (big.stage_w - w) / 2, (big.stage_h - h) / 2, w, h };
}

fn void zoom_big_texture(float f, float x, float y) @private
{
	if (!big.tex_w) return;
	float zoom = math::clamp(big.zoom * f, 1.0f, TEX_ZOOM_MAX);
	float[4] r = big_texture_rect();
	float span = 1 / big.zoom;
	float fx = math::clamp((x - r[0]) / r[2], 0.0f, 1.0f);
	float fy = math::clamp((y - r[1]) / r[3], 0.0f, 1.0f);
	float u = big.u0 + fx * span;
	float v = big.v0 + fy * span;
	big.zoom = zoom;
	span = 1 / zoom;
	big.u0 = u - fx * span;
	big.v0 = v - fy * span;
	apply_big_region();
}

fn void move_big_texture(float dx, float dy) @private
{
	if (big.zoom <= 1) return;
	float[4] r = big_texture_rect();
	float span = 1 / big.zoom;
	big.u0 -= dx / r[2] * span;
	big.v0 -= dy / r[3] * span;
	apply_big_region();
}

fn void apply_big_region() @private
{
	float span = 1 / big.zoom;
	big.u0 = math::clamp(big.u0, 0.0f, 1 - span);
	big.v0 = math::clamp(big.v0, 0.0f, 1 - span);
	big.image.set_region(big.u0, big.v0, big.u0 + span, big.v0 + span);
	if (big.tex_w)
	{
		@pool()
		{
			String zoom = big.zoom > 1.001f ? string::tformat(" · zoom %d%%", (int)(big.zoom * 100 + 0.5f)) : "";
			big.info.set_text(string::tformat("%d × %d pixels%s", big.tex_w, big.tex_h, zoom).zstr_tcopy());
		};
	}
}

struct BigTextureTask @private
{
	int generation;
	Archive* archive;
	sz index;
	String file;       // heap
	char[] rgba;       // the result (heap), straight alpha
	bool alpha;        // some pixel is transparent
	uint width;
	uint height;
	uint full_width;
	uint full_height;
}

fn void start_big_texture() @private
{
	BigTextureTask* t = mem::new(BigTextureTask);
	t.generation = big.generation;
	t.archive = shown_preview.archive;
	t.index = shown_preview.index;
	t.file = shown_preview.file.len ? shown_preview.file.copy(mem) : "";
	if (t.archive) preview_pins.push(t.archive);
	threading::pool().submit(&big_texture_work, t);
}

fn void big_texture_work(void* ctx, sz unused) @private
{
	BigTextureTask* t = ctx;
	if (t.generation == big.generation)
	{
		@pool()
		{
			if (catch err = big_texture_decode(t)) diagnostics::log_info(string::tformat("large preview: %s", err));
		};
	}
	raven::task_post(&big_texture_done, t);
}

fn void? big_texture_decode(BigTextureTask* t) @private
{
	char[] bytes = t.archive ? t.archive.read(tmem, t.index)! : file::load(tmem, t.file)!;
	DdsInfo info = dds::parse(bytes)!;
	textures::Image img = textures::decode_for_view(bytes, BIG_TEXTURE, tmem)!;
	// a texture without mipmaps: shrink it (nearest) to BIG_TEXTURE
	uint step = 1;
	while (math::max(img.width, img.height) / step > BIG_TEXTURE) step *= 2;
	uint w = math::max(1u, img.width / step);
	uint h = math::max(1u, img.height / step);
	char[] out = mem::new_array(char, (sz)w * h * 4);
	for (uint y = 0; y < h; y++)
	{
		for (uint x = 0; x < w; x++)
		{
			sz s = ((sz)(y * step) * img.width + (sz)(x * step)) * 4;
			sz d = ((sz)y * w + x) * 4;
			out[d:4] = img.px[s:4];
		}
	}
	t.alpha = img.has_alpha();
	t.rgba = out;
	t.width = w;
	t.height = h;
	t.full_width = info.width;
	t.full_height = info.height;
}

fn void big_texture_done(void* ctx) @private
{
	BigTextureTask* t = ctx;
	defer
	{
		if (t.rgba.len) free(t.rgba.ptr);
		if (t.file.len) free(t.file.ptr);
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
	if (!big.open || t.generation != big.generation) return;
	if (!t.rgba.len)
	{
		big.info.set_text("This texture can't be shown.");
		return;
	}
	big.shown_w = t.width;
	big.shown_h = t.height;
	big.tex_w = t.full_width;
	big.tex_h = t.full_height;
	if (t.alpha)
	{
		// the large preview keeps the pixels: the alpha view can change
		big.pixels = t.rgba;
		t.rgba = {};
		big.alpha.set_visibility(Visibility.VISIBLE);
		show_big_alpha_view();
	}
	else
	{
		big.alpha.set_visibility(Visibility.COLLAPSED);
		Texture? tex = raven::texture_create_from_pixels(t.rgba.ptr, (CInt)t.width, (CInt)t.height);
		if (catch tex) return;
		big.image.set_texture(tex);
		big.texture = tex;
	}
	apply_big_region();
	if (t.width != t.full_width)
	{
		@pool()
		{
			big.info.set_text(string::tformat("%d × %d pixels (shown at %d × %d)", t.full_width, t.full_height, t.width, t.height).zstr_tcopy());
		};
	}
}

fn void cycle_big_alpha() @private
{
	if (!big.open || !big.pixels.len) return;
	switch (big_alpha_view)
	{
		case BLEND: big_alpha_view = COLOUR;
		case COLOUR: big_alpha_view = ALPHA;
		case ALPHA: big_alpha_view = BLEND;
	}
	show_big_alpha_view();
}

<* Shows the kept pixels as big_alpha_view asks (a new texture; the region stays). *>
fn void show_big_alpha_view() @private
{
	uint w = big.shown_w;
	uint h = big.shown_h;
	char[] out = mem::new_array(char, (sz)w * h * 4);
	defer free(out.ptr);
	for (uint y = 0; y < h; y++)
	{
		for (uint x = 0; x < w; x++)
		{
			sz i = ((sz)y * w + x) * 4;
			textures::view_pixel(&big.pixels[i], &out[i], x, y, big_alpha_view, BIG_CHECKER);
		}
	}
	Texture? tex = raven::texture_create_from_pixels(out.ptr, (CInt)w, (CInt)h);
	if (catch tex) return;
	big.image.set_texture(tex);
	if (big.texture) big.texture.destroy();
	big.texture = tex;
	switch (big_alpha_view)
	{
		case BLEND: big.alpha.set_text("Alpha: Shown");
		case COLOUR: big.alpha.set_text("Alpha: Hidden");
		case ALPHA: big.alpha.set_text("Alpha Only");
	}
}

// ---------------------------------------------------------------- a model

fn void set_big_model_info() @private
{
	@pool()
	{
		String textures = "";
		if (big.textures_wanted)
		{
			textures = big.textures_found == big.textures_wanted
				? string::tformat(" · %d %s", big.textures_found, big.textures_found == 1 ? "texture" : "textures")
				: string::tformat(" · %d of %d textures found", big.textures_found, big.textures_wanted);
		}
		String partial = big.mesh.partial ? " · some parts couldn't be read" : "";
		String lighting = big.mesh.pbr ? " · physically based lighting" : " · lit";
		String maps = big.maps_found ? string::tformat(" (%d %s)", big.maps_found, big.maps_found == 1 ? "map" : "maps") : "";
		big.info.set_text(string::tformat("%s triangles · %s vertices%s%s%s%s",
			group_digits(big.mesh.triangle_count()), group_digits(big.mesh.vertex_count()), textures, lighting, maps, partial).zstr_tcopy());
	};
}

struct BigRender @private
{
	int generation;
	Mesh* mesh;
	meshes::Bounds bounds;
	meshes::View view;
	uint width;
	uint height;
	uint samples;
	meshes::Shading shading;
	char[] rgba;       // heap
}

<* Draws the newest view: now if no drawing is under way, else when it ends. *>
fn void request_big_render() @private
{
	if (!big.open || !big.model) return;
	invalidate_view_cube();
	big.smooth = false;
	if (big.rendering)
	{
		big.dirty = true;
		return;
	}
	submit_big_render(1);
}

fn void submit_big_render(uint samples) @private
{
	BigRender* r = mem::new(BigRender);
	*r = {
		.generation = big.generation,
		.mesh = &big.mesh,
		.bounds = big.bounds,
		.view = big.view,
		.width = big.render_w,
		.height = big.render_h,
		.samples = samples,
		.shading = big.mesh.pbr ? meshes::Shading.PBR : meshes::Shading.LIT,
	};
	r.rgba = mem::new_array(char, (sz)r.width * r.height * 4);
	big.rendering = true;
	big.dirty = false;
	threading::pool().submit(&big_render_work, r);
}

fn void big_render_work(void* ctx, sz unused) @private
{
	BigRender* r = ctx;
	if (r.generation == big.generation)
	{
		// this worker and the pool's others, a band each at a time
		uint threads = (uint)threading::pool().worker_count();
		meshes::render_rect(r.mesh, &r.bounds, r.view, r.width, r.height, r.rgba, MODEL_COLOR, r.samples, r.shading, threads);
	}
	raven::task_post(&big_render_done, r);
}

fn void big_render_done(void* ctx) @private
{
	BigRender* r = ctx;
	defer
	{
		free(r.rgba.ptr);
		free(r);
	}
	big.rendering = false;
	if (big.free_after_render)
	{
		big.free_after_render = false;
		if (!big.open) big.mesh.free();
	}
	if (!big.open || r.generation != big.generation) return;
	if (big.texture && big.tex_w == r.width && big.tex_h == r.height)
	{
		big.texture.update(r.rgba.ptr, (CInt)r.width, (CInt)r.height);
	}
	else
	{
		Texture? tex = raven::texture_create_from_pixels(r.rgba.ptr, (CInt)r.width, (CInt)r.height);
		if (catch tex) return;
		big.image.set_texture(tex);
		if (big.texture) big.texture.destroy();
		big.texture = tex;
		big.tex_w = r.width;
		big.tex_h = r.height;
	}
	big.image.invalidate();
	// larger textures that came in meanwhile: now, while nothing reads the mesh
	if (take_big_textures()) big.dirty = true;
	if (big.dirty)
	{
		submit_big_render(1);
	}
	else if (r.samples == 1)
	{
		submit_big_render(2);      // the view rests: once more, smooth
	}
	else
	{
		big.smooth = true;
	}
}

// ---------------------------------------------------------------- a model's textures, larger

struct BigTextureJob @private
{
	int generation;
	String data_dir;   // heap
	Mesh textures;     // parts: one per texture name or material; images: what was found
	uint found;
	uint maps;         // lighting maps found
}

fn void start_big_textures() @private
{
	if (!big.data_dir.len || !meshes::texture_count(&big.mesh)) return;
	BigTextureJob* job = mem::new(BigTextureJob);
	job.generation = big.generation;
	job.data_dir = big.data_dir.copy(mem);
	job.textures.init(mem);
	job.textures.pbr = big.mesh.pbr;
	foreach (&p : big.mesh.parts)
	{
		String key = p.key();
		if (!key.len) continue;
		bool listed;
		foreach (&q : job.textures.parts) if (q.key() == key) listed = true;
		if (listed) continue;
		// the texture (else the material) names the part; the material, normal map and other maps lead to the lighting maps
		job.textures.parts.push(p.copy_for_maps(mem));
	}
	threading::pool().submit(&big_textures_work, job);
}

fn void big_textures_work(void* ctx, sz unused) @private
{
	BigTextureJob* job = ctx;
	if (job.generation == big.generation)
	{
		@pool()
		{
			job.found = meshes::load_textures(&job.textures, job.data_dir, null, BIG_MODEL_TEXTURE);
			job.maps = meshes::load_maps(&job.textures, job.data_dir, null, BIG_MODEL_TEXTURE);
		};
	}
	raven::task_post(&big_textures_done, job);
}

fn void big_textures_done(void* ctx) @private
{
	BigTextureJob* job = ctx;
	defer
	{
		job.textures.free();
		free(job.data_dir.ptr);
		free(job);
	}
	bool alpha;
	foreach (&p : job.textures.parts) if (p.material_alpha || p.material_effect || p.material_tint || p.material_look) alpha = true;
	if (!big.open || job.generation != big.generation || (!job.found && !job.maps && !alpha)) return;
	// kept until no drawing reads the mesh
	big.pending.free();
	big.pending = job.textures;
	job.textures = {};
	big.textures_found = math::max(big.textures_found, job.found);
	big.maps_found = job.maps;
	set_big_model_info();
	if (!big.rendering && take_big_textures()) request_big_render();
}

<* Puts the larger textures on the model (no drawing may be under way); returns whether there were any. *>
fn bool take_big_textures() @private
{
	if (!big.pending.parts.len()) return false;
	foreach (&p : big.pending.parts)
	{
		if (p.material_alpha) big.mesh.set_alpha(p.material, p.alpha_settings());
		if (p.material_tint) big.mesh.set_vertex_use(p.material, p.vertex_use);
		if (p.material_effect) big.mesh.set_effect(p.material, { p.effect_color, p.falloff, p.falloff_params });
		if (p.material_look) big.mesh.set_look(p.material, p.look);
		// the pixels move over (same allocator, mem)
		if (p.image >= 0)
		{
			Picture* pic = &big.pending.images[p.image];
			if (pic.rgba.len) big.mesh.attach(p.key(), *pic);
			*pic = {};
		}
		foreach (kind : LightMap::values) move_big_map(p, p.map(kind), kind);
	}
	big.pending.free();
	return true;
}

fn void move_big_map(Part* p, int index1, LightMap kind) @private
{
	if (index1 <= 0) return;
	Picture* pic = &big.pending.images[(sz)index1 - 1];
	if (pic.rgba.len) big.mesh.attach_map(p.key(), kind, *pic);
	*pic = {};
}

<* The details panel's model got its textures: the large view has its own, larger ones coming. *>
fn void big_preview_textures_changed()
{
	if (!big.open || !big.model || !big.follows_details) return;
	big.textures_wanted = math::max(big.textures_wanted, shown_model_textures_wanted());
	if (!big.textures_found) big.textures_found = shown_model_textures();
	set_big_model_info();
}
