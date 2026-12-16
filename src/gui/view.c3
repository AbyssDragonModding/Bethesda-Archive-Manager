<*
 View: loads the declarative layout (resources/ui/main.xml, embedded in the
 executable), binds the named widgets, turns widget events into messages
 and renders the model back into the widgets. The repeated parts of the
 interface are XML templates too (see components.c3).
*>
module bam::gui;
import std::io, std::io::file, std::io::path, std::collections::list, std::math, std::os::env, std::thread, std::atomic;
import raven;
import bam::formats, bam::core::detection, bam::core::threading, bam::core::project, bam::core::jobs, bam::diagnostics;
import bam::upscale;

const char[] MAIN_XML = $embed("../../resources/ui/main.xml");

struct View
{
	Window window;
	Widget root;
	Custom tree;   // the file list (file_list.c3)
	Panel games;
	TextInput filter;
	ComboBox target;
	ComboBox level;
	Checkbox opt_retain;
	Checkbox opt_embed;
	Checkbox opt_align;
	Checkbox opt_split;
	Checkbox opt_auto_flags;
	Checkbox opt_processes;
	Checkbox opt_related;
	Label view_title;
	Widget title_box;
	char[256] title_buf;    // the full title; view_title shows it shortened when it doesn't fit
	sz title_len;
	float title_fitted;     // width of title_box the title was fitted to (-1: fit again)
	Label view_info;
	Label codec_label;
	TextInput project_name;
	Label project_source;
	Label project_stats;
	Label details;
	Image preview;
	Label status_game;
	Label status_selection;
	Label status_message;
	Label status_cpu;
	ProgressBar progress;
	Button btn_cancel;
	Button btn_extract_selected;
	Button btn_extract_all;
	Button btn_close;
	Button btn_build;
	Toast toast;
	Timer timer;
	Mode shown_mode;
	bool rendering;
}

Model model;
View view;

<*
 The single entry point of every change: the model is updated at once, and
 the view follows once per frame (on_frame, before Raven lays the frame out),
 so a burst of messages within one frame costs one render, not one each.
 Input stays as quick as before: what it changes is drawn in the frame that
 handles it. Code that needs the widgets up to date right after a dispatch
 (the tree rebuilt before reading it) calls view.render(&model) itself.
*>
fn void dispatch(Msg msg)
{
	if (view.rendering) return; // widgets being synced fire their own events
	ui_stats.dispatches++;
	int outer = ui_phase_enter(PHASE_DISPATCH + (int)msg.kind.ordinal);
	model.update(msg);
	ui_phase_leave(outer);
}

// ---------------------------------------------------------------- frame pacing
//
// While the user works the window (input in the last ACTIVE_SECONDS), and
// while a job runs (its progress follows the workers live), frames come as
// fast as vsync lets them: the refresh rate of the display. The rest of the
// time, what moves on its own (toasts, animations) is drawn
// at most UNATTENDED_FPS times a second. A window where nothing changes draws
// nothing either way: wait_frame sleeps until there is something to do.

const double ACTIVE_SECONDS = 0.5;
const double UNATTENDED_FPS = 30.0;
const double UNATTENDED_FRAME = 1.0 / UNATTENDED_FPS;
double frame_started = -1;     // when Raven began the current frame (raven::get_time)
double last_input = -1e9;      // when the user last moved, clicked, scrolled or typed
float last_pointer_x = -1e6;   // where the last mouse move put the pointer
float last_pointer_y = -1e6;

<* Sees every input event of the main window first; only notes the time. *>
fn CInt on_window_input(Id window, Event* event, void* user_data)
{
	EventType t = event.type;
	bool user = t == EventType.MOUSE_DOWN || t == EventType.MOUSE_UP || t == EventType.MOUSE_WHEEL
		|| t == EventType.KEY_DOWN || t == EventType.KEY_UP || t == EventType.TEXT;
	if (t == EventType.MOUSE_MOVE)
	{
		// Raven sends moves of its own when what lies under a still pointer
		// changes (a running job reshapes the status bar): only a real one counts
		user = event.x != last_pointer_x || event.y != last_pointer_y;
		last_pointer_x = event.x;
		last_pointer_y = event.y;
	}
	if (user) last_input = raven::get_time();
	return raven::FALSE;
}

fn bool user_active() => raven::get_time() - last_input < ACTIVE_SECONDS;

<* Frames at the display rate: the user is at work, or a job reports its progress. *>
fn bool full_rate() => user_active() || (model.job && model.job.is_running());

<* Once per frame, before the layout: shows what the messages of the frame changed. *>
fn void on_frame(double delta_seconds, void* user_data)
{
	frame_started = raven::get_time();
	if (ui_stats.on)
	{
		if (ui_stats.last_frame > 0) ui_stats.max_gap = math::max(ui_stats.max_gap, frame_started - ui_stats.last_frame);
		ui_stats.last_frame = frame_started;
	}
	int outer = ui_phase_enter(PHASE_FRAME);
	if (model.job) dispatch({ .kind = JOB_PROGRESS });   // live progress, and the end seen at once
	ui_phase_enter(PHASE_RENDER);
	view.render(&model);
	view.fit_title();
	ui_phase_leave(outer);
	if (ui_stats.on) ui_stats.max_render = math::max(ui_stats.max_render, raven::get_time() - frame_started);
}

