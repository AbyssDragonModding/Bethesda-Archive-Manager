<*
 Export textures (right click › Export › Textures as PNG / BMP / TGA): the
 selected .dds files (those in selected folders too) are decoded at full
 size (the first mip level; the first face of a cube map) and written as
 pictures into a folder the user picks, under the folders they have in the
 archive or project, so textures of the same name don't overwrite each
 other.

 Like the model export (convert.c3), one task on the pool writes them one
 after another and the status bar counts them; an archive being read is
 pinned (archive_in_use) until the export ends.
*>
module bam::gui;
import std::io, std::io::file, std::io::path, std::collections::list, std::math;
import raven;
import bam::formats, bam::core::jobs, bam::core::threading, bam::diagnostics, bam::textures;

struct PictureItem @private
{
	Archive* archive;   // null: a loose file
	sz index;
	String file;        // a loose file (heap)
	String path;        // its path in the archive or project (heap)
}

struct PictureTask @private
{
	PictureItem[] items;   // heap
	String out_dir;        // heap
	PictureFormat format;
	int done;
	int failed;
	DString first_error;   // the first texture that failed, and why (heap)
}

List{Archive*} picture_pins @private;
bool exporting_pictures @private;

fn bool picture_pinned(Archive* a)
{
	foreach (p : picture_pins) if (p == a) return true;
	return false;
}

<* The selected textures (.dds files, those in selected folders too). *>
fn void Model.selected_textures(&self, List{sz}* out)
{
	List{sz} all;
	all.init(tmem);
	self.selected_entries(&all);
	foreach (i : all)
	{
		if (self.item_path(i).to_lower_tcopy().ends_with(".dds")) out.push(i);
	}
}

fn bool Model.has_selected_textures(&self)
{
	bool has;
	@pool()
	{
		List{sz} found;
		found.init(tmem);
		self.selected_textures(&found);
		has = found.len() > 0;
	};
	return has;
}

fn void Model.export_textures(&self, PictureFormat format)
{
	if (self.mode == EMPTY) return;
	if (exporting_pictures)
	{
		self.set_message("Wait for the textures being exported.");
		return;
	}
	@pool()
	{
		List{sz} found;
		found.init(tmem);
		self.selected_textures(&found);
		if (!found.len())
		{
			self.set_message("Select one or more textures (.dds files) to export.");
			return;
		}
		String label = format.label();
		String? out = ask_folder(string::tformat("Export %d %s as %s: pick a folder", found.len(), found.len() == 1 ? "texture" : "textures", label));
		if (catch out) return;
		PictureTask* t = mem::new(PictureTask);
		t.format = format;
		t.out_dir = out.copy(mem);
		t.first_error.init(mem);
		t.items = mem::new_array(PictureItem, found.len());
		if (!picture_pins.allocator) picture_pins.init(mem);
		foreach (k, i : found)
		{
			PictureItem* it = &t.items[k];
			it.path = self.item_path(i).copy(mem);
			if (self.mode == ARCHIVE)
			{
				ExtractItem r = self.ref(i);
				it.archive = r.archive;
				it.index = r.index;
				if (!picture_pinned(r.archive)) picture_pins.push(r.archive);
			}
			else
			{
				it.file = self.project.location(self.project.files.get_ref(i), mem);
			}
		}
		exporting_pictures = true;
		threading::pool().submit(&picture_work, t);
		self.set_message("Exporting %d %s as %s…", found.len(), found.len() == 1 ? "texture" : "textures", label);
	};
}

<* Where a texture at `rel` (its path in the archive) is written (tmem): its folders kept, the extension changed. *>
fn String picture_out_path(String out_dir, String rel, PictureFormat format)
{
	String stem = rel;
	sz? dot = rel.rindex_of(".");
	if (try dot) stem = rel[:dot];
	return formats::path_join(tmem, out_dir, string::tformat("%s.%s", stem, format.extension()));
}

fn void? export_picture(char[] dds_bytes, String out_file, PictureFormat format) @private
{
	// the whole first level: no level's longer side is at least uint::max
	textures::Image img = textures::decode_for_view(dds_bytes, uint::max, tmem)!;
	char[] bytes = textures::encode_picture(&img, format, tmem)!;
	String folder = parent_dir(out_file);
	if (folder.len && !file::is_dir(folder)) path::mkdir(folder, true)!;
	file::save(out_file, bytes)!;
}

fn void picture_work(void* ctx, sz unused) @private
{
	PictureTask* t = ctx;
	foreach (k, &it : t.items)
	{
		ConvertProgress* p = mem::new(ConvertProgress);
		*p = { (int)k + 1, (int)t.items.len };
		raven::task_post(&picture_progress, p);
		@pool()
		{
			char[]? dds_bytes = it.archive ? it.archive.read(tmem, it.index) : file::load(tmem, it.file);
			fault err;
			if (catch e = dds_bytes) err = e;
			if (!err)
			{
				if (catch e = export_picture(dds_bytes, picture_out_path(t.out_dir, it.path, t.format), t.format)) err = e;
			}
			if (err)
			{
				if (!t.failed) t.first_error.appendf("%s: %s", it.path, diagnostics::describe_fault(err));
				t.failed++;
				diagnostics::log_info(string::tformat("export texture %s: %s", it.path, diagnostics::describe_fault(err)));
			}
			else
			{
				t.done++;
			}
		};
	}
	raven::task_post(&picture_done, t);
}

fn void picture_progress(void* ctx) @private
{
	ConvertProgress* p = ctx;
	defer free(p);
	if (!exporting_pictures) return;
	model.set_message("Exporting texture %d of %d…", p.at, p.total);
	view.render(&model);
}

fn void picture_done(void* ctx) @private
{
	PictureTask* t = ctx;
	defer
	{
		foreach (&it : t.items)
		{
			if (it.file.len) free(it.file.ptr);
			if (it.path.len) free(it.path.ptr);
		}
		free(t.items.ptr);
		free(t.out_dir.ptr);
		t.first_error.free();
		free(t);
	}
	exporting_pictures = false;
	picture_pins.clear();
	close_unused_archives();
	String label = t.format.label();
	@pool()
	{
		String count = string::tformat("%d %s", t.done, t.done == 1 ? "texture" : "textures");
		if (t.failed)
		{
			model.set_message("Exported %s as %s to %s; %d could not be exported, %s.", count, label, t.out_dir, t.failed, t.first_error.str_view());
			show_toast(string::tformat("%d of %d textures could not be exported", t.failed, t.items.len), false);
		}
		else
		{
			model.set_message("Exported %s as %s to %s.", count, label, t.out_dir);
			show_toast(string::tformat("Exported %s as %s", count, label), true);
		}
	};
	view.render(&model);
}
