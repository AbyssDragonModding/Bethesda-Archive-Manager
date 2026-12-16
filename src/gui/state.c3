<*
 Model and Update of the modified ELM architecture.

 Widgets never change state themselves: their callbacks turn into a Msg and
 go through gui::dispatch(), which calls Model.update() at once; View.render()
 follows once per frame (gui::on_frame): at the display rate while the user
 works the window or a job runs, at most 30 times a second otherwise.
 update() mutates the model and marks which parts of the view are dirty, so
 render() only touches the widgets that need it.
*>
module bam::gui;
import std::io, std::io::file, std::io::path, std::collections::list, std::os::env, std::math, std::time::clock;
import raven;
import bam::formats, bam::formats::dds, bam::core::detection, bam::core::settings, bam::core::project, bam::core::jobs;
import bam::core::threading, bam::core::lru, bam::core::filetree, bam::diagnostics, bam::textures, bam::core::pattern, bam::meshes;

const int DIRTY_GAMES = 1;
const int DIRTY_TREE = 2;        // the items of the tree are rebuilt
const int DIRTY_OPTIONS = 4;
const int DIRTY_PROJECT = 8;
const int DIRTY_STATUS = 16;
const int DIRTY_DETAILS = 32;
const int DIRTY_THEME = 64;
const int DIRTY_JOB = 128;
const int DIRTY_SELECTION = 256; // the model chose the selection (Select All / None)
const int DIRTY_INCLUDE = 512;   // project files were included / excluded
const int DIRTY_TAGS = 1024;     // project textures were tagged
const int DIRTY_GAME_LIST = 2048; // games were added or removed: the explorer is built again
const int DIRTY_ALL = 0xFFFF;

enum Mode : char
{
	EMPTY,
	ARCHIVE,
	PROJECT,
}

enum MsgKind : char
{
	OPEN_ARCHIVE_DIALOG,
	OPEN_ARCHIVE,       // text: the archive; value: an OpenMode
	OPEN_ARCHIVES,      // paths: the archives, shown together
	PICK_ARCHIVES,      // paths: the archives selected in the explorer (not opened yet)
	CLOSE_ARCHIVES,     // empties the viewer
	TOGGLE_GAME,
	SELECT_ALL,
	SELECT_NONE,
	SELECTION_CHANGED,
	ITEM_ACTIVATED,
	TOGGLE_INCLUDE,
	SET_TAG,            // value: the TexTag of the selected project textures
	DELETE_FILES,       // the selected project files leave the project
	RENAME_ITEM,        // index: the node of a project file or folder; text: its new name
	NEW_FOLDER,         // index: the folder node it goes in (0: the root); text: its name
	MOVE_ITEMS,         // index: the folder node the selected project items are dragged to (0: the root)
	FILTER,
	EXTRACT_SELECTED,
	CONVERT_MODELS,     // value: a ModelFormat (the selected models to OBJ / FBX)
	EXPORT_TEXTURES,    // value: a PictureFormat (the selected textures to PNG / BMP / TGA)
	UPSCALE_TEXTURES,   // the selected textures: the texture dialog, to upscale them with AI
	UPSCALE_CONFIRMED,  // its answer (tex): ask for a folder and start the upscale
	PREVIEW_MODELS,     // the selected models, together in the large preview
	EXTRACT_ALL,
	CANCEL_JOB,
	TICK,
	JOB_PROGRESS,       // every frame while a job runs: its counters, and its end
	NEW_PROJECT,
	RENAME_PROJECT,     // text: the name typed in the project panel
	OPEN_PROJECT,
	SAVE_PROJECT,
	ADD_FOLDER,
	SHOW_PROJECT,
	BUILD,
	BUILD_CONFIRMED,    // the texture dialog's answer: value 1 process the textures (tex), 0 pack them as they are
	SET_TARGET,
	SET_LEVEL,
	SET_RETAIN,
	SET_EMBED,
	SET_ALIGN,
	SET_SPLIT,          // value: textures in their own archive (BuildOptions.split_textures)
	SET_AUTO_FLAGS,     // value: BSA options from the archive's contents (BuildOptions.auto_flags)
	SET_PROCESSES,
	SET_RELATED,
	TOGGLE_THEME,
	SHOW_LOGS,
	DROP_FILES,
	ADD_GAME,           // asks for a folder, then which game is in it when that can't be told
	ADD_GAME_AS,        // text: the folder; value: the GameId in it
	REMOVE_GAME,        // index: the game to take off the list
	AUTO_DETECT,        // looks for installed games again
}

struct Msg
{
	MsgKind kind;
	sz index;          // a node of the tree, a game, a combo box item…
	long value;
	String text;
	String[] paths;    // DROP_FILES
	int[] nodes;       // SELECTION_CHANGED: the selected nodes
	TextureSettings tex; // BUILD_CONFIRMED, UPSCALE_CONFIRMED
}

<* How an archive picked in the explorer joins the archives on show. *>
enum OpenMode : char
{
	REPLACE,   // click: only this one
	TOGGLE,    // Ctrl+click: added, or removed when it is already there
}

const int[4] LEVELS = { 0, 1, 6, 9 };

<* Dragging more than this out of the window asks to use Extract Selected instead. *>
const long DRAG_MAX_BYTES = 2L * 1024 * 1024 * 1024;
excuse SELECTION_TOO_LARGE;

struct Model
{
	int dirty;
	Mode mode;
	List{DetectedGame} games;     // detected and added by hand, installs of one game together
	UserSettings settings;        // settings.toml beside the exe (settings_dir): theme and the game list
	String settings_dir;
	bool[64] expanded;
	List{String} picked;          // archives selected in the explorer (paths of the games' lists)
	LruCache{Archive*} archives;
	LruCache{char[]} headers;     // first bytes of decompressed entries (DDS headers)
	List{Archive*} open;          // archives on show, combined in one tree
	List{sz} starts;              // first combined index of each open archive (+ the total at the end)
	FileTree tree;                // folders and files shown
	bool filtered;                // the tree only holds the files matching the filter
	List{int} selection;          // selected nodes, top to bottom
	int focus;                    // node of the details panel, -1 none
	sz selected_files;
	long selected_bytes;
	List{bool} seen;              // scratch for FileTree.collect
	String filter;
	Project project;
	Job* job;
	String job_target;
	bool dark;
	bool theme_override;
	int tick;
	bool use_processes;
	bool extract_related;         // Extract Selected brings the files of the models along
	DString message;
	String exe_path;
	TextureSettings tex;          // the texture dialog's last settings
	bool tex_chosen;              // false: the dialog starts from the target's game
}

// archives on show or used by a running job are closed when they are no
// longer in use, not when the cache evicts them
List{Archive*} busy_archives;
List{Archive*} deferred_close;

fn bool archive_in_use(Archive* a)
{
	foreach (b : busy_archives) if (a == b) return true;
	foreach (b : model.open) if (a == b) return true;
	return preview_pinned(a) || convert_pinned(a) || picture_pinned(a);
}

fn void evict_archive(Archive* a)
{
	if (archive_in_use(a))
	{
		deferred_close.push(a);
		return;
	}
	a.close();
}