// ---------------------------------------------------------------- bindings

macro find(Widget root, String $name, $Type)
{
	Widget w = root.find($name);
	if (w == raven::INVALID_ID) diagnostics::log_info("ui: missing widget " +++ $name);
	return ($Type)w;
}

fn void on_action(Id sender, ZString action, void* user_data)
{
	String a = action.str_view();
	switch (a)
	{
		case "archive.open": dispatch({ .kind = OPEN_ARCHIVE_DIALOG });
		case "archive.extract_selected": dispatch({ .kind = EXTRACT_SELECTED });
		case "archive.extract_all": dispatch({ .kind = EXTRACT_ALL });
		case "archive.close": dispatch({ .kind = CLOSE_ARCHIVES });
		case "tree.select_all": dispatch({ .kind = SELECT_ALL });
		case "tree.select_none": dispatch({ .kind = SELECT_NONE });
		case "project.new":
			dispatch({ .kind = NEW_PROJECT });
			// ready to be named: typing replaces "Untitled" (set here too: the
			// render leaves the field alone while it has the focus, as after Ctrl+N in it)
			view.rendering = true;
			view.project_name.set_text("Untitled");
			view.rendering = false;
			view.project_name.focus();
			view.project_name.select_all();
		case "project.open": dispatch({ .kind = OPEN_PROJECT });
		case "project.save": dispatch({ .kind = SAVE_PROJECT });
		case "project.add_folder": dispatch({ .kind = ADD_FOLDER });
		case "project.new_folder":
			// like a right click: beside the focused / selected item, else at the root
			show_new_folder_dialog(model.focus > 0 ? model.focus : (model.selection.len() ? model.selection[0] : 0));
		case "project.show": dispatch({ .kind = SHOW_PROJECT });
		case "project.build": dispatch({ .kind = BUILD });
		case "job.cancel": dispatch({ .kind = CANCEL_JOB });
		case "view.theme": dispatch({ .kind = TOGGLE_THEME });
		case "help.logs": dispatch({ .kind = SHOW_LOGS });
		case "game.add": dispatch({ .kind = ADD_GAME });
		case "game.detect": dispatch({ .kind = AUTO_DETECT });
		case "build.target": dispatch({ .kind = SET_TARGET, .index = view.target.get_selected() });
		case "build.level": dispatch({ .kind = SET_LEVEL, .index = view.level.get_selected() });
		case "build.retain": dispatch({ .kind = SET_RETAIN, .value = view.opt_retain.is_checked() ? 1 : 0 });
		case "build.embed": dispatch({ .kind = SET_EMBED, .value = view.opt_embed.is_checked() ? 1 : 0 });
		case "build.align": dispatch({ .kind = SET_ALIGN, .value = view.opt_align.is_checked() ? 1 : 0 });
		case "build.auto_flags": dispatch({ .kind = SET_AUTO_FLAGS, .value = view.opt_auto_flags.is_checked() ? 1 : 0 });
		case "build.split": dispatch({ .kind = SET_SPLIT, .value = view.opt_split.is_checked() ? 1 : 0 });
		case "extract.safe_mode": dispatch({ .kind = SET_PROCESSES, .value = view.opt_processes.is_checked() ? 1 : 0 });
		case "extract.related": dispatch({ .kind = SET_RELATED, .value = view.opt_related.is_checked() ? 1 : 0 });
		default:
			if (on_game_action(sender, a) || on_error_action(sender, a) || on_texture_action(sender, a) || on_rename_action(sender, a) || on_big_preview_action(sender, a)) break;
			diagnostics::log_info(string::tformat("ui: unhandled action %s", a));
	}
}

fn void on_filter_changed(Id input, ZString text, void* user_data)
{
	dispatch({ .kind = FILTER, .text = text.str_view() });
}

<* Esc in the file filter clears it (an empty one lets Esc through, to cancel a job). *>
fn CInt file_filter_event(Id widget, Event* event, void* user_data)
{
	if (event.type != EventType.KEY_DOWN || event.key != Key.ESCAPE) return raven::FALSE;
	TextInput input = (TextInput)widget;
	if (!input.get_text().str_view().len) return raven::FALSE;
	input.set_text("");
	if (model.filter.len) dispatch({ .kind = FILTER, .text = "" });  // in case set_text does not report the change
	return raven::TRUE;
}

fn void on_project_name_changed(Id input, ZString text, void* user_data)
{
	if (view.rendering) return;   // the name being shown, not typed
	dispatch({ .kind = RENAME_PROJECT, .text = text.str_view() });
}

fn void on_tick(Id timer, void* user_data)
{
	int outer = ui_phase_enter(PHASE_TICK);
	dispatch({ .kind = TICK });
	ui_phase_enter(PHASE_PREFETCH);
	prefetch_hovered();
	open_pending_game_picker();
	ui_phase_leave(outer);
}

<*
 Files from the file manager dropped on the window. Over the tree they go
 into the folder under the pointer (in a project); elsewhere an archive
 opens, a project loads, other files join the project at its root.
