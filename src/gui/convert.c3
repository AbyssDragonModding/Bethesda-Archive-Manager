<*
 Export models (right click › Export as OBJ… / Export as FBX…): the
 selected .nif files (those in selected folders too) are written as OBJ or
 FBX with their textures as PNG files (bam::meshes export_file) into a
 folder the user picks.

 The models are converted one after another by one task on the pool, so the
 interface stays free; the status bar counts them. Their textures are found
 as the preview finds them (Model.model_data_dir): from an archive, in the
 archive's folder (its Data folder); for a project's file, in the project's
 folder, then in its game's Data folder. An
 archive being read is pinned (archive_in_use) until the conversion ends.
*>
module bam::gui;
import std::io, std::io::file, std::collections::list;
import raven;
import bam::formats, bam::core::jobs, bam::core::detection, bam::core::threading, bam::diagnostics, bam::meshes;

struct ConvertItem @private
{
	Archive* archive;   // null: a loose file
	sz index;
	String file;        // a loose file (heap)
	String name;        // the export's name (heap)
	String data_dir;    // where its textures are looked for (heap; "" unknown)
}

struct ConvertTask @private
{
	ConvertItem[] items;   // heap
	String out_dir;        // heap
	ModelFormat format;
	int done;
	int failed;
	uint textures;         // PNG files written
	DString first_error;   // the first model that failed, and why (heap)
}

struct ConvertProgress @private
{
	int at;
	int total;
}

List{Archive*} convert_pins @private;
bool converting @private;

fn bool convert_pinned(Archive* a)
{
	foreach (p : convert_pins) if (p == a) return true;
	return false;
}

<*
 Where the textures of the model at `entry` are looked for (heap;
 "" unknown): an archive's folder. For a project's file: the project's own
 files by the paths they have in it (meshes::PROJECT_FILES, wherever they
 sit on disk; share_project_files hands them over first), then the Data
 folder the model sits in (else the project's folder), then the Data folder
 of the game the project builds for, split by ';' (meshes::find_file looks
 in each in turn).
*>
fn String Model.model_data_dir(&self, sz entry)
{
	if (self.mode == ARCHIVE) return parent_dir(self.ref(entry).archive.file_path).copy(mem);
	if (self.mode != PROJECT) return "";
	String file = self.project.location(self.project.files.get_ref(entry), tmem);
	String own = data_dir_of(file);
	if (!own.len) own = self.project.source;
	String game = self.project_game_data(file);
	if (game == own) game = "";
	return string::format(mem, "%s%s%s%s%s", meshes::PROJECT_FILES, own.len ? ";" : "", own, game.len ? ";" : "", game);
}

<* Hands the project's files to the texture lookup (meshes::PROJECT_FILES), as they are now. *>
fn void Model.share_project_files(&self)
{
	if (self.mode != PROJECT) return;
	@pool()
	{
		sz n = self.project.files.len();
		String[] paths = alloc::new_array(tmem, String, n);
		String[] files = alloc::new_array(tmem, String, n);
		foreach (i, &f : self.project.files)
		{
			paths[i] = f.path;
			files[i] = self.project.location(f, tmem);
		}
		meshes::set_project_files(paths, files);
	};
}

<* The Data folder of the game a project's `file` is for (tmem; "" none found): the game it sits in, else the first that takes the project's archive format. *>
fn String Model.project_game_data(&self, String file) @private
{
	String lower = file.to_lower_tcopy();
	foreach (&g : self.games)
	{
		if (g.data_dir.len && lower.starts_with(g.data_dir.to_lower_tcopy())) return g.data_dir;
	}
	Target family = target_family(self.project.options.target);
	foreach (&g : self.games)
	{
		if (target_family(g.def.default_target) == family) return g.data_dir;
	}
	return "";
}

<* The game's general archive format a target belongs to (textures and next-gen archives are the same games'). *>
fn Target target_family(Target t) @private
{
	switch (t)
	{
		case FO4_TEXTURES:
		case FO4NG_GENERAL:
		case FO4NG_TEXTURES:
			return FO4_GENERAL;
		case STARFIELD_TEXTURES:
			return STARFIELD_GENERAL;
		default:
			return t;
	}
}

<* The selected models (.nif files, those in selected folders too). *>
fn void Model.selected_models(&self, List{sz}* out)
{
	List{sz} all;
	all.init(tmem);
	self.selected_entries(&all);
	foreach (i : all)
	{
		if (self.item_path(i).to_lower_tcopy().ends_with(".nif")) out.push(i);
	}
}