<* Closes the evicted archives that nothing uses any more. *>
fn void close_unused_archives()
{
	for (sz i = deferred_close.len(); i > 0; i--)
	{
		Archive* a = deferred_close[i - 1];
		if (archive_in_use(a)) continue;
		a.close();
		deferred_close.remove_at(i - 1);
	}
}

fn void evict_header(char[] bytes) => free(bytes.ptr);

fn void Model.init(&self, String exe)
{
	*self = {};
	self.archives.init(3_000_000, &evict_archive);   // cost = number of entries
	self.headers.init(4096, &evict_header);          // cost = entries kept
	self.open.init(mem);
	self.picked.init(mem);
	self.starts.init(mem);
	self.starts.push(0);
	busy_archives.init(mem);
	self.tree.init();
	self.selection.init(mem);
	self.seen.init(mem);
	self.message.init(mem);
	self.project.init();
	deferred_close.init(mem);
	self.focus = -1;
	self.exe_path = exe;
	self.extract_related = true;
	self.settings_dir = settings::folder(mem, exe);
	self.settings = settings::load(mem, self.settings_dir);
	switch (self.settings.theme)
	{
		case SYSTEM: self.dark = detection::system_prefers_dark() ?? true;
		case DARK: self.dark = true;
		case LIGHT: self.dark = false;
	}
	self.theme_override = self.settings.theme != SYSTEM;
	// the list in settings.toml; detection only the first time (no file yet) or when the user turned auto_detect on
	self.games.init(mem);
	detection::open_saved_games(mem, &self.games, self.settings.games.array_view());
	if (!self.settings.exists || self.settings.auto_detect)
	{
		List{DetectedGame} found = detection::detect_all(mem);
		if (detection::merge_games(&self.games, &found) || !self.settings.exists)
		{
			self.settings.add_games(&self.games);
			self.save_settings();
		}
	}
	self.project.options.target = self.games.len() ? self.games[0].def.default_target : SKYRIM_SE;
	self.set_message("Ready. %d %s in the list.", self.games.len(), self.games.len() == 1 ? "game" : "games");
	self.dirty = DIRTY_ALL;
}

macro void Model.set_message(&self, String fmt, ...)
{
	self.message.clear();
	self.message.appendf(fmt, ...$vaarg);
	self.dirty |= DIRTY_STATUS;
}

fn sz Model.item_count(&self)
{
	switch (self.mode)
	{
		case ARCHIVE: return self.starts[self.open.len()];
		case PROJECT: return self.project.files.len();
		case EMPTY: return 0;
	}
}