*>
fn CInt on_drop(Id target, DropEvent* event, void* user_data)
{
	// a drag of the tree, not files; the tree's own staged files only move within the tree
	if (event.drag_type || is_own_drop(event)) return raven::FALSE;
	if (event.phase != DropPhase.DROPPED) return raven::TRUE;  // the paths come with the drop
	if (event.path_count <= 0) return raven::FALSE;
	float x, y, w, h;
	view.tree.get_rect(&x, &y, &w, &h);
	int node = -1;
	if (event.x >= x && event.y >= y && event.x < x + w && event.y < y + h)
	{
		node = flist.node_at(event.y - y);
		node = model.mode == PROJECT ? model.tree.folder_of(node) : 0;
	}
	dispatch_drop(event, node);
	return raven::TRUE;
}

fn CInt on_close(Id window, void* user_data)
{
	if (model.job && model.job.is_running()) model.job.cancel();
	if (model.project.dirty && model.project.files.len())
	{
		MessageResult r = raven::message_box(window, "Unsaved project", "The project has unsaved changes. Save it before quitting?", MessageButtons.YES_NO_CANCEL);
		if (r == MessageResult.CANCEL) return raven::FALSE;
		if (r == MessageResult.YES) model.save_project();
	}
	return raven::TRUE;
}

fn void on_raven_error(Error code, Severity severity, ZString detail)
{
	@pool()
	{
		String text = string::tformat("raven %s: %s", raven::severity_to_string(severity), detail ? detail.str_view() : "");
		diagnostics::log_info(text);
		io::eprintn(text);
	};
}

fn void? View.build(&self)
{
	self.window = raven::window_create_from_xml((ZString)MAIN_XML.ptr, MAIN_XML.len)!;
	Widget content = self.window.get_content();
	Panel overlay = (Panel)content;  // <Overlay>: the layout, with toasts floating above it
	self.toast = find(content, "toast", Toast);
	self.root = content;

	self.games = find(content, "games", Panel);
	self.filter = find(content, "filter", TextInput);
	self.target = find(content, "target", ComboBox);
	self.level = find(content, "level", ComboBox);
	self.opt_retain = find(content, "opt_retain", Checkbox);
	self.opt_embed = find(content, "opt_embed", Checkbox);
	self.opt_align = find(content, "opt_align", Checkbox);
	self.opt_split = find(content, "opt_split", Checkbox);
	self.opt_auto_flags = find(content, "opt_auto_flags", Checkbox);
	self.opt_processes = find(content, "opt_processes", Checkbox);
	self.opt_related = find(content, "opt_related", Checkbox);
	self.view_title = find(content, "view_title", Label);
	self.view_info = find(content, "view_info", Label);
	self.title_box = find(content, "title_box", Widget);
	self.title_box.set_clipping(true);
	self.title_fitted = -1;
	self.codec_label = find(content, "codec_label", Label);
	$if !env::WIN32:
		// no drag out of the window here (Raven's Linux / macOS libraries lack it)
		find(content, "tree_hint", Label).set_text("Ctrl / Shift + click selects several · drop files here to add them · right-click for more");
	$endif
	self.project_name = find(content, "project_name", TextInput);
	self.project_source = find(content, "project_source", Label);
	self.project_stats = find(content, "project_stats", Label);
	self.details = find(content, "details", Label);
	self.preview = find(content, "preview", Image);
	self.status_game = find(content, "status_game", Label);
	self.status_selection = find(content, "status_selection", Label);
	self.status_message = find(content, "status_message", Label);
	self.status_cpu = find(content, "status_cpu", Label);
	self.progress = find(content, "progress", ProgressBar);
	self.btn_cancel = find(content, "btn_cancel", Button);
	self.btn_extract_selected = find(content, "btn_extract_selected", Button);
	self.btn_extract_all = find(content, "btn_extract_all", Button);
	self.btn_close = find(content, "btn_close", Button);
	self.btn_build = find(content, "btn_build", Button);

	foreach (t : Target::values)
	{
		@pool()
		{
			self.target.add_item(t.label().zstr_tcopy());
		};
	}
	self.tree = setup_tree(find(content, "tree_box", Widget));
	self.filter.set_changed_callback(&on_filter_changed, null);
	self.filter.set_event_callback(&file_filter_event, null);
	self.project_name.set_changed_callback(&on_project_name_changed, null);
	overlay.set_drop_callback(&on_drop, null);
	self.window.set_drop_callback(&on_drop, null);
	self.window.set_close_callback(&on_close, null);
	raven::action_set_default_handler(&on_action, null);
	self.shown_mode = EMPTY;
}

// ---------------------------------------------------------------- render