fn bool Model.has_selected_models(&self)
{
	bool has;
	@pool()
	{
		List{sz} models;
		models.init(tmem);
		self.selected_models(&models);
		has = models.len() > 0;
	};
	return has;
}

fn void Model.convert_models(&self, ModelFormat format)
{
	if (self.mode == EMPTY) return;
	if (converting)
	{
		self.set_message("Wait for the models being exported.");
		return;
	}
	@pool()
	{
		List{sz} models;
		models.init(tmem);
		self.selected_models(&models);
		if (!models.len())
		{
			self.set_message("Select one or more models (.nif files) to export.");
			return;
		}
		self.share_project_files();
		String label = format == OBJ ? "OBJ" : "FBX";
		String? out = ask_folder(string::tformat("Export %d %s as %s: pick a folder", models.len(), models.len() == 1 ? "model" : "models", label));
		if (catch out) return;
		ConvertTask* t = mem::new(ConvertTask);
		t.format = format;
		t.out_dir = out.copy(mem);
		t.first_error.init(mem);
		t.items = mem::new_array(ConvertItem, models.len());
		if (!convert_pins.allocator) convert_pins.init(mem);
		foreach (k, i : models)
		{
			ConvertItem* it = &t.items[k];
			String path = self.item_path(i);
			it.name = meshes::export_name(path).copy(mem);
			if (self.mode == ARCHIVE)
			{
				ExtractItem r = self.ref(i);
				it.archive = r.archive;
				it.index = r.index;
				it.data_dir = self.model_data_dir(i);
				if (!convert_pinned(r.archive)) convert_pins.push(r.archive);
			}
			else
			{
				it.file = self.project.location(self.project.files.get_ref(i), mem);
				it.data_dir = self.model_data_dir(i);
			}
		}
		converting = true;
		threading::pool().submit(&convert_work, t);
		self.set_message("Exporting %d %s as %s…", models.len(), models.len() == 1 ? "model" : "models", label);
	};
}

fn void convert_work(void* ctx, sz unused) @private
{
	ConvertTask* t = ctx;
	ExportNames names;
	names.init(mem);
	defer names.free();
	foreach (k, &it : t.items)
	{
		ConvertProgress* p = mem::new(ConvertProgress);
		*p = { (int)k + 1, (int)t.items.len };
		raven::task_post(&convert_progress, p);
		@pool()
		{
			char[]? nif = it.archive ? it.archive.read(tmem, it.index) : file::load(tmem, it.file);
			uint? found;
			if (try nif) found = meshes::export_file(nif, it.name, it.data_dir, it.archive, t.out_dir, t.format, &names);
			if (catch err = nif) found = err~;
			if (catch err = found)
			{
				if (!t.failed) t.first_error.appendf("%s: %s", it.name, meshes::describe(err));
				t.failed++;
				diagnostics::log_info(string::tformat("convert %s: %s", it.name, meshes::describe(err)));
			}
			else
			{
				t.done++;
			}
		};
	}
	t.textures = names.written;
	raven::task_post(&convert_done, t);
}

fn void convert_progress(void* ctx) @private
{
	ConvertProgress* p = ctx;
	defer free(p);
	if (!converting) return;
	model.set_message("Exporting model %d of %d…", p.at, p.total);
	view.render(&model);
}

fn void convert_done(void* ctx) @private
{
	ConvertTask* t = ctx;
	defer
	{
		foreach (&it : t.items)
		{
			if (it.file.len) free(it.file.ptr);
			if (it.name.len) free(it.name.ptr);
			if (it.data_dir.len) free(it.data_dir.ptr);
		}
		free(t.items.ptr);
		free(t.out_dir.ptr);
		t.first_error.free();
		free(t);
	}
	converting = false;
	convert_pins.clear();
	close_unused_archives();
	String label = t.format == OBJ ? "OBJ" : "FBX";
	@pool()
	{
		String models = string::tformat("%d %s", t.done, t.done == 1 ? "model" : "models");
		if (t.failed)
		{
			model.set_message("Exported %s as %s to %s (%d textures); %d could not be exported, %s.",
				models, label, t.out_dir, t.textures, t.failed, t.first_error.str_view());
			show_toast(string::tformat("%d of %d models could not be exported", t.failed, t.items.len), false);
		}
		else
		{
			model.set_message("Exported %s as %s to %s (%d textures as PNG).", models, label, t.out_dir, t.textures);
			show_toast(string::tformat("Exported %s as %s", models, label), true);
		}
	};
	view.render(&model);
}