<* The archive and entry of a combined index (a tree node's `entry` in archive mode). *>
fn ExtractItem Model.ref(&self, sz i)
{
	// binary search for the last archive starting at or before i
	sz lo = 0;
	sz hi = self.open.len() - 1;
	while (lo < hi)
	{
		sz mid = (lo + hi + 1) / 2;
		if (self.starts[mid] <= i)
		{
			lo = mid;
		}
		else
		{
			hi = mid - 1;
		}
	}
	return { self.open[lo], i - self.starts[lo] };
}

fn Entry* Model.entry(&self, sz i)
{
	ExtractItem r = self.ref(i);
	return r.archive.entries.get_ref(r.index);
}

fn String Model.item_path(&self, sz i)
{
	return self.mode == ARCHIVE ? self.entry(i).path : self.project.files[i].path;
}

fn bool Model.is_open(&self, String file_path)
{
	foreach (a : self.open) if (a.file_path == file_path) return true;
	return false;
}

fn long Model.open_size(&self)
{
	long total;
	foreach (a : self.open) total += (long)a.total_size;
	return total;
}

fn Item item_of(void* context, sz i) @private
{
	Model* m = context;
	if (m.mode == ARCHIVE)
	{
		Entry* e = m.entry(i);
		return { e.path, (long)e.size, e.compressed ? (long)e.packed_size : (long)e.size, true };
	}
	StagedFile* f = m.project.files.get_ref(i);
	return { f.path, f.size, f.size, f.included };
}

<*
 The names a "tag:" word of the file filter is matched against (temp memory):
 the texture type's key and label, and each part of a label like
 "Height / Parallax". A texture whose name doesn't tell (the grey "Diffuse?")
 is "diffuse" too. None for a file that is no texture.
*>
fn String[] Model.tag_names(&self, sz i)
{
	TexTag tag;
	bool tagged;
	if (!self.texture_tag(i, &tag, &tagged)) return {};
	List{String} names;
	names.init(tmem);
	names.push(tag.key());
	if (tag == AUTO)
	{
		names.push("diffuse");
	}
	else
	{
		String label = tag.label();
		names.push(label);
		if (label.contains(" / ")) names.push_all(label.tsplit(" / "));
	}
	return names.array_view();
}

<* Rebuilds the tree from the archive / project and the filter. *>
fn void Model.rebuild_tree(&self)
{
	sz n = self.item_count();
	@pool()
	{
		bool[] keep;
		self.filtered = self.filter.len > 0;
		if (self.filtered)
		{
			keep = mem::talloc_array(bool, n);
			// the texture types are only worked out when the filter asks for them
			bool tags = pattern::has_tag_words(self.filter);
			for (sz i = 0; i < n; i++)
			{
				keep[i] = pattern::matches_file(self.filter, self.item_path(i), tags ? self.tag_names(i) : {});
			}
		}
		// the empty folders made in a project show unless a filter is on
		String[] made = self.mode == PROJECT && !self.filtered ? self.project.folders.array_view() : {};
		self.tree.build(n, &item_of, self, keep, made);
	};
	self.selection.clear();
	self.focus = -1;
	self.selected_files = 0;
	self.selected_bytes = 0;
	self.dirty |= DIRTY_TREE | DIRTY_DETAILS | DIRTY_STATUS;
}

<* Switches the view to an archive, a project or nothing. *>
fn void Model.show(&self, Mode mode)
{
	self.mode = mode;
	self.rebuild_tree();
	self.dirty |= DIRTY_GAMES;
}

<* Entries (or staged files) of the selection; every file when the selection is empty and `all`. *>
fn void Model.selected_entries(&self, List{sz}* out)
{
	@pool()
	{
		self.tree.collect(self.selection.array_view(), out, &self.seen);
	};
}

fn bool Model.selection_contains(&self, int id)
{
	foreach (s : self.selection) if (s == id) return true;
	return false;
}

fn void Model.update_selection_stats(&self)
{
	List{sz} entries;
	entries.init(tmem);
	self.selected_entries(&entries);
	self.selected_files = entries.len();
	self.selected_bytes = 0;
	foreach (i : entries) self.selected_bytes += item_of(self, i).size;
	self.dirty |= DIRTY_STATUS | DIRTY_DETAILS;
}

fn DetectedGame*? Model.game_of_archive(&self, String file_path)
{
	foreach (&g : self.games)
	{
		foreach (&a : g.archives)
		{
			if (a.path == file_path) return g;
		}
	}
	return io::FILE_NOT_FOUND~;
}

fn void Model.fail(&self, fault err, String subject, String file = $$FILE, String func = $$FUNC, int line = $$LINE)
{
	diagnostics::log_error(err, subject, file, func, line);
	show_error(diagnostics::describe(err, subject, file, func, line));
	self.set_message("%s", diagnostics::describe_fault(err));
}

// ---------------------------------------------------------------- update

fn void Model.update(&self, Msg msg)
{
	switch (msg.kind)
	{
		case OPEN_ARCHIVE_DIALOG:
			String[]? picked = ask_open_archives();
			if (try picked) self.open_archives(picked);
		case OPEN_ARCHIVE:
			if ((OpenMode)msg.value == TOGGLE)
			{
				self.toggle_archive(msg.text);
			}
			else
			{
				String[1] one = { msg.text };
				self.open_archives(&one);
			}
		case OPEN_ARCHIVES:
			self.open_archives(msg.paths);
		case CLOSE_ARCHIVES:
			if (self.mode != ARCHIVE) break;
			sz count = self.open.len();
			self.open.clear();
			self.open_changed();   // the view empties; the archives stay cached for a quick reopen
			self.set_message("Closed %d archive%s.", count, count == 1 ? "" : "s");
		case PICK_ARCHIVES:
			self.picked.clear();
			foreach (p : msg.paths) self.picked.push(p);
			// parse them in the background while the user decides
			foreach (p : msg.paths[:math::min(msg.paths.len, (sz)PREFETCH_QUEUE_MAX)]) prefetch(p);
			if (msg.paths.len == 1)
			{
				self.set_message("%s selected. Double-click, Enter or right-click › Open to open it.", path_name(msg.paths[0]));
			}
			else if (msg.paths.len > 1)
			{
				self.set_message("%d archives selected. Double-click, Enter or right-click › Open to show them together.", msg.paths.len);
			}
			else
			{
				self.set_message("No archive selected.");
			}
			self.dirty |= DIRTY_GAMES;
		case TOGGLE_GAME:
			if (msg.index < self.expanded.len) self.expanded[msg.index] = !self.expanded[msg.index];
			self.dirty |= DIRTY_GAMES;
		case SELECT_ALL:
			self.selection.clear();
			if (self.tree.len()) foreach (id : self.tree.children_of(0)) self.selection.push(id);
			self.update_selection_stats();
			self.dirty |= DIRTY_SELECTION;
		case SELECT_NONE:
			self.selection.clear();
			self.update_selection_stats();
			self.dirty |= DIRTY_SELECTION;
		case SELECTION_CHANGED:
			self.selection.clear();
			foreach (id : msg.nodes) self.selection.push(id);
			self.focus = (int)msg.index;
			self.update_selection_stats();
		case ITEM_ACTIVATED:
			if (msg.index > 0 && msg.index < self.tree.len() && !self.tree.is_folder((int)msg.index))
			{
				self.preview(self.tree.node((int)msg.index).entry);
			}
		case CONVERT_MODELS:
			self.convert_models(msg.value == 1 ? FBX : OBJ);
		case EXPORT_TEXTURES:
			self.export_textures(PictureFormat::from_ordinal((int)msg.value));
		case UPSCALE_TEXTURES:
			self.ask_upscale();
		case UPSCALE_CONFIRMED:
			self.tex = msg.tex;
			self.tex_chosen = true;
			self.start_upscale();
		case PREVIEW_MODELS:
			self.preview_models();
		case TOGGLE_INCLUDE:
			self.toggle_include();
		case SET_TAG:
			self.set_tag(TexTag::values[math::clamp((sz)msg.value, 0, TexTag::len - 1)]);
		case DELETE_FILES:
			self.delete_selected();
		case RENAME_ITEM:
			self.rename_item((int)msg.index, msg.text);
		case NEW_FOLDER:
			self.new_folder((int)msg.index, msg.text);
		case MOVE_ITEMS:
			self.move_selected((int)msg.index);
		case FILTER:
			if (self.filter.len) free(self.filter.ptr);
			self.filter = msg.text.copy(mem);
			self.rebuild_tree();
		case EXTRACT_SELECTED:
			self.extract(false);
		case EXTRACT_ALL:
			self.extract(true);
		case CANCEL_JOB:
			if (self.job && self.job.is_running())
			{
				self.job.cancel();
				self.set_message("Cancelling…");
			}
		case TICK:
			self.on_tick();
		case JOB_PROGRESS:
			self.poll_job();
		case NEW_PROJECT:
			self.project.reset();
			self.project.options.target = self.games.len() ? self.games[0].def.default_target : SKYRIM_SE;
			self.show(PROJECT);
			self.set_message("New project. Add a folder, or drop files and folders from Explorer on the tree.");
			self.dirty |= DIRTY_PROJECT | DIRTY_OPTIONS;
		case RENAME_PROJECT:
			String name = msg.text.trim();
			if (!name.len) name = "Untitled";
			if (name == self.project.name) break;
			self.project.name = self.project.keep(name);
			self.project.dirty = true;
			self.dirty |= DIRTY_PROJECT;
		case OPEN_PROJECT:
			String? p = ask_open_project();
			if (catch p) break;
			self.load_project(p);
		case SAVE_PROJECT:
			self.save_project();
		case ADD_FOLDER:
			String? dir = ask_folder("Choose the folder to pack (it becomes the archive root)");
			if (catch dir) break;
			self.stage(dir);
		case SHOW_PROJECT:
			self.show_project();
		case BUILD:
			self.build();
		case BUILD_CONFIRMED:
			self.tex = msg.tex;
			self.tex_chosen = true;
			self.start_build(msg.value != 0);
		case SET_TARGET:
			Target t = Target::values[math::clamp(msg.index, 0, Target::len - 1)];
			self.project.options.target = t;
			if (!t.can_compress()) self.project.options.compress = false;
			self.project.dirty = true;
			self.dirty |= DIRTY_OPTIONS | DIRTY_PROJECT;
		case SET_LEVEL:
			sz idx = math::clamp(msg.index, 0, (sz)LEVELS.len - 1);
			self.project.options.compress = idx > 0;
			self.project.options.level = idx > 0 ? LEVELS[idx] : 6;
			self.project.dirty = true;
			self.dirty |= DIRTY_OPTIONS;
		case SET_RETAIN:
			self.project.options.retain_strings = msg.value != 0;
			self.project.dirty = true;
		case SET_EMBED:
			self.project.options.embed_names = msg.value != 0;
			self.project.dirty = true;
		case SET_ALIGN:
			self.project.options.align_blocks = msg.value != 0;
			self.project.dirty = true;
		case SET_AUTO_FLAGS:
			self.project.options.auto_flags = msg.value != 0;
			self.project.dirty = true;
			self.dirty |= DIRTY_OPTIONS | DIRTY_PROJECT;
		case SET_SPLIT:
			self.project.options.split_textures = msg.value != 0;
			self.project.dirty = true;
			self.dirty |= DIRTY_PROJECT;
		case SET_PROCESSES:
			self.use_processes = msg.value != 0;
		case SET_RELATED:
			self.extract_related = msg.value != 0;
		case TOGGLE_THEME:
			self.dark = !self.dark;
			// back to the system's own look: follow the system again
			bool system_dark = detection::system_prefers_dark() ?? !self.dark;
			self.theme_override = system_dark != self.dark;
			self.settings.theme = self.theme_override ? (self.dark ? ThemeMode.DARK : ThemeMode.LIGHT) : ThemeMode.SYSTEM;
			self.save_settings();
			self.dirty |= DIRTY_THEME;
		case SHOW_LOGS:
			@pool()
			{
				raven::action_fire(string::tformat_zstr("open:%s", diagnostics::log_dir()), raven::INVALID_ID);
			};
		case DROP_FILES:
			self.drop_files(msg.paths, (int)msg.index);
		case ADD_GAME:
			String? dir = ask_folder("Add a game: choose its install folder or its Data folder");
			if (catch dir) break;
			GameId? id = detection::identify_folder(dir);
			if (try id)
			{
				self.add_game(id, dir);
				break;
			}
			// the folder doesn't tell: the user does (the menu sends ADD_GAME_AS)
			self.set_message("Which game is in %s? Pick it in the menu.", dir);
			show_game_picker(dir);
		case ADD_GAME_AS:
			self.add_game(GameId::from_ordinal((int)msg.value), msg.text);
		case REMOVE_GAME:
			self.remove_game(msg.index);
		case AUTO_DETECT:
			self.auto_detect();
	}
}

// ---------------------------------------------------------------- adding and removing games

<* Adds the game in `folder` (its install or Data folder) to the explorer and to settings.toml.
   A Steam or GOG folder keeps its store's logo; any other is marked as added. *>
fn void Model.add_game(&self, GameId id, String folder)
{
	GameDef def = detection::def_of(id);
	DetectedGame? g = detection::open_folder(mem, id, folder, MANUAL);
	if (catch g)
	{
		self.set_message("No archives found in %s: choose the game's install folder or its %s folder.", folder, def.data_dir);
		show_toast("No game archives in that folder", false);
		return;
	}
	if (detection::is_listed(&self.games, g.data_dir))
	{
		self.set_message("%s in %s is already in the list.", def.title, g.install_dir);
		show_toast("That game is already in the list", false);
		g.free();
		return;
	}
	if (self.games.len() >= self.expanded.len)
	{
		g.free();
		self.set_message("The list is full: remove a game first.");
		return;
	}
	Store store = detection::store_of(g.install_dir);
	if (store != OTHER) g.store = store;
	sz at = detection::insert_game(&self.games, g);
	detection::mark_shared(&self.games);
	// the explorer's entries after it move down one
	for (sz i = self.expanded.len - 1; i > at; i--) self.expanded[i] = self.expanded[i - 1];
	self.expanded[at] = true;
	self.settings.add_game(id, g.store, g.data_dir);
	self.save_settings();
	self.set_message("%s added from %s.", def.title, folder);
	self.dirty |= DIRTY_GAME_LIST | DIRTY_GAMES | DIRTY_STATUS;
}

<* Takes a game out of the explorer and settings.toml (its files stay where they
   are). It stays out until its folder is added again or Auto Detect finds it. *>
fn void Model.remove_game(&self, sz index)
{
	if (index >= self.games.len()) return;
	DetectedGame* g = self.games.get_ref(index);
	String title = g.def.title;
	self.settings.remove_game(g.data_dir);
	@pool()
	{
		// its archives leave the selection (those on show stay until closed)
		for (sz i = self.picked.len(); i > 0; i--)
		{
			foreach (&a : g.archives)
			{
				if (a.path != self.picked[i - 1]) continue;
				self.picked.remove_at(i - 1);
				break;
			}
		}
	};
	g.free();
	self.games.remove_at(index);
	detection::mark_shared(&self.games);
	for (sz i = index; i + 1 < self.expanded.len; i++) self.expanded[i] = self.expanded[i + 1];
	self.save_settings();
	self.set_message("%s removed from the list. Its files were not touched; + Add Game or Auto Detect brings it back.", title);
	self.dirty |= DIRTY_GAME_LIST | DIRTY_GAMES | DIRTY_STATUS;
}

<* Looks for installed games again and adds those missing from the list (removed ones too). *>
fn void Model.auto_detect(&self)
{
	List{DetectedGame} found = detection::detect_all(mem);
	sz total = found.len();
	int added;
	@pool()
	{
		// which entries are open, by folder, so they stay open as games join the list
		List{String} open;
		open.init(tmem);
		foreach (i, &g : self.games)
		{
			if (i < self.expanded.len && self.expanded[i]) open.push(detection::folder_key(g.data_dir));
		}
		added = detection::merge_games(&self.games, &found);
		while (self.games.len() > self.expanded.len)
		{
			self.games.get_ref(self.games.len() - 1).free();
			self.games.remove_at(self.games.len() - 1);
		}
		foreach (i, &g : self.games)
		{
			String key = detection::folder_key(g.data_dir);
			self.expanded[i] = false;
			foreach (k : open) if (k == key) self.expanded[i] = true;
		}
	};
	self.settings.add_games(&self.games);
	self.save_settings();
	switch
	{
		case !total:
			self.set_message("Auto Detect found no installed games. Use + Add Game to choose a game's folder.");
		case !added:
			self.set_message("Auto Detect found %d %s, all already in the list.", total, total == 1 ? "game" : "games");
		default:
			self.set_message("Auto Detect added %d %s to the list.", added, added == 1 ? "game" : "games");
	}
	@pool()
	{
		show_toast(added ? string::tformat("%d %s added", added, added == 1 ? "game" : "games") : "No new games found", added > 0);
	};
	self.dirty |= DIRTY_GAME_LIST | DIRTY_GAMES | DIRTY_STATUS;
}

fn void Model.save_settings(&self) @private
{
	if (catch err = self.settings.save(self.settings_dir))
	{
		self.fail(err, "settings.toml");
	}
}

<* Space in a project: the selected files leave or join the build (all take the opposite of the first). *>
fn void Model.toggle_include(&self)
{
	if (self.mode != PROJECT || !self.selection.len()) return;
	@pool()
	{
		List{sz} files;
		files.init(tmem);
		self.selected_entries(&files);
		if (!files.len()) return;
		bool value = !self.project.files[files[0]].included;
		foreach (i : files) self.project.files[i].included = value;
		foreach (&n : self.tree.nodes)
		{
			if (n.entry >= 0) n.included = self.project.files[n.entry].included;
		}
		self.project.dirty = true;
		self.set_message("%s %d file(s) %s the build.", value ? "Added" : "Removed", files.len(), value ? "to" : "from");
	};
	self.dirty |= DIRTY_INCLUDE | DIRTY_PROJECT | DIRTY_DETAILS;
}

fn bool is_texture_path(String p) => p.len > 4 && p[p.len - 4..].to_lower_tcopy() == ".dds";

<* Right click › texture type in a project: the selected textures are tagged (AUTO: what their names say). *>
fn void Model.set_tag(&self, TexTag tag)
{
	if (self.mode != PROJECT || !self.selection.len()) return;
	@pool()
	{
		List{sz} files;
		files.init(tmem);
		self.selected_entries(&files);
		sz count = 0;
		foreach (i : files)
		{
			StagedFile* f = self.project.files.get_ref(i);
			if (!is_texture_path(f.path)) continue;
			f.tag = tag;
			count++;
		}
		if (!count)
		{
			self.set_message("Only textures (.dds) can be tagged.");
			return;
		}
		self.project.dirty = true;
		if (tag == AUTO)
		{
			self.set_message("%d texture(s) are typed from their names again.", count);
		}
		else
		{
			self.set_message("Tagged %d texture(s) as %s.", count, tag.label());
		}
	};
	self.dirty |= DIRTY_TAGS | DIRTY_PROJECT | DIRTY_DETAILS;
}

<* Delete in a project: the selected files and folders leave the project (the files on disk stay). *>
fn void Model.delete_selected(&self)
{
	if (self.mode != PROJECT || !self.selection.len()) return;
	@pool()
	{
		List{sz} files;
		files.init(tmem);
		self.selected_entries(&files);
		// empty folders made in the app go too
		sz folders = 0;
		foreach (id : self.selection)
		{
			if (id > 0 && id < self.tree.len() && self.tree.is_folder(id)) folders += self.project.remove_folder(self.tree.path_of(id, tmem));
		}
		if (!files.len() && !folders) return;
		self.project.remove(files.array_view());
		self.rebuild_tree();
		if (files.len())
		{
			self.set_message("Removed %d file(s) from the project. The files on disk are not touched.", files.len());
		}
		else
		{
			self.set_message("Removed %d empty folder(s) from the project.", folders);
		}
	};
	self.dirty |= DIRTY_PROJECT;
}

<* Rename in a project: the file or folder of `node` takes `name` inside the archive. *>
fn void Model.rename_item(&self, int node, String name)
{
	if (self.mode != PROJECT || node <= 0 || node >= self.tree.len()) return;
	@pool()
	{
		String old = self.tree.path_of(node, tmem);
		bool folder = self.tree.is_folder(node);
		bool changed;
		sz? moved = self.project.rename(old, name, folder, &changed);
		if (catch err = moved)
		{
			if (err == project::NAME_TAKEN)
			{
				self.set_message("Not renamed: \"%s\" is already in that folder.", name.trim());
			}
			else
			{
				self.set_message("Not renamed: a name can't be empty or hold \\ / : * ? \" < > |.");
			}
			return;
		}
		if (!changed) return;
		self.rebuild_tree();
		if (folder)
		{
			self.set_message("Renamed the folder %s to %s (%d file(s) moved).", old, name.trim(), moved);
		}
		else
		{
			self.set_message("Renamed %s to %s.", old, name.trim());
		}
	};
	self.dirty |= DIRTY_PROJECT;
}

<*
 The selected nodes that are not inside another selected one: what a drag
 or a drag out takes (a selected folder brings what is below it). Temp memory.
*>
fn int[] Model.top_selection(&self)
{
	List{int} tops;
	tops.init(tmem);
	bool[] selected = mem::talloc_array(bool, self.tree.len());
	foreach (&b : selected) *b = false;
	foreach (id : self.selection) if (id > 0 && id < selected.len) selected[id] = true;
	foreach (id : self.selection)
	{
		if (id <= 0 || id >= selected.len) continue;
		bool nested = false;
		for (int up = self.tree.node(id).parent; up > 0; up = self.tree.node(up).parent)
		{
			if (selected[up]) nested = true;
		}
		if (!nested) tops.push(id);
	}
	return tops.array_view();
}

<*
 A drag inside the project tree: the selected files and folders move into
 the folder `node` (0: the root). Only their paths in the archive change;
 the files on disk are not touched.
*>
fn void Model.move_selected(&self, int node)
{
	if (self.mode != PROJECT || node < 0 || node >= self.tree.len() || !self.selection.len()) return;
	@pool()
	{
		int folder = self.tree.folder_of(node);
		String into = self.tree.path_of(folder, tmem);
		int[] tops = self.top_selection();
		String[] items = mem::talloc_array(String, tops.len);
		bool[] folders = mem::talloc_array(bool, tops.len);
		foreach (i, id : tops)
		{
			items[i] = self.tree.path_of(id, tmem);
			folders[i] = self.tree.is_folder(id);
		}
		sz? moved = self.project.move(items, folders, into);
		if (catch err = moved)
		{
			if (err == project::MOVE_INTO_ITSELF)
			{
				self.set_message("Not moved: a folder can't go inside itself.");
			}
			else
			{
				self.set_message("Not moved: an item with the same name is already in %s.", into.len ? into : "the root");
			}
			return;
		}
		bool changes = false;
		foreach (item : items) if (formats::split_dir(item)[0] != into) changes = true;
		if (!changes) return;   // dropped where they already are
		self.rebuild_tree();
		self.set_message("Moved %d file(s) to %s. The files on disk are not touched.", moved, into.len ? into : "the root");
	};
	self.dirty |= DIRTY_PROJECT;
}

<* New Folder in a project: an empty folder named `name` in the folder of `node` (0: the root). *>
fn void Model.new_folder(&self, int node, String name)
{
	if (self.mode != PROJECT || node < 0 || node >= self.tree.len()) return;
	@pool()
	{
		String parent = self.tree.path_of(self.tree.folder_of(node), tmem);
		String? made = self.project.add_folder(parent, name);
		if (catch err = made)
		{
			if (err == project::NAME_TAKEN)
			{
				self.set_message("No folder made: \"%s\" is already there.", name.trim());
			}
			else
			{
				self.set_message("No folder made: a name can't be empty or hold \\ / : * ? \" < > |.");
			}
			return;
		}
		self.rebuild_tree();
		self.set_message("Made the folder %s. Drop files on it to add them there.", made);
	};
	self.dirty |= DIRTY_PROJECT;
}

<* The tag of the selected project textures (`mixed` when they differ); false when none is selected. *>
fn bool Model.selected_tag(&self, TexTag* tag, bool* mixed)
{
	*tag = AUTO;
	*mixed = false;
	sz count = 0;
	@pool()
	{
		List{sz} files;
		files.init(tmem);
		self.selected_entries(&files);
		foreach (i : files)
		{
			StagedFile* f = self.project.files.get_ref(i);
			if (!is_texture_path(f.path)) continue;
			if (count && f.tag != *tag) *mixed = true;
			*tag = f.tag;
			count++;
		}
	};
	return count > 0;
}

<*
 The texture type a project file shows in the tree: the tag set by hand
 (`tagged`), else what its name says (AUTO when it does not tell).
 False for files that are not textures.
*>
fn bool Model.texture_tag(&self, sz entry, TexTag* tag, bool* tagged)
{
	if (entry < 0) return false;
	if (self.mode == ARCHIVE)
	{
		// an archive's files can't be tagged by hand: what their names say
		if (entry >= self.item_count()) return false;
		String path = self.entry(entry).path;
		if (!is_texture_path(path)) return false;
		*tagged = false;
		*tag = textures::tag_from_name(path);
		return true;
	}
	if (entry >= self.project.files.len()) return false;
	StagedFile* f = self.project.files.get_ref(entry);
	if (!is_texture_path(f.path)) return false;
	*tagged = f.tag != AUTO;
	*tag = *tagged ? f.tag : textures::tag_from_name(f.path);
	return true;
}

<* An archive from the cache, opened when it is not there. *>
fn Archive*? Model.get_archive(&self, String file_path)
{
	prefetch_claim(file_path);  // opened in the background already, or being opened
	Archive*? cached = self.archives.get(file_path);
	if (try cached) return cached;
	diagnostics::set_activity("opening", file_path);
	defer diagnostics::set_activity("idle", "");
	Archive* a = formats::open(file_path)!;
	self.archives.put(file_path, a, math::max((sz)1, a.len()));
	return a;
}

<* Shows `paths` together, in one tree (the archives that fail to open are reported and left out). *>
fn void Model.open_archives(&self, String[] paths)
{
	if (!paths.len) return;
	List{Archive*} opened;
	opened.init(mem);
	foreach (p : paths)
	{
		bool twice = false;
		foreach (a : opened) if (a.file_path == p) twice = true;
		if (twice) continue;
		// keep the ones opened so far in use while the cache makes room
		self.open.clear();
		self.open.push_all(opened.array_view());
		Archive*? a = self.get_archive(p);
		if (catch err = a)
		{
			self.fail(err, p);
			continue;
		}
		opened.push(a);
	}
	self.open.free();
	self.open = opened;
	self.open_changed();
}

<* Ctrl+click: adds an archive to those on show, or removes it. *>
fn void Model.toggle_archive(&self, String file_path)
{
	if (self.mode != ARCHIVE)
	{
		String[1] one = { file_path };
		self.open_archives(&one);
		return;
	}
	foreach (i, a : self.open)
	{
		if (a.file_path == file_path)
		{
			self.open.remove_at(i);
			self.open_changed();
			return;
		}
	}
	Archive*? a = self.get_archive(file_path);
	if (catch err = a)
	{
		self.fail(err, file_path);
		return;
	}
	self.open.push(a);
	self.open_changed();
}

fn void Model.open_changed(&self)
{
	self.starts.clear();
	sz total = 0;
	foreach (a : self.open)
	{
		self.starts.push(total);
		total += a.len();
	}
	self.starts.push(total);
	close_unused_archives();
	if (!self.open.len())
	{
		self.show(EMPTY);
		self.set_message("No archive open.");
		return;
	}
	self.show(ARCHIVE);
	if (self.open.len() == 1)
	{
		Archive* a = self.open[0];
		self.set_message("Opened %s: %d files, %s uncompressed.", path_name(a.file_path), a.len(), human_size(a.total_size));
	}
	else
	{
		self.set_message("Showing %d archives together: %s files, %s uncompressed. Right-click an archive to add or remove one.",
			self.open.len(), thousands(total), human_size(self.open_size()));
	}
}

fn bool is_archive_path(String p) @private
{
	String lower = p.to_lower_tcopy();
	return lower.ends_with(".bsa") || lower.ends_with(".ba2");
}

<*
 Files dropped from the file manager on the window (`target` < 0) or on a
 node of the tree. An archive opens; a project loads; other files and
 folders are added to the project, inside the folder they were dropped on.
*>
fn void Model.drop_files(&self, String[] paths, int target)
{
	if (!paths.len) return;
	@pool()
	{
		// archives open together
		List{String} archives;
		archives.init(tmem);
		foreach (p : paths) if (is_archive_path(p)) archives.push(p);
		if (archives.len())
		{
			self.open_archives(archives.array_view());
			return;
		}
		foreach (p : paths)
		{
			if (p.to_lower_tcopy().ends_with("." +++ project::EXTENSION))
			{
				self.load_project(p);
				return;
			}
		}
		// a single folder on an empty project becomes its source, like Add Folder…
		if (paths.len == 1 && file::is_dir(paths[0]) && !self.project.files.len() && !self.project.source.len)
		{
			self.stage(paths[0]);
			return;
		}
		String into = "";
		if (self.mode == PROJECT && target > 0) into = self.tree.path_of(self.tree.folder_of(target), tmem);
		sz? added = self.project.add_paths(paths, into);
		if (catch err = added)
		{
			self.fail(err, paths[0]);
			return;
		}
		bool switched = self.mode != PROJECT;
		self.show_project();
		self.set_message("Added %d file(s) to the project%s%s.", added, into.len ? " in " : "", into);
		if (switched) show_toast(string::tformat("%d file(s) added to project %s", added, self.project.name), true);
	};
}

<* Double click: extract the file to a temporary folder and open it with the system. *>
fn void Model.preview(&self, sz index)
{
	@pool()
	{
		String target;
		if (self.mode == PROJECT)
		{
			target = self.project.location(self.project.files.get_ref(index), tmem);
			if (is_archive_path(target))
			{
				// a staged .bsa / .ba2 opens here, where its files can be seen and extracted
				String[1] one = { target };
				self.open_archives(&one);
				return;
			}
		}
		else
		{
			ExtractItem r = self.ref(index);
			String file = r.archive.entries[r.index].path;
			String dir = formats::path_join(tmem, temp_dir(), "bam_preview");
			String? starfield = meshes::extract_for_nifskope(r.archive, r.index, dir);
			if (try starfield)
			{
				target = starfield;
			}
			else
			{
				if (catch err = r.archive.extract(r.index, dir))
				{
					self.fail(err, file);
					return;
				}
				target = formats::path_join(tmem, dir, file);
			}
		}
		raven::action_fire(string::tformat_zstr("open:%s", target), raven::INVALID_ID);
		self.set_message("Opened %s", self.mode == PROJECT ? target : string::tformat("a temporary copy of %s", self.item_path(index)));
	};
}

fn String temp_dir()
{
	return env::tget_var(env::WIN32 ? "TEMP" : "TMPDIR") ?? "/tmp";
}

fn void Model.extract(&self, bool all)
{
	if (self.mode != ARCHIVE || !self.open.len())
	{
		self.set_message("Open an archive first.");
		return;
	}
	if (self.job && self.job.is_running())
	{
		self.set_message("Wait for the current operation to finish (or cancel it).");
		return;
	}
	List{sz} indices;
	indices.init(mem);
	defer indices.free();
	if (all)
	{
		for (sz i = 0; i < self.item_count(); i++) indices.push(i);
	}
	else
	{
		self.selected_entries(&indices);
	}
	if (!indices.len())
	{
		self.set_message("Nothing selected: select files or folders in the tree, or use Extract All.");
		return;
	}
	String? out = ask_folder("Extract to…");
	if (catch out) return;
	List{ExtractItem} items;
	items.init(mem, indices.len());
	defer items.free();
	foreach (i : indices) items.push(self.ref(i));
	// Extract Selected: the files the selected models need come along (textures, materials, Starfield's .mesh files)
	bool related = !all && self.extract_related;
	self.start_job(jobs::start_extract(items.array_view(), out, self.use_processes, self.exe_path, related, self.open.array_view()), out);
	busy_archives.clear();
	busy_archives.push_all(self.open.array_view());
	self.set_message("Extracting %d files to %s…", indices.len(), out);
}

<*
 Drag out to the file manager: writes the selected items into a fresh
 temporary folder, keeping the folder of each selected item ("armor\iron.nif"
 when "armor" is dragged), and returns the top-level paths to hand over.
*>
fn String[]? Model.export_selection(&self)
{
	if (!self.selection.len()) return formats::NOTHING_TO_BUILD~;
	String[] result = mem::talloc_array(String, self.selection.len());
	sz count = 0;
	{
		// the top-level items: skip those inside another selected one
		List{int} tops;
		tops.init(tmem);
		List{bool} selected;
		selected.init(tmem);
		for (sz k = 0; k < self.tree.len(); k++) selected.push(false);
		foreach (id : self.selection) selected[id] = true;
		foreach (id : self.selection)
		{
			bool nested = false;
			for (int up = self.tree.node(id).parent; up > 0; up = self.tree.node(up).parent)
			{
				if (selected[up]) nested = true;
			}
			if (!nested) tops.push(id);
		}

		if (self.mode == PROJECT)
		{
			// staged files are already on disk: hand them over as they are
			foreach (id : tops)
			{
				if (self.tree.is_folder(id)) continue;
				result[count++] = self.project.location(self.project.files.get_ref(self.tree.node(id).entry), tmem);
			}
			return result[:count];
		}

		List{sz} entries;
		entries.init(tmem);
		self.tree.collect(tops.array_view(), &entries, &self.seen);
		long total = 0;
		foreach (i : entries) total += self.entry(i).size;
		if (total > DRAG_MAX_BYTES) return SELECTION_TOO_LARGE~;

		String dir = formats::path_join(tmem, temp_dir(), string::tformat("bam_drag\\%d", (long)clock::now()));
		foreach (id : tops)
		{
			String folder = self.tree.path_of(self.tree.node(id).parent, tmem);
			List{sz} files;
			files.init(tmem);
			int[1] one = { id };
			self.tree.collect(&one, &files, &self.seen);
			foreach (i : files)
			{
				ExtractItem r = self.ref(i);
				String p = r.archive.entries[r.index].path;
				String rel = folder.len ? p[folder.len + 1..] : p;
				r.archive.extract_as(r.index, formats::path_join(tmem, dir, rel))!;
			}
			result[count++] = formats::path_join(tmem, dir, self.tree.node(id).name);
		}
	}
	return result[:count];
}

fn void Model.start_job(&self, Job* job, String target)
{
	if (self.job) self.job.free();
	self.job = job;
	if (self.job_target.len) free(self.job_target.ptr);
	self.job_target = target.copy(mem);
	self.dirty |= DIRTY_JOB | DIRTY_STATUS;
}

fn void Model.on_tick(&self)
{
	self.tick++;
	self.dirty |= DIRTY_STATUS;
	// follow the system's dark / light mode unless the user picked one
	if (!self.theme_override && self.tick % 8 == 0)
	{
		bool? dark = detection::system_prefers_dark();
		if (try dark && dark != self.dark)
		{
			self.dark = dark;
			self.dirty |= DIRTY_THEME;
		}
	}
	self.poll_job();
}

<*
 Shows where the job is (DIRTY_JOB: the bar and the counts), and once it
 has ended, its result. Every frame while it runs (JOB_PROGRESS), so the
 progress follows the workers live; the tick does it too.
*>
fn void Model.poll_job(&self)
{
	if (!self.job) return;
	self.dirty |= DIRTY_JOB;
	if (self.job.is_running()) return;
	Job* job = self.job;
	self.job = null;
	busy_archives.clear();
	close_unused_archives();
	String verb = job.kind == EXTRACT ? "Extracted" : job.kind == UPSCALE ? "Upscaled" : "Built";
	switch (job.get_state())
	{
		case DONE:
			self.set_message("%s %d files (%s) in %.1fs → %s", verb, job.done.load(), human_size(job.bytes.load()), job.seconds, self.job_target);
			if (job.kind == BUILD)
			{
				if (job.archive_count() <= 1) show_toast(string::tformat("Archive built: %s", path_name(self.job_target)), true);
				if (job.archive_count() > 1)
				{
					DString names;
					names.tinit();
					foreach (k, o : job.outs) names.appendf("%s%s", k ? ", " : "", path_name(o));
					show_toast(string::tformat("%d archives built: %s", job.archive_count(), names.str_view()), true);
					self.set_message("Built %d archives in %.1fs: %s", job.archive_count(), job.seconds, names.str_view());
				}
				if (job.process_textures)
				{
					self.set_message("Built %s in %.1fs. Textures: %d converted, %d already as wanted, %d kept as they are (see the log).",
						path_name(self.job_target), job.seconds, job.tex_converted.load(), job.tex_unchanged.load(), job.tex_skipped.load());
				}
			}
			else if (job.kind == UPSCALE)
			{
				int made = job.tex_converted.load();
				int kept = job.tex_skipped.load();
				show_toast(string::tformat("%d %s upscaled", made, made == 1 ? "texture" : "textures"), true);
				self.set_message("Upscaled %d %s in %.1fs → %s%s", made, made == 1 ? "texture" : "textures", job.seconds, self.job_target,
					kept ? string::tformat("; %d could not be (see the log)", kept) : "");
			}
			else
			{
				show_toast(string::tformat("%d files extracted", job.done.load()), true);
				int added = job.related_added.load();
				int missing = job.related_missing.load();
				if (added || missing)
				{
					String not_found = missing
						? string::tformat("; %d not found, e.g. %s (see the log)", missing, job.missing_example)
						: "";
					self.set_message("Extracted %d files (%s) in %.1fs → %s, with %d textures and other files the models need%s",
						job.done.load(), human_size(job.bytes.load()), job.seconds, self.job_target, added, not_found);
				}
			}
		case CANCELLED:
			self.set_message("Cancelled after %d of %d files.", job.done.load(), job.total.load());
		case FAILED:
			self.set_message("%d error(s) during the operation. See the details.", job.errors.load());
			if (job.first_error)
			{
				ErrorReport r = diagnostics::describe(job.first_error, job.first_error_item, job.first_error_file, job.first_error_func, job.first_error_line);
				if (job.errors.load() > 1) r.subject = string::tformat("%s\n(+%d more errors, see the log)", r.subject, job.errors.load() - 1);
				show_error(r);
			}
		case RUNNING:
			break;
	}
	job.free();
}

// ---------------------------------------------------------------- projects

fn void Model.show_project(&self)
{
	self.show(PROJECT);
	self.dirty |= DIRTY_PROJECT | DIRTY_OPTIONS;
}

fn void Model.stage(&self, String dir)
{
	if (catch err = self.project.stage_folder(dir))
	{
		self.fail(err, dir);
		return;
	}
	self.show_project();
	self.set_message("Added %d files from %s", self.project.files.len(), dir);
}

fn void Model.load_project(&self, String p)
{
	if (catch err = self.project.load(p))
	{
		self.fail(err, p);
		return;
	}
	self.show_project();
	self.set_message("Loaded project %s", self.project.name);
}

fn void Model.save_project(&self)
{
	String target = self.project.file_path;
	if (!target.len)
	{
		String? chosen = ask_save_project(self.project.name);
		if (catch chosen) return;
		target = chosen;
		// an unnamed project takes the name of its file
		if (self.project.name == "Untitled")
		{
			String base = path_name(target);
			if (base.ends_with(".bamproj")) base = base[:^8];
			if (base.len) self.project.name = self.project.keep(base);
		}
	}
	if (catch err = self.project.save(target))
	{
		self.fail(err, target);
		return;
	}
	self.set_message("Project saved to %s", target);
	self.dirty |= DIRTY_PROJECT;
}

fn void Model.build(&self)
{
	if (self.job && self.job.is_running())
	{
		self.set_message("Wait for the current operation to finish (or cancel it).");
		return;
	}
	if (!self.project.included_count())
	{
		self.fail(formats::NOTHING_TO_BUILD, self.project.source.len ? self.project.source : "(no folder staged)");
		return;
	}
	// textures: ask how to process them first
	@pool()
	{
		int[MapKind::len] kinds;
		int count = 0;
		foreach (&f : self.project.files)
		{
			if (!f.included || !f.path.to_lower_tcopy().ends_with(".dds")) continue;
			kinds[textures::effective_tag(f.path, f.tag).kind().ordinal]++;
			count++;
		}
		if (!count)
		{
			self.start_build(false);
			return;
		}
		if (!self.tex_chosen) self.tex = textures::defaults_for(textures::game_for_target(self.project.options.target));
		DString s;
		s.tinit();
		s.appendf("%d texture(s) in this archive.  ", count);
		bool first = true;
		foreach (k : MapKind::values)
		{
			if (!kinds[k.ordinal]) continue;
			s.appendf("%s%s: %d", first ? "" : " · ", k.label(), kinds[k.ordinal]);
			first = false;
		}
		s.append("\nAlpha is read from the pixels while processing. Textures already in the right format and size are packed unchanged.");
		show_texture_dialog(&self.tex, s.str_view());
	};
}

<* Asks where to write the archive and starts the build (`process`: the textures through self.tex first). *>
fn void Model.start_build(&self, bool process)
{
	if (self.job && self.job.is_running()) return;
	Target t = self.project.options.target;
	// a set split like CAO's is named after the plugin: the dialog asks for the main archive's name
	bool split = self.project.options.split_textures && t.can_split();
	String suggested = split && t.is_ba2() ? string::tformat("%s - Main", self.project.name) : self.project.name;
	String? out = ask_save_archive(suggested, t.extension());
	if (catch out) return;
	self.project.output = self.project.keep(out);
	Job*? job = jobs::start_build(&self.project, out, process ? &self.tex : null);
	if (catch err = job)
	{
		self.fail(err, out);
		return;
	}
	self.start_job(job, out);
	self.set_message("Building %s (%s, %d files%s)…", path_name(out), t.label(), self.project.included_count(),
		process ? ", processing the textures first" : "");
}

// ---------------------------------------------------------------- formatting helpers

macro String human_size(bytes) => human_size_of((double)bytes);

fn String human_size_of(double bytes)
{
	switch
	{
		case bytes < 1024: return string::tformat("%d B", bytes);
		case bytes < 1024 * 1024: return string::tformat("%.1f KB", bytes / 1024.0);
		case bytes < 1024 * 1024 * 1024: return string::tformat("%.1f MB", bytes / (1024.0 * 1024.0));
		default: return string::tformat("%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0));
	}
}

fn String thousands(long n)
{
	String digits = string::tformat("%d", n < 0 ? -n : n);
	DString s;
	s.tinit(digits.len + 8);
	if (n < 0) s.append_char('-');
	foreach (i, c : digits)
	{
		if (i > 0 && (digits.len - i) % 3 == 0) s.append_char(',');
		s.append_char(c);
	}
	return s.str_view();
}

fn String path_name(String p)
{
	for (sz i = p.len - 1; i >= 0; i--)
	{
		if (p[i] == '/' || p[i] == '\\') return p[i + 1..];
	}
	return p;
}

<* What the details panel shows for the focused node. *>
fn String Model.details_text(&self)
{
	if (self.focus <= 0 || self.focus >= self.tree.len()) return "Nothing selected";
	Node* n = self.tree.node(self.focus);
	DString s;
	s.tinit(512);
	s.appendf("%s\n", self.tree.path_of(self.focus, tmem));
	if (n.entry < 0)
	{
		s.appendf("Folder · %s files\n", thousands(n.files));
		s.appendf("Size: %s\n", human_size(n.size));
		if (self.mode == ARCHIVE) s.appendf("Stored: %s\n", human_size(n.packed));
	}
	else if (self.mode == PROJECT)
	{
		StagedFile* f = self.project.files.get_ref(n.entry);
		s.appendf("Size: %s\n", human_size(f.size));
		s.appendf("From: %s\n", self.project.location(f, tmem));
		s.appendf("%s\n", f.included ? "Included in the build (Space to exclude)" : "Excluded from the build (Space to include)");
		if (is_texture_path(f.path))
		{
			TexTag named = textures::tag_from_name(f.path);
			if (f.tag != AUTO)
			{
				s.appendf("Texture type: %s (tagged; right-click to change)\n", f.tag.label());
			}
			else if (named != AUTO)
			{
				s.appendf("Texture type: %s (from the name; right-click to tag it otherwise)\n", named.label());
			}
			else
			{
				s.append("Texture type: the name does not say, so it is treated as Diffuse. Right-click to tag it.\n");
			}
		}
	}
	else
	{
		ExtractItem r = self.ref(n.entry);
		Entry* e = r.archive.entries.get_ref(r.index);
		if (self.open.len() > 1) s.appendf("In: %s\n", path_name(r.archive.file_path));
		s.appendf("Size: %s\n", human_size(e.size));
		if (e.compressed)
		{
			s.appendf("Stored: %s (%.0f%%)\n", human_size(e.packed_size), e.size ? 100.0 * e.packed_size / e.size : 100.0);
		}
		else
		{
			s.appendf("Stored: uncompressed\n");
		}
		DdsInfo? tex = self.texture_info(n.entry);
		if (try tex)
		{
			s.appendf("Texture: %d × %d, %s, %d mips%s\n", tex.width, tex.height, dds::format_name(tex.dxgi), tex.mips, tex.cubemap ? ", cubemap" : "");
		}
		if (r.archive.kind == BA2_DX10) s.appendf("Chunks: %d\n", e.chunk_count);
		s.appendf("Double-click to open a copy.");
	}
	return s.str_view();
}

<* DDS header of an entry: from the record (BA2 DX10) or decoded once and cached (LRU). *>
fn DdsInfo? Model.texture_info(&self, sz combined)
{
	ExtractItem r = self.ref(combined);
	Archive* a = r.archive;
	sz i = r.index;
	Entry* e = a.entries.get_ref(i);
	if (a.kind == BA2_DX10) return e.tex;
	if (!e.path.ends_with(".dds") || e.size > 64 * 1024 * 1024) return dds::NOT_A_DDS~;
	String key = string::tformat("%s|%d", a.file_path, i);
	char[]? head = self.headers.get(key);
	if (catch head)
	{
		char[] bytes = a.read(tmem, i)!;
		sz n = math::min(bytes.len, dds::DX10_HEADER);
		char[] copy = mem::new_array(char, n);
		copy[..] = bytes[:n];
		self.headers.put(key, copy, 1);
		head = copy;
	}
	return dds::parse(head);
}