fn void View.render(&self, Model* m)
{
	int dirty = m.dirty;
	m.dirty = 0;
	if (!dirty) return;
	ui_stats.renders++;
	self.rendering = true;
	defer self.rendering = false;
	@pool()
	{
		if (dirty & DIRTY_THEME)
		{
			raven::look_set(m.dark ? Look.NATIVE_DARK : Look.NATIVE_LIGHT);
			tint_game_headers();
		}
		if (dirty & DIRTY_GAME_LIST)
		{
			rebuild_game_list(self.games, &m.games);
			tint_game_headers();
		}
		if (dirty & (DIRTY_GAMES | DIRTY_GAME_LIST)) render_game_list(m);
		if (dirty & DIRTY_TREE) render_tree(m);
		if (dirty & DIRTY_TREE || (dirty & DIRTY_PROJECT && m.mode == PROJECT)) self.render_header(m);
		if (dirty & DIRTY_SELECTION) render_tree_selection(m);
		if (dirty & DIRTY_INCLUDE) render_included(m);
		if (dirty & (DIRTY_OPTIONS | DIRTY_PROJECT)) self.render_options(m);
		if (dirty & DIRTY_DETAILS)
		{
			self.details.set_text(m.details_text().zstr_tcopy());
			render_preview(self.preview, m);
		}
		if (dirty & (DIRTY_STATUS | DIRTY_JOB)) self.render_status(m);
	};
}

fn void View.render_header(&self, Model* m)
{
	switch (m.mode)
	{
		case EMPTY:
			self.set_title("No archive open");
			self.view_info.set_text("Pick an archive on the left, open one, or drop one on the window.");
		case ARCHIVE:
			String matches = m.filtered ? string::tformat(" · %s match", thousands(m.tree.node(0).files)) : "";
			if (m.open.len() == 1)
			{
				Archive* a = m.open[0];
				self.set_title(path_name(a.file_path));
				self.view_info.set_text(string::tformat_zstr("%s · %s files · %s · %s%s",
					a.version_label(), thousands(a.len()), human_size(a.total_size), a.codec.label(), matches));
			}
			else
			{
				self.set_title(string::tformat("%d archives", m.open.len()));
				self.view_info.set_text(string::tformat_zstr("%s files · %s · %s … %s%s",
					thousands(m.item_count()), human_size(m.open_size()),
					path_name(m.open[0].file_path), path_name(m.open[^1].file_path), matches));
			}
		case PROJECT:
			self.set_title(string::tformat("Project: %s", m.project.name));
			self.view_info.set_text(string::tformat_zstr("%s files · Space leaves a file out or puts it back · %s",
				thousands(m.project.files.len()), m.project.options.target.label()));
	}
	bool archive = m.mode == ARCHIVE;
	self.btn_extract_all.set_enabled(archive);
	self.btn_extract_selected.set_enabled(archive);
	self.btn_close.set_visibility(archive ? Visibility.VISIBLE : Visibility.COLLAPSED);
}

<* The title of what is shown; fit_title puts it in view_title, shortened if need be. *>
fn void View.set_title(&self, String title)
{
	sz n = title.len < self.title_buf.len ? title.len : (sz)self.title_buf.len;
	while (n > 0 && n < title.len && (title[n] & 0xC0) == 0x80) n--;   // whole UTF-8 characters
	if ((String)self.title_buf[:self.title_len] == title[:n]) return;
	self.title_buf[:n] = title[:n];
	self.title_len = n;
	self.title_fitted = -1;
}

<*
 Shows the title in the width title_box has (the filter box and buttons
 beside it keep theirs): a name that is too long loses characters in the
 middle, "Very Long Mod Name - Tex….ba2", so its start and its extension
 stay readable; the full name is then the tooltip. Runs every frame, but
 only measures when the title or the width changed.
*>
fn void View.fit_title(&self) => @pool()
{
	float x, y, box_w, h;
	self.title_box.get_rect(&x, &y, &box_w, &h);
	if (box_w <= 0 || box_w == self.title_fitted) return;
	self.title_fitted = box_w;
	String full = (String)self.title_buf[:self.title_len];
	float close_w = 0;
	if (self.btn_close.get_visibility() == Visibility.VISIBLE) self.btn_close.get_desired_size(&close_w, &h);
	float avail = box_w - close_w - 4;   // the HBox's spacing, and a little air
	if (text_width(self.view_title, full) <= avail)
	{
		self.view_title.set_tooltip("");
		return;
	}
	// keep the extension and a few characters before it at the end
	sz tail = 0;
	sz? dot = full.rindex_of_char('.');
	if (try dot && full.len - dot <= 8) tail = full.len - dot + 3;
	if (tail >= full.len) tail = 0;
	String end = full[full.len - tail..];
	// the longest start that fits beside "…" and the end
	sz lo = 0;
	sz hi = full.len - tail;
	while (lo < hi)
	{
		sz mid = (lo + hi + 1) / 2;
		if (text_width(self.view_title, string::tformat("%s…%s", head_of(full, mid), end)) <= avail)
		{
			lo = mid;
		}
		else
		{
			hi = mid - 1;
		}
	}
	self.view_title.set_text(string::tformat_zstr("%s…%s", head_of(full, lo), end));
	self.view_title.set_tooltip(full.zstr_tcopy());
}

<* The first `n` bytes of `s`, cut back to a whole UTF-8 character. *>
fn String head_of(String s, sz n)
{
	while (n > 0 && n < s.len && (s[n] & 0xC0) == 0x80) n--;
	return s[:n];
}

<* Sets the label's text and returns the width it asks for. *>
fn float text_width(Label label, String text)
{
	label.set_text(text.zstr_tcopy());
	float w, h;
	label.get_desired_size(&w, &h);
	return w;
}

