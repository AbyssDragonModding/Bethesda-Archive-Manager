<*
 Right click › Upscale with AI: the selected textures (those in selected
 folders too), from the open archives or the project, go through the
 texture dialog with its AI row on, then into a folder the user picks as
 DDS files in the formats of the dialog's rules, under their own folders.
 It runs as a Job (jobs::start_upscale): the status bar counts it, Esc and
 the cancel button stop it, and the archives stay open until it ends.
*>
module bam::gui;
import std::collections::list;
import bam::core::jobs, bam::textures, bam::upscale;

<* Opens the texture dialog for the selected textures. *>
fn void Model.ask_upscale(&self)
{
	if (self.mode == EMPTY) return;
	if (self.job && self.job.is_running())
	{
		self.set_message("Wait for the current operation to finish (or cancel it).");
		return;
	}
	@pool()
	{
		List{sz} found;
		found.init(tmem);
		self.selected_textures(&found);
		if (!found.len())
		{
			self.set_message("Select one or more textures (.dds files) to upscale.");
			return;
		}
		if (!self.tex_chosen) self.tex = textures::defaults_for(self.texture_game());
		int[MapKind::len] kinds;
		foreach (i : found) kinds[textures::effective_tag(self.item_path(i), self.item_tag(i)).kind().ordinal]++;
		DString s;
		s.tinit();
		s.appendf("%d texture(s) selected.  ", found.len());
		bool first = true;
		foreach (k : MapKind::values)
		{
			if (!kinds[k.ordinal]) continue;
			s.appendf("%s%s: %d", first ? "" : " · ", k.label(), kinds[k.ordinal]);
			first = false;
		}
		s.append("\nThey are written as new DDS files with mipmaps, compressed as set below. The originals are not changed.");
		show_texture_dialog(&self.tex, s.str_view(), upscale: true);
	};
}

<* The game whose presets the dialog starts from: the open archive's, else the project's target. *>
fn TexGame Model.texture_game(&self)
{
	if (self.mode == ARCHIVE && self.open.len())
	{
		if (try g = self.game_of_archive(self.open[0].file_path)) return textures::game_for_target(g.def.default_target);
	}
	return textures::game_for_target(self.project.options.target);
}

<* The tag set by hand on a project's file (archives have none). *>
fn TexTag Model.item_tag(&self, sz i)
{
	if (self.mode != PROJECT) return AUTO;
	return self.project.files.get_ref(i).tag;
}

<* Asks for the folder and starts the upscale job with self.tex. *>
fn void Model.start_upscale(&self)
{
	if (self.mode == EMPTY || (self.job && self.job.is_running())) return;
	@pool()
	{
		List{sz} found;
		found.init(tmem);
		self.selected_textures(&found);
		if (!found.len()) return;
		String? out = ask_folder(string::tformat("Upscale %d %s: pick the folder to write them in", found.len(), found.len() == 1 ? "texture" : "textures"));
		if (catch out) return;
		List{UpscaleSource} items;
		items.init(tmem);
		foreach (i : found)
		{
			UpscaleSource u = { .path = self.item_path(i), .tag = self.item_tag(i) };
			if (self.mode == ARCHIVE)
			{
				ExtractItem r = self.ref(i);
				u.archive = r.archive;
				u.index = r.index;
			}
			else
			{
				u.file = self.project.location(self.project.files.get_ref(i), tmem);
			}
			items.push(u);
		}
		self.start_job(jobs::start_upscale(items.array_view(), out, &self.tex), out);
		if (self.mode == ARCHIVE)
		{
			busy_archives.clear();
			busy_archives.push_all(self.open.array_view());
		}
		self.set_message("Upscaling %d %s %dx with the %s model into %s…", found.len(), found.len() == 1 ? "texture" : "textures",
			self.tex.ai.factor(), self.tex.ai.model.label(), out);
	};
}
