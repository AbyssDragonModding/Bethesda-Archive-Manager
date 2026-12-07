<*
 Preview All (right click on several models › Preview All): the selected
 models (.nif files, those in selected folders too) are read on the task
 pool and put together into one mesh, each where it stands (armour pieces,
 a weapon and its mods, a building's parts line up as in the game), then
 shown in the large preview (open_big_model), which finds their textures
 and lighting maps as for one model.

 At most PREVIEW_ALL_MAX models are read, so a large folder stays quick.
 The archives read are pinned (preview_pins) until the task ends. The
 textures are looked for where the first model's are (Model.model_data_dir).
*>
module bam::gui;
import std::io, std::io::file, std::collections::list, std::math;
import raven;
import bam::formats, bam::core::jobs, bam::core::threading, bam::diagnostics, bam::meshes;

const uint PREVIEW_ALL_MAX = 200;

struct PreviewAllItem @private
{
	Archive* archive;   // null: a file on disk (a project)
	sz index;
	String file;        // heap
	String data_dir;    // its Starfield .mesh files are looked for here (heap)
}

struct PreviewAllTask @private
{
	PreviewAllItem[] items;   // heap
	String title;             // heap
	String data_dir;          // heap: where the textures are looked for
	uint skipped;             // past PREVIEW_ALL_MAX
	// the result
	Mesh mesh;
	uint read;
	uint failed;
}

bool previewing_all @private;

fn void Model.preview_models(&self)
{
	if (self.mode == EMPTY) return;
	if (previewing_all || big.open || big.rendering)
	{
		self.set_message("Wait for the models being read.");
		return;
	}
	@pool()
	{
		List{sz} models;
		models.init(tmem);
		self.selected_models(&models);
		if (!models.len())
		{
			self.set_message("Select one or more models (.nif files) to preview.");
			return;
		}
		self.share_project_files();
		uint count = (uint)math::min((sz)PREVIEW_ALL_MAX, models.len());
		PreviewAllTask* t = mem::new(PreviewAllTask);
		t.items = mem::new_array(PreviewAllItem, count);
		t.skipped = (uint)models.len() - count;
		t.data_dir = self.model_data_dir(models[0]);
		t.title = count == 1
			? self.item_path(models[0]).copy(mem)
			: string::format(mem, "%d models · %s and %d more", count, path_name(self.item_path(models[0])), count - 1);
		for (uint k = 0; k < count; k++)
		{
			sz i = models[k];
			PreviewAllItem* it = &t.items[k];
			it.data_dir = self.model_data_dir(i);
			if (self.mode == ARCHIVE)
			{
				ExtractItem r = self.ref(i);
				it.archive = r.archive;
				it.index = r.index;
				preview_pins.push(r.archive);
			}
			else
			{
				it.file = self.project.location(self.project.files.get_ref(i), mem);
			}
		}
		previewing_all = true;
		threading::pool().submit(&preview_all_work, t);
		self.set_message("Reading %d %s for the preview…", count, count == 1 ? "model" : "models");
	};
}

fn void preview_all_work(void* ctx, sz unused) @private
{
	PreviewAllTask* t = ctx;
	t.mesh.init(mem);
	foreach (&it : t.items)
	{
		@pool()
		{
			if (catch err = preview_all_one(t, it))
			{
				t.failed++;
				diagnostics::log_info(string::tformat("preview all: %s", meshes::describe(err)));
			}
		};
	}
	raven::task_post(&preview_all_done, t);
}

<* Reads one model and adds it to the task's mesh. *>
fn void? preview_all_one(PreviewAllTask* t, PreviewAllItem* it) @private
{
	char[] bytes = it.archive ? it.archive.read(tmem, it.index)! : file::load(tmem, it.file)!;
	meshes::GeometrySource src = { it.data_dir, it.archive };
	Mesh m = meshes::load(bytes, mem, &meshes::read_geometry, &src)!;
	defer m.free();
	if (!m.triangle_count()) return;
	t.mesh.append(&m);
	t.read++;
}

fn void preview_all_done(void* ctx) @private
{
	PreviewAllTask* t = ctx;
	defer
	{
		foreach (&it : t.items)
		{
			if (it.file.len) free(it.file.ptr);
			if (it.data_dir.len) free(it.data_dir.ptr);
			if (!it.archive) continue;
			foreach (i, p : preview_pins)
			{
				if (p != it.archive) continue;
				preview_pins.remove_at(i);
				break;
			}
		}
		free(t.items.ptr);
		free(t.title.ptr);
		free(t.data_dir.ptr);
		free(t);
	}
	previewing_all = false;
	close_unused_archives();
	@pool()
	{
		if (!t.mesh.triangle_count())
		{
			t.mesh.free();
			model.set_message("None of the selected models could be shown%s.", t.failed ? string::tformat(" (%d could not be read)", t.failed) : "");
			view.render(&model);
			return;
		}
		String more = t.skipped ? string::tformat("; the first %d of them", PREVIEW_ALL_MAX) : "";
		String failed = t.failed ? string::tformat("; %d could not be read", t.failed) : "";
		model.set_message("Previewing %d %s together%s%s.", t.read, t.read == 1 ? "model" : "models", more, failed);
		uint wanted = meshes::texture_count(&t.mesh);
		open_big_model(t.mesh, t.title, t.data_dir, 0, wanted);
	};
	view.render(&model);
}