fn void View.render_options(&self, Model* m)
{
	BuildOptions* o = &m.project.options;
	self.target.set_selected((CInt)o.target.ordinal);
	sz level_index = 0;
	if (o.compress)
	{
		foreach (i, l : LEVELS) if (l == o.level) level_index = i;
		if (!level_index) level_index = 2;
	}
	self.level.set_selected((CInt)level_index);
	self.level.set_enabled(o.target.can_compress());
	self.codec_label.set_text(string::tformat_zstr("Compression: %s · archive version %d", o.target.codec_label(), o.target.version()));
	self.opt_retain.set_checked(o.retain_strings);
	self.opt_embed.set_checked(o.embed_names);
	self.opt_align.set_checked(o.align_blocks);
	self.opt_split.set_checked(o.split_textures);
	self.opt_split.set_enabled(o.target.can_split());
	self.opt_auto_flags.set_checked(o.auto_flags);
	bool tes4 = !o.target.is_ba2() && o.target != MORROWIND;
	self.opt_auto_flags.set_enabled(tes4);
	self.opt_retain.set_enabled(tes4 && !o.auto_flags);
	self.opt_embed.set_enabled(tes4 && !o.auto_flags && o.target.version() >= 104);
	self.opt_processes.set_checked(m.use_processes);
	self.opt_related.set_checked(m.extract_related);

	Project* p = &m.project;
	// not while it is being typed in: that would move the caret
	if (!self.project_name.is_focused() && self.project_name.get_text().str_view() != p.name)
	{
		self.project_name.set_text(p.name.zstr_tcopy());
	}
	self.project_source.set_text(p.source.len ? p.source.zstr_tcopy() : "No source folder: use Add Folder…");
	self.project_stats.set_text(string::tformat_zstr("%s of %s files included · %s%s",
		thousands(p.included_count()), thousands(p.files.len()), human_size(p.included_size()),
		p.dirty ? " · not saved" : ""));
	self.btn_build.set_enabled(p.included_count() > 0);
}

fn void View.render_status(&self, Model* m)
{
	String game = "No game detected";
	if (m.mode == ARCHIVE)
	{
		DetectedGame*? g = m.game_of_archive(m.open[0].file_path);
		game = "Archive opened from disk";
		if (try g) game = string::tformat("Game: %s", g.label());
	}
	else if (m.games.len())
	{
		game = m.games.len() == 1 ? string::tformat("Game: %s", m.games[0].label()) : string::tformat("%d games", m.games.len());
	}
	self.status_game.set_text(game.zstr_tcopy());
	if (m.mode == EMPTY)
	{
		self.status_selection.set_text("");
	}
	else
	{
		self.status_selection.set_text(string::tformat_zstr("%s files selected · %s", thousands(m.selected_files), human_size(m.selected_bytes)));
	}
	self.status_message.set_text(m.message.str_view().zstr_tcopy());
	ThreadPoolHandle pool = threading::pool();
	self.status_cpu.set_text(string::tformat_zstr("CPU: %.0f%%%s · %d workers", pool.cpu_usage(), pool.is_throttling() ? " (capped)" : "", pool.worker_count()));

	bool running = m.job && m.job.is_running();
	self.progress.set_visibility(running ? Visibility.VISIBLE : Visibility.COLLAPSED);
	self.btn_cancel.set_visibility(running ? Visibility.VISIBLE : Visibility.COLLAPSED);
	if (running)
	{
		self.progress.set_value(m.job.fraction());
		ui_stats.progress++;
		bool textures = m.job.kind != EXTRACT && m.job.phase.load() == (int)BuildPhase.TEXTURES;
		long done = m.job.done.load();
		long bytes = m.job.bytes.load();
		job_rate.sample(m.job, done, bytes);
		self.status_message.set_text(string::tformat_zstr("%s %s / %s files · %s · %s",
			m.job.kind == EXTRACT ? "Extracting" : m.job.kind == UPSCALE ? "Upscaling textures" : textures ? "Processing textures" : "Building",
			thousands(done), thousands(m.job.total.load()), human_size(bytes), job_rate.describe()));
	}
}

// ---------------------------------------------------------------- job speed

const double RATE_STEP = 0.25;    // seconds between speed samples
const int RATE_SAMPLES = 9;       // the speed is measured over the last 2 s
const double STALL_SECONDS = 1.5; // no file finished for this long: say why

<*
 Speed of the running job and how long it has gone without finishing a file,
 for the status bar. Fed every frame by render_status.
*>
struct JobRate
{
	Job* job;
	long last_done;
	double last_change;              // when a file last finished
	double[RATE_SAMPLES] at;
	long[RATE_SAMPLES] bytes;
	int count;
	double rate;                     // bytes a second
}

JobRate job_rate;

