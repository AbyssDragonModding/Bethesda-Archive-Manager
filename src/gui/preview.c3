<*
 Texture preview: the selected .dds is shown in the details panel.

 The texture is read and decoded on the task pool, from the smallest mip
 level that still fills the preview (a 4K texture with mipmaps decodes a
 512 × 512 level, not the 4K one), then shrunk if needed. The colour is
 shown opaque: in Bethesda's textures alpha is often a specular or gloss
 mask, not transparency. A newer selection makes older results stale; they
 are dropped when they arrive.

 An archive being read for a preview is pinned (archive_in_use), so the
 cache cannot close it under the task.
*>
module bam::gui;
import std::io, std::io::file, std::collections::list, std::math;
import raven;
import bam::formats, bam::formats::dds, bam::core::threading, bam::core::jobs, bam::textures, bam::diagnostics;

<* Longest side of the preview, in pixels. *>
const uint PREVIEW_MAX = 512;

struct PreviewTask @private
{
	int generation;
	Archive* archive;  // null: `file` is a file on disk (a project)
	sz index;
	String file;       // heap copy
	// the result
	char[] rgba;       // heap
	uint width;
	uint height;
}

int preview_generation @private;
String preview_key @private;            // what is shown or being loaded ("" none)
Texture preview_texture @private;
List{Archive*} preview_pins @private;   // archives read by preview tasks

fn bool preview_pinned(Archive* a)
{
	foreach (p : preview_pins) if (p == a) return true;
	return false;
}

<* Shows the preview of the focused node, or hides it when it is not a texture. *>
fn void render_preview(raven::Image image, Model* m)
{
	if (!preview_pins.allocator) preview_pins.init(mem);
	String key = "";
	PreviewTask* task = null;
	if (m.focus > 0 && m.focus < m.tree.len() && !m.tree.is_folder(m.focus))
	{
		sz entry = m.tree.node(m.focus).entry;
		String path = m.item_path(entry);
		if (path.to_lower_tcopy().ends_with(".dds"))
		{
			task = mem::new(PreviewTask);
			if (m.mode == ARCHIVE)
			{
				ExtractItem r = m.ref(entry);
				task.archive = r.archive;
				task.index = r.index;
				key = string::tformat("%s|%d", r.archive.file_path, r.index);
			}
			else
			{
				task.file = m.project.location(m.project.files.get_ref(entry), mem);
				key = task.file;
			}
		}
	}
	if (key == preview_key)
	{
		if (task)
		{
			if (task.file.len) free(task.file.ptr);
			free(task);
		}
		return;
	}
	if (preview_key.len) free(preview_key.ptr);
	preview_key = key.len ? key.copy(mem) : "";
	preview_generation++;
	if (!task)
	{
		image.set_visibility(Visibility.COLLAPSED);
		return;
	}
	// the previous image stays until this one is ready (no flicker while browsing)
	task.generation = preview_generation;
	if (task.archive) preview_pins.push(task.archive);
	threading::pool().submit(&preview_work, task);
}

fn void preview_work(void* ctx, sz unused) @private
{
	PreviewTask* t = ctx;
	if (t.generation == preview_generation)   // not stale already (a plain read: at worst one wasted decode)
	{
		@pool()
		{
			if (catch err = preview_decode(t)) diagnostics::log_info(string::tformat("preview: %s", err));
		};
	}
	raven::task_post(&preview_done, t);
}

fn void? preview_decode(PreviewTask* t) @private
{
	char[] bytes = t.archive ? t.archive.read(tmem, t.index)! : file::load(tmem, t.file)!;
	DdsInfo info = dds::parse(bytes)!;
	// the smallest level that still fills the preview, or the last one there is
	uint level = 0;
	while (level + 1 < info.mips && math::max(info.width >> (level + 1), info.height >> (level + 1)) >= PREVIEW_MAX) level++;
	ulong offset = info.header_size;
	for (uint m = 0; m < level; m++) offset += dds::mip_size(info.dxgi, info.width, info.height, m);
	uint w = math::max(1u, info.width >> level);
	uint h = math::max(1u, info.height >> level);
	if (offset > bytes.len) return formats::CORRUPT_ARCHIVE~;
	textures::Image img = textures::decode(info.dxgi, bytes[(sz)offset..], w, h, tmem)!;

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
			out[d:3] = img.px[s:3];
			out[d + 3] = 255;
		}
	}
	t.rgba = out;
	t.width = ow;
	t.height = oh;
}

<* UI thread: shows a finished preview, unless a newer one was asked for. *>
fn void preview_done(void* ctx) @private
{
	PreviewTask* t = ctx;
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
	if (t.generation != preview_generation) return;
	raven::Image image = view.preview;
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
	image.set_texture(tex);
	if (preview_texture) preview_texture.destroy();
	preview_texture = tex;
	image.set_visibility(Visibility.VISIBLE);
}