fn void JobRate.sample(&self, Job* job, long done, long bytes)
{
	double now = raven::get_time();
	// a new job, or a build moving from textures to packing: start over
	if (job != self.job || done < self.last_done || (self.count && bytes < self.bytes[self.count - 1]))
	{
		*self = { .job = job, .last_done = done, .last_change = now };
	}
	if (done != self.last_done)
	{
		self.last_done = done;
		self.last_change = now;
	}
	if (self.count && now - self.at[self.count - 1] < RATE_STEP) return;
	if (self.count == RATE_SAMPLES)
	{
		for (int i = 1; i < RATE_SAMPLES; i++)
		{
			self.at[i - 1] = self.at[i];
			self.bytes[i - 1] = self.bytes[i];
		}
		self.count--;
	}
	self.at[self.count] = now;
	self.bytes[self.count] = bytes;
	self.count++;
	double span = now - self.at[0];
	self.rate = span > 0 ? (double)(bytes - self.bytes[0]) / span : 0;
}

<* "410.2 MB/s", or why no file has finished for a while. *>
fn String JobRate.describe(&self)
{
	double stalled = raven::get_time() - self.last_change;
	if (stalled < STALL_SECONDS)
	{
		return self.count < 2 ? "measuring speed" : string::tformat("%s/s", human_size_of(self.rate));
	}
	if (formats::disk_writes.load() > 0)
	{
		return string::tformat("waiting for the disk to finish writing (%.0f s)", stalled);
	}
	return string::tformat("no file finished for %.0f s", stalled);
}

alias ThreadPoolHandle = TaskPool*;

// ---------------------------------------------------------------- UI rate counters

<*
 With BAM_UI_STATS set to a file path, writes once a second how many frames
 Raven drew, how many renders touched widgets, how many messages were
 dispatched and how many times the main loop woke up. Off otherwise.
*>
struct UiStats
{
	File out;
	bool on;
	double since;
	ulong first_frame;
	int dispatches;
	int renders;
	int loops;
	int active_loops;
	int progress;       // updates of the progress bar and counts
	double last_frame;  // when the previous frame began
	double max_gap;     // longest time between two frames in this second
	double max_render;  // longest render (widget updates) in this second
	long last_done;     // files the job had done at the previous line
}

UiStats ui_stats;

fn void ui_stats_open() @private
{
	@pool()
	{
		String? p = env::tget_var("BAM_UI_STATS");
		if (catch p) return;
		if (!p.len) return;
		File? f = file::open(p, "a");
		if (catch f) return;
		ui_stats.out = f;
		ui_stats.on = true;
		ui_stats.since = raven::get_time();
		ui_stats.first_frame = ui_frame_index();
		(void)watchdog.lock.init();
		watchdog.pending.init(mem);
		(void)watchdog.thread.create(&watchdog_main, null);
	};
}

fn ulong ui_frame_index() @private
{
	FrameStats fs;
	view.window.get_frame_stats(&fs);
	return fs.frame_index;
}

fn void ui_stats_tick() @private
{
	if (!ui_stats.on) return;
	ui_stats.loops++;
	if (user_active()) ui_stats.active_loops++;
	double now = raven::get_time();
	double span = now - ui_stats.since;
	if (span < 1.0) return;
	ulong frame = ui_frame_index();
	bool running = model.job && model.job.is_running();
	long done = model.job ? model.job.done.load() : 0;
	// queued for the watchdog thread: a file write could wait on a busy disk,
	// and the UI thread must never wait for one
	watchdog.lock.lock();
	defer watchdog.lock.unlock();
	watchdog.pending.appendf("t=%.1f span=%.2fs frames=%d renders=%d dispatches=%d loops=%d active=%d progress=%d maxgap=%.0fms maxrender=%.1fms files=%d job=%s\n",
		now, span, frame - ui_stats.first_frame, ui_stats.renders, ui_stats.dispatches, ui_stats.loops, ui_stats.active_loops, ui_stats.progress,
		ui_stats.max_gap * 1000, ui_stats.max_render * 1000, done - ui_stats.last_done, running ? "running" : "-");
	ui_stats.last_done = done;
	ui_stats.max_gap = 0;
	ui_stats.max_render = 0;
	ui_stats.since = now;
	ui_stats.first_frame = frame;
	ui_stats.renders = 0;
	ui_stats.dispatches = 0;
	ui_stats.loops = 0;
	ui_stats.active_loops = 0;
	ui_stats.progress = 0;
}

// Watchdog (BAM_UI_STATS only): the UI thread notes which step it is in;
// another thread writes it down when the UI thread stays in one step for
// more than WATCHDOG_SECONDS, which tells where a frozen window waits.

const int PHASE_LOOP = 1;
const int PHASE_PACING = 2;
const int PHASE_WAIT_FRAME = 3;   // inside raven::wait_frame, outside our callbacks
const int PHASE_FRAME = 4;
const int PHASE_RENDER = 5;
const int PHASE_TICK = 6;
const int PHASE_PREFETCH = 7;
const int PHASE_DISPATCH = 100;   // + the MsgKind of the message
const double WATCHDOG_SECONDS = 1.0;

struct Watchdog
{
	Thread thread;
	Mutex lock;            // guards `pending`
	DString pending;       // lines of the UI thread, written to the file by this thread
	Atomic{int} phase;
	Atomic{long} since_us; // when the phase began, raven::get_time in µs
	Atomic{bool} stop;
}

Watchdog watchdog;

<* Notes the step the UI thread enters; returns the one it leaves, for ui_phase_leave. *>
fn int ui_phase_enter(int phase)
{
	if (!ui_stats.on) return 0;
	int old = watchdog.phase.load();
	watchdog.phase.store(phase);
	watchdog.since_us.store((long)(raven::get_time() * 1e6));
	return old;
}

fn void ui_phase_leave(int outer) => (void)ui_phase_enter(outer);

fn String phase_name(int phase)
{
	switch (phase)
	{
		case PHASE_LOOP: return "main loop";
		case PHASE_PACING: return "frame pacing sleep";
		case PHASE_WAIT_FRAME: return "raven::wait_frame (Raven itself)";
		case PHASE_FRAME: return "on_frame";
		case PHASE_RENDER: return "View.render";
		case PHASE_TICK: return "on_tick";
		case PHASE_PREFETCH: return "prefetch_hovered";
		default:
			if (phase >= PHASE_DISPATCH) return string::tformat("Model.update(%s)", MsgKind::values[phase - PHASE_DISPATCH]);
			return "?";
	}
}

fn int watchdog_main(void* arg)
{
	@pool_init(mem, 64 * 1024)   // a new thread: its temp allocator is not made for it
	{
		watchdog_loop();
	};
	return 0;
}

fn void watchdog_loop()
{
	int reported_phase = -1;
	long reported_since = -1;
	while (!watchdog.stop.load())
	{
		(void)thread::sleep_ms(100);
		watchdog_write_pending();
		int phase = watchdog.phase.load();
		long since = watchdog.since_us.load();
		double stuck = raven::get_time() - (double)since / 1e6;
		if (stuck < WATCHDOG_SECONDS) continue;
		if (phase == reported_phase && since == reported_since) continue;   // once per stall
		reported_phase = phase;
		reported_since = since;
		@pool()
		{
			(void)io::fprintfn(&ui_stats.out, "WATCHDOG t=%.1f UI thread stuck for %.1fs in: %s",
				raven::get_time(), stuck, phase_name(phase));
			(void)ui_stats.out.flush();
		};
	}
	watchdog_write_pending();
}

<* Watchdog thread: writes the lines the UI thread queued (the only writer of the file). *>
fn void watchdog_write_pending()
{
	@pool()
	{
		watchdog.lock.lock();
		String lines = watchdog.pending.tcopy_str();
		watchdog.pending.clear();
		watchdog.lock.unlock();
		if (!lines.len) return;
		(void)ui_stats.out.write(lines);
		(void)ui_stats.out.flush();
	};
}

fn void ui_stats_close() @private
{
	if (!ui_stats.on) return;
	watchdog.stop.store(true);
	(void)watchdog.thread.join();   // it writes what is left before it ends
	watchdog.pending.free();
	(void)ui_stats.out.close();
	ui_stats.on = false;
}

// ---------------------------------------------------------------- run

fn int run(String[] args)
{
	if (catch err = raven::init(Backend.DEFAULT))
	{
		io::eprintfn("Could not start the graphics backend: %s", err);
		return 1;
	}
	defer raven::shutdown();
	defer prefetch_stop();  // before the shutdown: the prefetch thread posts to the UI
	raven::error_set_callback(&on_raven_error);

	model.init(args.len > 0 ? args[0] : "");
	// what the GPU can do, found in the background for the texture dialog's AI row
	upscale::check_async();
	// files handed to Explorer by earlier drags (it has copied them by now)
	@pool()
	{
		String old_drags = formats::path_join(tmem, temp_dir(), "bam_drag");
		Path? dir = path::tnew(old_drags);
		if (try dir && file::is_dir(old_drags)) (void)path::rmtree(dir);
	};
	raven::look_set(model.dark ? Look.NATIVE_DARK : Look.NATIVE_LIGHT);
	if (catch err = view.build())
	{
		io::eprintfn("Could not build the window: %s", err);
		return 1;
	}
	if (catch err = build_game_list(view.games, &model.games)) diagnostics::log_error(err, "game list template");
	view.timer = raven::timer_create(0.25, true, &on_tick, null);
	view.render(&model);

	String? crash = diagnostics::take_previous_crash(mem);
	if (try crash)
	{
		model.set_message("The previous session crashed. Report: %s", crash);
		show_toast("Recovered from a crash — the report is in the log folder", false);
		view.render(&model);
	}
	if (args.len >= 2) dispatch({ .kind = DROP_FILES, .index = -1, .paths = args[1..] });

	raven::set_frame_callback(&on_frame, null);
	ui_stats_open();
	view.window.set_event_hook(&on_window_input, null);
	// Unattended, the frames keep to a grid of 1 / UNATTENDED_FPS from when they
	// start (on_frame), so the vsync wait inside a frame does not stretch it.
	// The wait between them ends at once on input: the user never waits for it.
	double next_due = 0;
	while (true)
	{
		double now = raven::get_time();
		ui_phase_enter(PHASE_PACING);
		// never more than one interval: the schedule cannot hold the window back further
		if (now < next_due && !full_rate()) threading::sleep_precise(math::min(next_due - now, UNATTENDED_FRAME), true);
		ui_phase_enter(PHASE_WAIT_FRAME);
		frame_started = -1;
		if (!raven::wait_frame(-1.0)) break;
		ui_phase_enter(PHASE_LOOP);
		double started = frame_started >= 0 ? frame_started : raven::get_time();
		// The next frame is due one interval after the last one on the grid, but
		// never further than one interval after this frame: at full rate frames
		// come faster than the grid, and moving it on by an interval each time
		// put it seconds ahead (after a 100 s job, the window then slept for
		// minutes until some input). A frame later than the grid starts a new one.
		next_due = math::min(next_due + UNATTENDED_FRAME, started + UNATTENDED_FRAME);
		if (next_due <= started) next_due = started + UNATTENDED_FRAME;
		view.render(&model);   // anything the frame callback did not see (cheap when clean)
		// a running job asks for the next frame itself: its counters move
		// without any event, and the frame is where they are read
		if (model.job && model.job.is_running()) view.progress.invalidate();
		ui_stats_tick();
	}
	ui_stats_close();
	if (model.job)
	{
		model.job.cancel();
		model.job.free();
	}
	return raven::get_exit_code();
}

<* Headless check of the layout: every named widget must exist. *>
fn int check_ui()
{
	if (catch err = raven::init(Backend.NULL))
	{
		io::eprintfn("raven init failed: %s", err);
		return 1;
	}
	defer raven::shutdown();
	raven::error_set_callback(&on_raven_error);
	if (catch err = view.build())
	{
		io::eprintfn("layout failed: %s", err);
		return 1;
	}
	String[*] names = { "tree", "tree_box", "games", "filter", "target", "level", "opt_retain", "opt_embed", "opt_align", "opt_split", "opt_auto_flags", "opt_processes", "opt_related",
		"view_title", "title_box", "view_info", "codec_label", "project_name", "project_source", "project_stats", "details", "preview",
		"status_game", "status_selection", "status_message", "status_cpu", "progress", "btn_cancel",
		"btn_extract_selected", "btn_extract_all", "btn_close", "btn_build" };
	int missing = 0;
	foreach (n : names)
	{
		@pool()
		{
			if (view.root.find(n.zstr_tcopy()) == raven::INVALID_ID)
			{
				io::eprintfn("missing widget: %s", n);
				missing++;
			}
		};
	}
	// every template must parse and hold the widgets the code fills
	char[][*] templates = { GAME_ENTRY_XML, ARCHIVE_ITEM_XML, NO_GAMES_XML, ERROR_DIALOG_XML, TEXTURE_DIALOG_XML, RENAME_DIALOG_XML, PREVIEW_DIALOG_XML };
	foreach (i, t : templates)
	{
		if (catch load_template(t))
		{
			io::eprintfn("template %d does not load", i);
			missing++;
		}
	}
	Widget entry = load_template(GAME_ENTRY_XML) ?? (Widget)raven::INVALID_ID;
	Widget dialog = load_template(ERROR_DIALOG_XML) ?? (Widget)raven::INVALID_ID;
	String[*] entry_names = { "icon", "badge", "initials", "title", "count", "archives", "archive_filter", "no_match", "head" };
	String[*] dialog_names = { "title", "summary", "subject", "remediation", "debug" };
	foreach (n : entry_names)
	{
		if (entry == raven::INVALID_ID || entry.find(n.zstr_tcopy()) == raven::INVALID_ID)
		{
			io::eprintfn("game_entry.xml: missing %s", n);
			missing++;
		}
	}
	foreach (n : dialog_names)
	{
		if (dialog == raven::INVALID_ID || dialog.find(n.zstr_tcopy()) == raven::INVALID_ID)
		{
			io::eprintfn("error_dialog.xml: missing %s", n);
			missing++;
		}
	}
	Widget tex = load_template(TEXTURE_DIALOG_XML) ?? (Widget)raven::INVALID_ID;
	foreach (n : TEXTURE_DIALOG_NAMES)
	{
		if (tex == raven::INVALID_ID || tex.find(n.zstr_tcopy()) == raven::INVALID_ID)
		{
			io::eprintfn("texture_dialog.xml: missing %s", n);
			missing++;
		}
	}
	Widget ren = load_template(RENAME_DIALOG_XML) ?? (Widget)raven::INVALID_ID;
	String[*] rename_names = { "title", "where", "name", "note", "ok" };
	foreach (n : rename_names)
	{
		if (ren == raven::INVALID_ID || ren.find(n.zstr_tcopy()) == raven::INVALID_ID)
		{
			io::eprintfn("rename_dialog.xml: missing %s", n);
			missing++;
		}
	}
	Widget big_card = load_template(PREVIEW_DIALOG_XML) ?? (Widget)raven::INVALID_ID;
	foreach (n : PREVIEW_DIALOG_NAMES)
	{
		if (big_card == raven::INVALID_ID || big_card.find(n.zstr_tcopy()) == raven::INVALID_ID)
		{
			io::eprintfn("preview_dialog.xml: missing %s", n);
			missing++;
		}
	}
	io::printfn("UI check: %d named widgets, %d templates, %d problems", names.len, templates.len, missing);
	return missing ? 1 : 0;
}
