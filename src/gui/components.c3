<*
 The pieces of the interface built from XML templates (resources/ui/*.xml,
 embedded in the executable) and the behaviour behind them:
   - game entries of the explorer (game_entry.xml, archive_item.xml)
   - the folder / file tree, its icons (resources/icons/*.svg) and its
     drag and drop with the file manager
   - file dialogs, the error dialog (error_dialog.xml), toasts
 Layout and look live in the XML; this file fills in the data and wires
 the events.
*>
module bam::gui;
import std::io, std::collections::list, std::math, std::time::clock, std::os::env;
import raven;
import bam::formats, bam::core::detection, bam::core::filetree, bam::core::pattern, bam::diagnostics, bam::platform, bam::textures, bam::meshes;

const char[] GAME_ENTRY_XML = $embed("../../resources/ui/game_entry.xml");
const char[] ARCHIVE_ITEM_XML = $embed("../../resources/ui/archive_item.xml");
const char[] NO_GAMES_XML = $embed("../../resources/ui/no_games.xml");
const char[] ERROR_DIALOG_XML = $embed("../../resources/ui/error_dialog.xml");
// the store a game was found in, beside its title (drawn in the text colour: they follow the theme)
const char[] ICON_STEAM = $embed("../../resources/icons/store-steam.svg");
const char[] ICON_GOG = $embed("../../resources/icons/store-gog.svg");
const char[] ICON_STORE_FOLDER = $embed("../../resources/icons/store-folder.svg");

<* Instantiates an XML template. *>
fn Widget? load_template(char[] xml)
{
	return raven::widget_create_from_xml((ZString)xml.ptr, xml.len);
}

macro child(Widget root, String $name, $Type)
{
	Widget w = root.find($name);
	if (w == raven::INVALID_ID) diagnostics::log_info("ui: template without " +++ $name);
	return ($Type)w;
}

// ---------------------------------------------------------------- game explorer

struct GameEntry
{
	Widget root;
	Border head;          // the header and the filter box, tinted as one
	Button title;
	Label count;
	Panel archives;
	TextInput filter;
	Label no_match;
	List{Button} archive_buttons;
	String filter_text;   // heap, "" none
}

List{GameEntry} game_entries;
Texture[Store::len] store_icons;
bool store_icons_ready;

<* The logo of the store a game was found in (OTHER and MANUAL: a folder). *>
fn Texture store_icon(Store store) @private
{
	if (!store_icons_ready)
	{
		store_icons_ready = true;
		char[][Store::len] svgs = { ICON_STEAM, ICON_GOG, ICON_STORE_FOLDER, ICON_STORE_FOLDER };
		foreach (i, svg : svgs) store_icons[i] = raven::texture_create_from_svg((ZString)svg.ptr, svg.len, 0) ?? (Texture)raven::INVALID_ID;
	}
	return store_icons[store.ordinal];
}

fn String store_tooltip(DetectedGame* g) @private
{
	switch (g.store)
	{
		case STEAM: return "Found in your Steam library";
		case GOG: return "Installed from GOG";
		case OTHER: return "Found in a games folder";
		case MANUAL: return "Added by you. Right-click the title to remove it.";
	}
}

<* Builds the explorer again after games were added or removed. *>
fn void rebuild_game_list(Panel parent, List{DetectedGame}* games)
{
	foreach (&e : game_entries)
	{
		if (e.filter_text.len) free(e.filter_text.ptr);
		e.archive_buttons.free();
	}
	game_entries.clear();
	anchor_game = -1;
	anchor_archive = -1;
	hover_button = raven::INVALID_ID;
	parent.clear_children();
	if (catch err = build_game_list(parent, games)) diagnostics::log_error(err, "game list template");
}

<* Builds one entry per detected game (game_entry.xml) into `parent`. *>
fn void? build_game_list(Panel parent, List{DetectedGame}* games)
{
	if (!game_entries.allocator) game_entries.init(mem);
	if (!games.len())
	{
		parent.add_child(load_template(NO_GAMES_XML)!);
		return;
	}
	foreach (&g : *games)
	{
		GameEntry e;
		e.archive_buttons.init(mem);
		e.root = load_template(GAME_ENTRY_XML)!;
		e.title = child(e.root, "title", Button);
		e.archives = child(e.root, "archives", Panel);
		e.head = child(e.root, "head", Border);
		e.count = child(e.root, "count", Label);
		e.filter = child(e.root, "archive_filter", TextInput);
		e.no_match = child(e.root, "no_match", Label);
		e.filter.set_changed_callback(&on_archive_filter, null);
		e.filter.set_event_callback(&archive_filter_event, null);
		e.title.set_event_callback(&game_title_event, null);
		raven::Image logo = child(e.root, "store", raven::Image);
		logo.set_texture(store_icon(g.store));
		Border badge = child(e.root, "badge", Border);
		badge.set_background(g.def.color[0], g.def.color[1], g.def.color[2], 1.0f);
		Texture? icon = game_icon(g);
		if (try icon)
		{
			raven::Image image = child(e.root, "icon", raven::Image);
			image.set_texture(icon);
			image.set_visibility(Visibility.VISIBLE);
			badge.set_visibility(Visibility.COLLAPSED);
		}
		@pool()
		{
			child(e.root, "initials", Label).set_text(g.def.badge.zstr_tcopy());
			e.count.set_text(string::tformat_zstr("%d", g.archives.len()));
			logo.set_tooltip(store_tooltip(g).zstr_tcopy());
			e.title.set_tooltip(string::tformat_zstr("%s\n%s\nInstalled in %s\nClick to show or hide its archives. Right-click for more.",
				g.def.title, store_tooltip(g), g.data_dir));
			foreach (&a : g.archives)
			{
				Button b = (Button)load_template(ARCHIVE_ITEM_XML)!;
				b.set_text(archive_label(a.name, false).zstr_tcopy());
				b.set_tooltip(string::tformat_zstr("%s · %s\nDouble-click to open. Ctrl+click or Shift+click to pick several and see them together. Right-click for more.", a.name, human_size(a.size)));
				b.set_event_callback(&archive_event, null);
				e.archives.add_child(b);
				e.archive_buttons.push(b);
			}
		};
		parent.add_child(e.root);
		game_entries.push(e);
	}
	tint_game_headers();
}

<*
 The game headers' panel: a faint wash of the theme's text colour (lighter
 in the dark theme, darker in the light one). The filter box on it has no
 background of its own, so header and filter read as one element. Called
 again when the theme changes.
*>
fn void tint_game_headers()
{
	float r, g, b, a;
	raven::theme_get_color(ColorRole.TEXT, &r, &g, &b, &a);
	foreach (&e : game_entries)
	{
		e.head.set_background(r, g, b, 0.06f);
		e.filter.set_color(ColorRole.INPUT, 0, 0, 0, 0);
	}
}

const int GAME_ICON_SIZE = 64;  // pixels read from the executable (shown at 30 units, sharp on high-DPI screens)

<* The icon of the game's executable, as Explorer shows it. *>
fn Texture? game_icon(DetectedGame* g)
{
	if (!g.exe_path.len) return platform::NO_ICON~;
	// kept: the explorer is built again when games are added or removed
	foreach (&c : game_icon_cache)
	{
		if (c.exe == g.exe_path) return c.texture;
	}
	@pool()
	{
		char[] rgba = platform::exe_icon(g.exe_path, GAME_ICON_SIZE, tmem, &decode_icon_png)!;
		Texture t = raven::texture_create_from_pixels(rgba.ptr, GAME_ICON_SIZE, GAME_ICON_SIZE)!;
		if (!game_icon_cache.allocator) game_icon_cache.init(mem);
		game_icon_cache.push({ g.exe_path.copy(mem), t });
		return t;
	};
}

<* A PNG image of an exe's icon (Linux, macOS: platform::pe_icon), decoded by Raven. *>
fn char[]? decode_icon_png(char[] png, int* width, int* height, alloc::Allocator allocator)  // not raven::Allocator
{
	CInt w;
	CInt h;
	char* pixels = raven::image_decode(png.ptr, png.len, &w, &h);
	if (!pixels) return platform::NO_ICON~;
	defer raven::pixels_free(pixels);
	if (w <= 0 || h <= 0 || w > 4096 || h > 4096) return platform::NO_ICON~;
	*width = w;
	*height = h;
	usz n = (usz)w * (usz)h * 4;
	char[] out = alloc::alloc_array(allocator, char, (sz)n);
	out[..] = pixels[:n];
	return out;
}

struct GameIcon @private
{
	String exe;
	Texture texture;
}

List{GameIcon} game_icon_cache @private;

<* Right-click on a game's title: its menu. *>
fn CInt game_title_event(Id widget, Event* event, void* user_data)
{
	if (event.type != EventType.MOUSE_DOWN || event.button != MouseButton.RIGHT) return raven::FALSE;
	foreach (gi, &e : game_entries)
	{
		if (e.title != widget) continue;
		show_game_menu(gi);
		return raven::TRUE;
	}
	return raven::FALSE;
}

// ---------------------------------------------------------------- game menu, and the game picker of Add Game

struct GameMenu @private
{
	Menu menu;
	MenuItem folder;
	MenuItem copy;
	MenuItem remove;
	sz game;
}

GameMenu game_menu @private;

fn void show_game_menu(sz gi) @private
{
	GameMenu* m = &game_menu;
	if (!m.menu)
	{
		m.menu = raven::menu_create();
		m.folder = m.menu.add_item("Open Data Folder");
		m.copy = m.menu.add_item("Copy Path");
		m.menu.add_separator();
		m.remove = m.menu.add_item("Remove from the List");
		m.folder.set_clicked_callback(&game_menu_clicked, null);
		m.copy.set_clicked_callback(&game_menu_clicked, null);
		m.remove.set_clicked_callback(&game_menu_clicked, null);
	}
	m.game = gi;
	m.remove.set_enabled(true);
	m.remove.set_tooltip("Takes the game out of this list. Its files are not touched. + Add Game or Auto Detect brings it back.");
	float x, y;
	view.window.get_mouse_position(&x, &y);
	m.menu.open(view.window, x, y);
}

fn void game_menu_clicked(Id item, void* user_data) @private
{
	GameMenu* m = &game_menu;
	if (m.game >= model.games.len()) return;
	String dir = model.games[m.game].data_dir;
	switch (item)
	{
		case m.folder:
			@pool()
			{
				raven::action_fire(string::tformat_zstr("open:%s", dir), raven::INVALID_ID);
			};
		case m.copy:
			@pool()
			{
				raven::clipboard_set_text(dir.zstr_tcopy());
			};
			show_toast("Path copied", true);
		case m.remove:
			dispatch({ .kind = REMOVE_GAME, .index = m.game });
	}
}

struct GamePicker @private
{
	Menu menu;
	MenuItem[GameId::len] items;
	String folder;   // heap
	bool pending;    // opens at the next tick
}

GamePicker game_picker @private;

<*
 Add Game, when the folder doesn't tell which game it holds: a menu of the
 games, at the pointer. It opens at the next tick of the UI timer: opened
 while the folder dialog is closing, the menu closes again at once.
*>
fn void show_game_picker(String folder)
{
	GamePicker* p = &game_picker;
	if (p.folder.len) free(p.folder.ptr);
	p.folder = folder.copy(mem);
	p.pending = true;
}

fn void open_pending_game_picker()
{
	GamePicker* p = &game_picker;
	if (!p.pending) return;
	p.pending = false;
	if (!p.menu)
	{
		p.menu = raven::menu_create();
		p.menu.add_header("Which game is in this folder?");
		foreach (i, def : detection::GAMES)
		{
			@pool()
			{
				p.items[i] = p.menu.add_item(def.title.zstr_tcopy());
			};
			p.items[i].set_clicked_callback(&game_picker_clicked, null);
		}
	}
	float x, y;
	view.window.get_mouse_position(&x, &y);
	p.menu.open(view.window, x, y);
}

fn void game_picker_clicked(Id item, void* user_data) @private
{
	GamePicker* p = &game_picker;
	foreach (i, it : p.items)
	{
		if (it != item) continue;
		dispatch({ .kind = ADD_GAME_AS, .text = p.folder, .value = i });
		return;
	}
}

// the archive clicked last (Shift+click selects from it)
int anchor_game = -1;
int anchor_archive = -1;

<* The game and index of an archive button. *>
fn bool find_archive_button(Id sender, sz* game, sz* archive) @private
{
	foreach (gi, &e : game_entries)
	{
		foreach (ai, b : e.archive_buttons)
		{
			if (b != sender) continue;
			*game = gi;
			*archive = ai;
			return true;
		}
	}
	return false;
}

fn String archive_path(sz game, sz archive) @private => model.games[game].archives[archive].path;

<* Is the archive listed under its game's filter? *>
fn bool archive_shown(sz game, sz archive) @private
{
	return pattern::matches_any(game_entries[game].filter_text, model.games[game].archives[archive].name);
}

<* Typing in a game's filter box: the list follows, and archives it hides leave the selection. *>
fn void on_archive_filter(Id input, ZString text, void* user_data)
{
	foreach (gi, &e : game_entries)
	{
		if (e.filter != input) continue;
		if (e.filter_text.len) free(e.filter_text.ptr);
		e.filter_text = text.str_view().copy(mem);
		@pool()
		{
			List{String} kept;
			kept.init(tmem);
			foreach (p : model.picked)
			{
				bool hidden = false;
				foreach (ai, &a : model.games[gi].archives) if (a.path == p && !archive_shown(gi, ai)) hidden = true;
				if (!hidden) kept.push(p);
			}
			if (kept.len() != model.picked.len()) dispatch({ .kind = PICK_ARCHIVES, .paths = kept.array_view() });
		};
		model.dirty |= DIRTY_GAMES;
		view.render(&model);
		return;
	}
}

<* Esc in a filter box clears it (an empty one lets Esc through). *>
fn CInt archive_filter_event(Id widget, Event* event, void* user_data)
{
	if (event.type != EventType.KEY_DOWN || event.key != Key.ESCAPE) return raven::FALSE;
	TextInput input = (TextInput)widget;
	if (!input.get_text().str_view().len) return raven::FALSE;
	input.set_text("");
	on_archive_filter(widget, "", null);  // in case set_text does not report the change
	return raven::TRUE;
}

fn bool is_picked(String path) @private
{
	foreach (p : model.picked) if (p == path) return true;
	return false;
}

<*
 Actions of the explorer. A click selects an archive (Ctrl+click adds or
 removes one, Shift+click selects the range from the one clicked before:
 Textures0 … Textures9); a double click, Enter or the context menu opens
 the selection. Selecting starts opening in the background (prefetch.c3).
*>
fn bool on_game_action(Id sender, String action)
{
	if (action == "game.toggle")
	{
		foreach (gi, &e : game_entries)
		{
			if (e.title != sender) continue;
			dispatch({ .kind = TOGGLE_GAME, .index = gi });
			return true;
		}
		return false;
	}
	if (action != "game.open_archive") return false;
	sz gi, ai;
	if (!find_archive_button(sender, &gi, &ai)) return false;
	pick_archive(gi, ai, view.window.get_modifiers());
	return true;
}

<* Selects an archive of the explorer as a click with `mods` does. *>
fn void pick_archive(sz gi, sz ai, Modifier mods) @private
{
	DetectedGame* g = model.games.get_ref(gi);
	@pool()
	{
		List{String} paths;
		paths.init(tmem);
		if (mods.has(Modifier.SHIFT) && anchor_game == (int)gi && anchor_archive >= 0)
		{
			sz from = math::min((sz)anchor_archive, ai);
			sz to = math::max((sz)anchor_archive, ai);
			for (sz k = from; k <= to; k++)
			{
				if (archive_shown(gi, k)) paths.push(g.archives[k].path);   // not those the filter hides
			}
		}
		else
		{
			String path = g.archives[ai].path;
			if (mods.has(Modifier.CTRL))
			{
				bool removed = false;
				foreach (p : model.picked)
				{
					if (p == path)
					{
						removed = true;
						continue;
					}
					paths.push(p);
				}
				if (!removed) paths.push(path);
			}
			else
			{
				paths.push(path);
			}
			anchor_game = (int)gi;
			anchor_archive = (int)ai;
		}
		dispatch({ .kind = PICK_ARCHIVES, .paths = paths.array_view() });
	};
}

<* Opens the selected archives together (the one of `gi`, `ai` alone when it is not selected). *>
fn void open_picked(sz gi, sz ai) @private
{
	String path = archive_path(gi, ai);
	if (model.picked.len() > 1 && is_picked(path))
	{
		@pool()
		{
			String[] paths = mem::talloc_array(String, model.picked.len());
			foreach (i, p : model.picked) paths[i] = p;
			dispatch({ .kind = OPEN_ARCHIVES, .paths = paths });
		};
		return;
	}
	dispatch({ .kind = OPEN_ARCHIVE, .text = path, .value = OpenMode.REPLACE.ordinal });
}

// the archive under the pointer, prefetched once it stays there a moment
Id hover_button = raven::INVALID_ID;
int hover_tick;

<* Called by the UI timer: an archive hovered since the previous tick starts opening in the background. *>
fn void prefetch_hovered()
{
	if (hover_button == raven::INVALID_ID || model.tick - hover_tick < 2) return;
	sz gi, ai;
	if (find_archive_button(hover_button, &gi, &ai)) prefetch(archive_path(gi, ai));
	hover_button = raven::INVALID_ID;
}

<* Mouse and keys on an archive of the explorer: double click and Enter open, right click shows the menu. *>
fn CInt archive_event(Id widget, Event* event, void* user_data)
{
	sz gi, ai;
	switch (event.type)
	{
		case EventType.MOUSE_ENTER:
			hover_button = widget;
			hover_tick = model.tick;
		case EventType.MOUSE_LEAVE:
			if (hover_button == widget) hover_button = raven::INVALID_ID;
		case EventType.MOUSE_DOWN:
			if (!find_archive_button(widget, &gi, &ai)) break;
			if (event.button == MouseButton.LEFT && event.clicks == 2)
			{
				open_picked(gi, ai);
				return raven::TRUE;
			}
			if (event.button == MouseButton.RIGHT)
			{
				// like Explorer: a right click outside the selection selects that one
				if (!is_picked(archive_path(gi, ai))) pick_archive(gi, ai, (Modifier)0);
				show_archive_menu(gi, ai, event.x, event.y);
				return raven::TRUE;
			}
		case EventType.KEY_DOWN:
			if (event.key != Key.ENTER || !find_archive_button(widget, &gi, &ai)) break;
			if (!is_picked(archive_path(gi, ai))) pick_archive(gi, ai, (Modifier)0);
			open_picked(gi, ai);
			return raven::TRUE;
		default:
			break;
	}
	return raven::FALSE;
}

// ---------------------------------------------------------------- archive context menu

struct ArchiveMenu @private
{
	Menu menu;
	MenuItem open;
	MenuItem toggle;
	MenuItem folder;
	MenuItem copy;
	sz game;
	sz archive;
}

ArchiveMenu archive_menu @private;

fn void show_archive_menu(sz gi, sz ai, float x, float y) @private
{
	ArchiveMenu* m = &archive_menu;
	if (!m.menu)
	{
		m.menu = raven::menu_create();
		m.open = m.menu.add_item("Open");
		m.toggle = m.menu.add_item("Add to the Open Archives");
		m.menu.add_separator();
		m.folder = m.menu.add_item("Open Containing Folder");
		m.copy = m.menu.add_item("Copy Path");
		m.open.set_clicked_callback(&archive_menu_clicked, null);
		m.toggle.set_clicked_callback(&archive_menu_clicked, null);
		m.folder.set_clicked_callback(&archive_menu_clicked, null);
		m.copy.set_clicked_callback(&archive_menu_clicked, null);
	}
	m.game = gi;
	m.archive = ai;
	String path = archive_path(gi, ai);
	bool many = model.picked.len() > 1 && is_picked(path);
	bool shown = model.mode == ARCHIVE && model.is_open(path);
	@pool()
	{
		m.open.set_text(many ? string::tformat_zstr("Open %d Archives Together", model.picked.len()) : "Open");
	};
	m.toggle.set_text(shown ? "Remove from the Open Archives" : "Add to the Open Archives");
	// adding needs archives on show; removing the last one empties the view, which is fine
	m.toggle.set_enabled(model.mode == ARCHIVE);
	m.menu.open(view.window, x, y);
}

fn void archive_menu_clicked(Id item, void* user_data) @private
{
	ArchiveMenu* m = &archive_menu;
	String path = archive_path(m.game, m.archive);
	switch (item)
	{
		case m.open:
			open_picked(m.game, m.archive);
		case m.toggle:
			dispatch({ .kind = OPEN_ARCHIVE, .text = path, .value = OpenMode.TOGGLE.ordinal });
		case m.folder:
			@pool()
			{
				raven::action_fire(string::tformat_zstr("open:%s", model.games[m.game].data_dir), raven::INVALID_ID);
			};
		case m.copy:
			@pool()
			{
				raven::clipboard_set_text(path.zstr_tcopy());
			};
			show_toast("Path copied", true);
	}
}

<* The text of an archive in the explorer: "Skyrim - Textures0", with a dot when it is on show. *>
fn String archive_label(String name, bool open) @private
{
	String label = name;
	if (label.len > 4) label = label[:label.len - 4];
	return open ? string::tformat("●  %s", label) : string::tformat("    %s", label);
}

fn void render_game_list(Model* m)
{
	foreach (gi, &e : game_entries)
	{
		bool open = gi < m.expanded.len && m.expanded[gi];
		e.archives.set_visibility(open ? Visibility.VISIBLE : Visibility.COLLAPSED);
		e.filter.set_visibility(open ? Visibility.VISIBLE : Visibility.COLLAPSED);
		DetectedGame* g = m.games.get_ref(gi);
		@pool()
		{
			e.title.set_text(string::tformat_zstr("%s  %s", open ? "▾" : "▸", g.label()));
		};
		sz shown = 0;
		foreach (ai, b : e.archive_buttons)
		{
			bool visible = archive_shown(gi, ai);
			b.set_visibility(visible ? Visibility.VISIBLE : Visibility.COLLAPSED);
			if (visible) shown++;
			// open: accent; selected (not open yet): filled; others: flat
			String path = g.archives[ai].path;
			bool current = m.mode == ARCHIVE && m.is_open(path);
			b.set_style(current ? ButtonStyle.PRIMARY : is_picked(path) ? ButtonStyle.DEFAULT : ButtonStyle.FLAT);
			// the accent can be as grey as a selection (dark theme): the dot tells them apart
			@pool()
			{
				b.set_text(archive_label(g.archives[ai].name, current).zstr_tcopy());
			};
		}
		e.no_match.set_visibility(shown == 0 && e.archive_buttons.len() ? Visibility.VISIBLE : Visibility.COLLAPSED);
		@pool()
		{
			sz total = e.archive_buttons.len();
			e.count.set_text(shown == total ? string::tformat_zstr("%d", total) : string::tformat_zstr("%d / %d", shown, total));
		};
	}
}

// ---------------------------------------------------------------- icons

enum IconKind : char
{
	FOLDER,
	FILE,
	TEXTURE,
	MESH,
	AUDIO,
	SCRIPT,
	TEXT,
	ANIMATION,
	ARCHIVE,
}

const char[] ICON_FOLDER = $embed("../../resources/icons/folder.svg");
const char[] ICON_FILE = $embed("../../resources/icons/file.svg");
const char[] ICON_TEXTURE = $embed("../../resources/icons/texture.svg");
const char[] ICON_MESH = $embed("../../resources/icons/mesh.svg");
const char[] ICON_AUDIO = $embed("../../resources/icons/audio.svg");
const char[] ICON_SCRIPT = $embed("../../resources/icons/script.svg");
const char[] ICON_TEXT = $embed("../../resources/icons/text.svg");
const char[] ICON_ANIMATION = $embed("../../resources/icons/anim.svg");
const char[] ICON_ARCHIVE = $embed("../../resources/icons/archive.svg");

Texture[IconKind::len] icons;

fn void load_icons()
{
	char[][IconKind::len] svgs = { ICON_FOLDER, ICON_FILE, ICON_TEXTURE, ICON_MESH, ICON_AUDIO, ICON_SCRIPT, ICON_TEXT, ICON_ANIMATION, ICON_ARCHIVE };
	foreach (i, svg : svgs)
	{
		icons[i] = raven::texture_create_from_svg((ZString)svg.ptr, svg.len, 0) ?? (Texture)raven::INVALID_ID;
	}
}

fn IconKind icon_for(String name)
{
	switch (formats::type_of(name))
	{
		case "dds": case "png": case "tga": case "bmp": case "jpg":
			return TEXTURE;
		case "nif": case "btr": case "bto": case "tri": case "egm": case "mesh": case "morph":
			return MESH;
		case "wav": case "xwm": case "fuz": case "lip": case "mp3": case "ogg": case "wem":
			return AUDIO;
		case "pex": case "psc": case "lua": case "esp": case "esm": case "esl":
			return SCRIPT;
		case "txt": case "ini": case "xml": case "json": case "csv": case "cfg": case "strings": case "dlstrings": case "ilstrings":
			return TEXT;
		case "hkx": case "kf": case "af": case "agx":
			return ANIMATION;
		case "bsa": case "ba2":
			return ARCHIVE;
		default:
			return FILE;
	}
}

// ---------------------------------------------------------------- tree

List{TreeItem} tree_items;   // node → item

// a press on an item that moves further than this starts a drag to the file manager
const float DRAG_DISTANCE = 6;
bool drag_armed;
float drag_x;
float drag_y;

fn void setup_tree(TreeView tree)
{
	tree_items.init(mem);
	reopen.init(mem);
	populated.init(mem);
	closed_folders.init(mem);
	load_icons();
	tree.set_multi_select(true);
	tree.set_selection_changed_callback(&tree_selection_changed, null);
	tree.set_activated_callback(&tree_activated, null);
	tree.set_event_callback(&tree_event, null);
	tree.set_drop_callback(&tree_drop, null);
	tree.set_context_callback(&tree_context, null);
}

<* The node of an item; -1 for none or for the placeholder of an unopened folder. *>
fn int node_of(Id item) => item == raven::INVALID_ID ? -1 : (int)(uptr)((TreeItem)item).get_user_handle() - 1;

// Items are made lazily, like a file manager: a folder gets its children
// when it is first opened (until then a placeholder child gives it its arrow),
// so an archive of 350,000 files shows at once.
List{bool} populated;        // node → its children have items
List{int} closed_folders;    // folders with items whose children have none yet

<* Adds the item of node `id` (and the placeholder of a folder). *>
fn void add_item(TreeView view_tree, Model* m, int id)
{
	Node* n = m.tree.node(id);
	Id parent = n.parent > 0 ? tree_items[n.parent] : raven::INVALID_ID;
	TreeItem item;
	@pool()
	{
		item = view_tree.add_item(parent, n.name.zstr_tcopy());
	};
	item.set_user_handle((void*)(uptr)(id + 1));
	IconKind kind = n.entry < 0 ? IconKind.FOLDER : icon_for(n.name);
	Texture icon = icons[kind.ordinal];
	if (icon != raven::INVALID_ID) item.set_icon(icon, 0, 0, 1, 1);
	if (n.entry >= 0 && !n.included) item.set_text_color(0.5f, 0.5f, 0.5f, 1.0f);
	tree_items[id] = item;
	if (n.entry < 0 && n.child_count)
	{
		view_tree.add_item(item, "");
		closed_folders.push(id);
	}
}

// ---------------------------------------------------------------- texture type pills (projects and archives)
// In an archive the pills show what the names say (they can't be changed there).

// The tree items only hold a text and an icon: the type of each texture is
// a pill painted by a layer over the tree, which mouse events pass through.
// It finds the rows on show by asking the tree which item is at each height.
Custom tag_layer;
bool has_tag_layer;

const float PILL_TEXT_SIZE = 11;
const float PILL_PAD = 8;           // text to the pill's sides
const float PILL_RIGHT = 22;        // from the tree's right side (its scrollbar)

<* Puts the pill layer over the tree (`box` is the Overlay holding it). *>
fn void setup_tag_layer(Widget box)
{
	tag_layer = raven::custom_create();
	tag_layer.set_hit_testable(false);
	tag_layer.set_paint_callback(&paint_tags, null);
	box.add_child(tag_layer);
	has_tag_layer = true;
}

<* The pills are painted again: the rows moved or a type changed. *>
fn void render_tags()
{
	if (has_tag_layer) tag_layer.invalidate();
}

fn void paint_tags(Id widget, Painter* p, float width, float height, void* user_data) @private
{
	if (model.mode != PROJECT && model.mode != ARCHIVE) return;
	TreeView t = view.tree;
	Font font = t.get_font();
	float probe = width * 0.5f;
	Id row = raven::INVALID_ID;
	float top = 0;
	for (float y = 0; y <= height; y += 1)
	{
		Id item = y < height ? (Id)t.get_item_at(probe, y) : raven::INVALID_ID;
		if (item == row) continue;
		if (row != raven::INVALID_ID) paint_pill(p, font, row, width - PILL_RIGHT, top, y - top);
		row = item;
		top = y;
	}
}

<* The colour of a type: one per family (colour, normal, one-channel data, light, UI …); grey when the name does not tell. *>
fn float[3] pill_color(TexTag tag) @private
{
	switch (tag)
	{
		case AUTO: return { 0.62f, 0.62f, 0.62f };
		case DIFFUSE:
		case ALBEDO: return { 0.96f, 0.62f, 0.28f };
		case NORMAL:
		case MODEL_NORMAL: return { 0.52f, 0.56f, 1.0f };
		case METALLIC:
		case ROUGHNESS:
		case AMBIENT_OCCLUSION:
		case HEIGHT:
		case GLOSSINESS:
		case OPACITY: return { 0.30f, 0.76f, 0.74f };
		case SPECULAR:
		case ENVIRONMENT_MASK:
		case CUBEMAP: return { 0.90f, 0.80f, 0.30f };
		case GLOW:
		case SUBSURFACE:
		case BACKLIGHT:
		case TRANSMISSIVE: return { 0.95f, 0.45f, 0.70f };
		case UI: return { 0.36f, 0.80f, 0.46f };
		case FLOW:
		case OTHER: return { 0.66f, 0.66f, 0.78f };
	}
}

<*
 The pill of one row, right-aligned: the type's name in its colour, a dot
 in front when it was tagged by hand, "Diffuse?" in grey when the name does
 not tell. Nothing for folders and files that are not textures.
*>
fn void paint_pill(Painter* p, Font font, Id item, float right, float top, float height) @private
{
	int id = node_of(item);
	if (id <= 0 || id >= model.tree.len()) return;
	Node* n = model.tree.node(id);
	if (n.entry < 0) return;
	TexTag tag;
	bool tagged;
	if (!model.texture_tag(n.entry, &tag, &tagged)) return;
	@pool()
	{
		ZString text = tag == AUTO ? "Diffuse?" : tag.label().zstr_tcopy();
		float tw;
		float th;
		font.measure_text(PILL_TEXT_SIZE, text, &tw, &th);
		float ph = math::min(height - 4, th + 5);
		if (ph < 8) return;
		float dot = tagged ? 9 : 0;
		float pw = tw + PILL_PAD * 2 + dot;
		float x = right - pw;
		float y = top + (height - ph) * 0.5f;
		if (x < 0) return;
		float[3] c = pill_color(tag);
		// dark theme: a dim fill and light text; light theme: a pale fill and dark text
		float fill = model.dark ? 0.22f : 0.16f;
		float[3] ink;
		for (int k = 0; k < 3; k++) ink[k] = model.dark ? c[k] + (1 - c[k]) * 0.35f : c[k] * 0.55f;
		float alpha = n.included ? 1.0f : 0.45f;
		p.rect(x, y, pw, ph, ph * 0.5f, c[0], c[1], c[2], fill * alpha);
		p.rect_outline(x, y, pw, ph, ph * 0.5f, 1, c[0], c[1], c[2], 0.75f * alpha);
		if (tagged) p.circle(x + PILL_PAD + 2.5f, y + ph * 0.5f, 2.5f, ink[0], ink[1], ink[2], alpha);
		p.text(font, PILL_TEXT_SIZE, x + PILL_PAD + dot, y + (ph - th) * 0.5f, text, ink[0], ink[1], ink[2], alpha);
	};
}

// ---------------------------------------------------------------- project file menu (right click)

// Eight menus, made once: with or without the Tags submenu (texture types),
// Preview All (models selected), and the Export submenu's Models and
// Textures parts.
struct TreeMenu @private
{
	Menu menu;
	MenuItem[TexTag::len] items;   // of the Tags submenu
}

TreeMenu[8] tree_menus @private;

<*
 Preview All (models selected), then the Export submenu: Models as OBJ or
 FBX, Textures as PNG, BMP or TGA, as far as such files are selected.
*>
fn void add_export_items(Menu menu, bool models, bool textures) @private
{
	if (models)
	{
		MenuItem all = menu.add_item("Preview All");
		all.set_clicked_callback(&preview_all_menu_clicked, null);
	}
	Menu sub = menu.add_menu("Export");
	if (models)
	{
		sub.add_header("Models");
		MenuItem obj = sub.add_item("OBJ…");
		obj.set_clicked_callback(&convert_menu_clicked, (void*)(uptr)ModelFormat.OBJ.ordinal);
		MenuItem fbx = sub.add_item("FBX…");
		fbx.set_clicked_callback(&convert_menu_clicked, (void*)(uptr)ModelFormat.FBX.ordinal);
	}
	if (models && textures) sub.add_separator();
	if (textures)
	{
		sub.add_header("Textures");
		@pool()
		{
			foreach (f : PictureFormat::values)
			{
				MenuItem mi = sub.add_item(string::tformat_zstr("%s…", f.label()));
				mi.set_clicked_callback(&texture_export_menu_clicked, (void*)(uptr)f.ordinal);
			}
		};
	}
}

fn void texture_export_menu_clicked(Id item, void* user_data) @private
{
	dispatch({ .kind = EXPORT_TEXTURES, .value = (long)(uptr)user_data });
}

fn void preview_all_menu_clicked(Id item, void* user_data) @private
{
	dispatch({ .kind = PREVIEW_MODELS });
}

fn void convert_menu_clicked(Id item, void* user_data) @private
{
	dispatch({ .kind = CONVERT_MODELS, .value = (long)(uptr)user_data });
}

fn TreeMenu* tree_menu(bool tags, bool models, bool textures) @private
{
	TreeMenu* t = &tree_menus[(tags ? 1 : 0) | (models ? 2 : 0) | (textures ? 4 : 0)];
	if (t.menu) return t;
	t.menu = raven::menu_create();
	MenuItem folder = t.menu.add_item("New Folder…");
	folder.set_shortcut_text("Ctrl+Shift+N");
	folder.set_clicked_callback(&new_folder_menu_clicked, null);
	t.menu.add_separator();
	if (models || textures)
	{
		add_export_items(t.menu, models, textures);
		t.menu.add_separator();
	}
	if (tags)
	{
		Menu sub = t.menu.add_menu("Tags");
		@pool()
		{
			foreach (tag : TexTag::values)
			{
				if (tag == DIFFUSE) sub.add_separator();
				MenuItem mi = sub.add_item(tag.label().zstr_tcopy());
				mi.set_checkable(true);
				mi.set_clicked_callback(&tag_menu_clicked, (void*)(uptr)tag.ordinal);
				t.items[tag.ordinal] = mi;
			}
		};
		t.menu.add_separator();
	}
	MenuItem rename = t.menu.add_item("Rename…");
	rename.set_shortcut_text("F2");
	rename.set_clicked_callback(&rename_menu_clicked, null);
	MenuItem del = t.menu.add_item("Delete from Project");
	del.set_shortcut_text("Del");
	del.set_clicked_callback(&delete_menu_clicked, null);
	return t;
}

Menu blank_menu @private;   // right click on the empty space of the tree

fn Menu tree_blank_menu() @private
{
	if (blank_menu) return blank_menu;
	blank_menu = raven::menu_create();
	MenuItem folder = blank_menu.add_item("New Folder…");
	folder.set_shortcut_text("Ctrl+Shift+N");
	folder.set_clicked_callback(&new_folder_menu_clicked, null);
	return blank_menu;
}

int menu_node @private;   // the item right-clicked; 0 for the empty space

Menu[4] archive_menus @private;   // right click on models and / or textures in an archive

fn Menu archive_export_menu(bool models, bool textures) @private
{
	Menu* m = &archive_menus[(models ? 1 : 0) | (textures ? 2 : 0)];
	if (*m) return *m;
	*m = raven::menu_create();
	add_export_items(*m, models, textures);
	return *m;
}

<*
 Right click on the tree in a project. On an item: New Folder (in its
 folder), Tags (the texture type of the selected textures), Rename, Delete.
 On the empty space: New Folder at the root.
*>
fn void tree_context(Id tree, Id item, float x, float y, void* user_data) @private
{
	if (model.mode == ARCHIVE)
	{
		// an archive: Preview All and Export, when models or textures are selected
		int node = node_of(item);
		if (node <= 0) return;
		tree_selection_changed(tree, item, null);
		bool models = model.has_selected_models();
		bool textures = model.has_selected_textures();
		if (models || textures) archive_export_menu(models, textures).open(view.window, x, y);
		return;
	}
	if (model.mode != PROJECT) return;
	if (item == raven::INVALID_ID)
	{
		menu_node = 0;
		tree_blank_menu().open(view.window, x, y);
		return;
	}
	int node = node_of(item);
	if (node <= 0) return;
	menu_node = node;
	// the tree selected the item under the pointer first: the model follows
	tree_selection_changed(tree, item, null);
	TexTag current;
	bool mixed;
	bool tags = model.selected_tag(&current, &mixed);
	TreeMenu* t = tree_menu(tags, model.has_selected_models(), model.has_selected_textures());
	if (tags) foreach (tag : TexTag::values) t.items[tag.ordinal].set_checked(!mixed && tag == current);
	t.menu.open(view.window, x, y);
}

fn void tag_menu_clicked(Id item, void* user_data) @private
{
	dispatch({ .kind = SET_TAG, .value = (long)(uptr)user_data });
}

fn void new_folder_menu_clicked(Id item, void* user_data) @private => show_new_folder_dialog(menu_node);

fn void rename_menu_clicked(Id item, void* user_data) @private => show_rename_dialog(menu_node);

fn void delete_menu_clicked(Id item, void* user_data) @private => delete_selected_files();

<* Delete (key or menu): the selected files leave the project; the open folders stay open. *>
fn void delete_selected_files()
{
	if (model.mode != PROJECT || !model.selection.len()) return;
	remember_open_folders();
	dispatch({ .kind = DELETE_FILES });
	view.render(&model);     // now: the rebuild of the tree reopens the folders
	forget_open_folders();   // used by the render, or nothing was removed
}

// ---------------------------------------------------------------- name dialog: rename, new folder (projects)

const char[] RENAME_DIALOG_XML = $embed("../../resources/ui/rename_dialog.xml");

int rename_node @private;    // the item renamed, or the one the new folder goes beside / in
bool making_folder @private; // the dialog names a new folder

<* Opens the name dialog: `title`, where it is (`folder`, "" for the root), the name to start from, a note. *>
fn void open_name_dialog(ZString title, String folder, String name, ZString note) @private
{
	Widget? card = load_template(RENAME_DIALOG_XML);
	if (catch card) return;
	@pool()
	{
		child(card, "title", Label).set_text(title);
		child(card, "where", Label).set_text(folder.len ? string::tformat_zstr("In %s", folder) : "At the root of the archive");
		child(card, "note", Label).set_text(note);
		child(card, "ok", Button).set_text(making_folder ? "Create" : "Rename");
		TextInput input = child(card, "name", TextInput);
		input.set_text(name.zstr_tcopy());
		input.set_committed_callback(&rename_committed, null);
		raven::dialog_open(view.window, card, &on_rename_closed, null);
		input.focus();
		input.select_all();
	};
}

<* Asks the new name of the project file or folder of `node` (F2, or right click › Rename…). *>
fn void show_rename_dialog(int node)
{
	if (!view.window || model.mode != PROJECT || node <= 0 || node >= model.tree.len()) return;
	rename_node = node;
	making_folder = false;
	@pool()
	{
		String[2] parts = formats::split_dir(model.tree.path_of(node, tmem));
		open_name_dialog(model.tree.is_folder(node) ? "Rename Folder" : "Rename File", parts[0], parts[1],
			"Only the name inside the archive changes. The file on disk keeps its name.");
	};
}

<* Asks the name of a new folder in the folder of `node` (0: the root; right click › New Folder…). *>
fn void show_new_folder_dialog(int node)
{
	if (!view.window || model.mode != PROJECT || node < 0 || node >= model.tree.len()) return;
	rename_node = node;
	making_folder = true;
	@pool()
	{
		open_name_dialog("New Folder", model.tree.path_of(model.tree.folder_of(node), tmem), "New Folder",
			"Drop files on the new folder to add them there. An archive has no empty folders: one left empty is saved with the project but not built.");
	};
}

<* Actions of the name dialog. *>
fn bool on_rename_action(Id sender, String action)
{
	switch (action)
	{
		case "rename.ok": raven::dialog_close(sender, 1);
		case "rename.cancel": raven::dialog_close(sender, 0);
		default: return false;
	}
	return true;
}

fn void rename_committed(Id input, ZString text, void* user_data) @private => raven::dialog_close(input, 1);

fn void on_rename_closed(Id content, CInt result, void* user_data) @private
{
	if (result != 1) return;
	TextInput input = child((Widget)content, "name", TextInput);
	if (input == raven::INVALID_ID) return;
	if (rename_node < 0 || rename_node >= model.tree.len()) return;
	@pool()
	{
		String name = input.get_text().str_view().tcopy();
		if (making_folder)
		{
			// the folder it goes in opens to show it
			remember_open_folders();
			String parent = model.tree.path_of(model.tree.folder_of(rename_node), tmem);
			if (parent.len) reopen.push(parent.copy(mem));
			dispatch({ .kind = NEW_FOLDER, .index = rename_node, .text = name });
		}
		else
		{
			String old = model.tree.path_of(rename_node, tmem);
			String parent = formats::split_dir(old)[0];
			String fresh = formats::normalize_path(tmem, parent.len ? string::tformat("%s\\%s", parent, name.trim()) : name.trim());
			remember_open_folders(old, fresh);
			dispatch({ .kind = RENAME_ITEM, .index = rename_node, .text = name });
		}
		view.render(&model);     // now: the rebuild of the tree reopens the folders
		forget_open_folders();   // used by the render, or the name was refused
	};
}

// ---------------------------------------------------------------- open folders across a rebuild

// Deleting or renaming rebuilds the tree: the folders open before are opened again.
List{String} reopen @private;

<* Notes the open folders, `from` (a renamed folder) read as `to`. *>
fn void remember_open_folders(String from = "", String to = "") @private
{
	forget_open_folders();
	@pool()
	{
		String below = string::tformat("%s\\", from);
		foreach (id, &n : model.tree.nodes)
		{
			if (id == 0 || n.entry >= 0 || id >= tree_items.len() || tree_items[id] == raven::INVALID_ID) continue;
			if (!tree_items[id].is_expanded()) continue;
			String p = model.tree.path_of((int)id, tmem);
			if (from.len && p == from)
			{
				p = to;
			}
			else if (from.len && p.starts_with(below))
			{
				p = string::tformat("%s%s", to, p[from.len..]);
			}
			reopen.push(p.copy(mem));
		}
	};
}

fn void forget_open_folders() @private
{
	foreach (p : reopen) free(p.ptr);
	reopen.clear();
}

<* After a rebuild: opens the folders noted by remember_open_folders. *>
fn void reopen_folders(TreeView view_tree, Model* m) @private
{
	if (!reopen.len()) return;
	@pool()
	{
		// parents come before their children
		foreach (id, &n : m.tree.nodes)
		{
			if (id == 0 || n.entry >= 0 || tree_items[id] == raven::INVALID_ID) continue;
			String p = m.tree.path_of((int)id, tmem);
			foreach (r : reopen)
			{
				if (r != p) continue;
				expand(view_tree, m, (int)id);
				break;
			}
		}
	};
	forget_open_folders();
}

<* Gives a folder the items of its children, in place of its placeholder. *>
fn void populate(TreeView view_tree, Model* m, int id)
{
	if (populated[id]) return;
	populated[id] = true;
	// the real children go in before the placeholder leaves: a folder left
	// without children for a moment is collapsed again by the tree
	TreeItem item = id > 0 ? tree_items[id] : (TreeItem)raven::INVALID_ID;
	bool placeholder = id > 0 && item.get_child_count() > 0;
	bool open = id > 0 && item.is_expanded();
	foreach (c : m.tree.children_of(id)) add_item(view_tree, m, c);
	if (placeholder) item.get_child(0).destroy();
	if (open) item.set_expanded(true);
	foreach (c : m.tree.children_of(id))
	{
		if (m.selection_contains(c)) tree_items[c].set_selected(true);
	}
}

<* Folders the user just opened get their children. *>
fn void populate_opened(void* user_data)
{
	sz k = 0;
	while (k < closed_folders.len())
	{
		int id = closed_folders[k];
		if (id < tree_items.len() && tree_items[id].is_expanded())
		{
			closed_folders.remove_at(k);
			populate(view.tree, &model, id);
			render_tags();
			continue;
		}
		k++;
	}
}

fn void expand(TreeView view_tree, Model* m, int id)
{
	populate(view_tree, m, id);
	tree_items[id].set_expanded(true);
	foreach (k, f : closed_folders)
	{
		if (f == id)
		{
			closed_folders.remove_at(k);
			break;
		}
	}
}

<*
 Opens a folder and every folder below it (Alt + double click, or * on the
 keypad as in Explorer). Parents are opened before their children, so each
 one has its items by the time its subfolders are reached.
*>
fn void expand_all(TreeView view_tree, Model* m, int id) => @pool()
{
	if (id <= 0 || id >= m.tree.len() || !m.tree.is_folder(id)) return;
	List{int} todo;
	todo.init(tmem);
	todo.push(id);
	while (todo.len())
	{
		int f = todo.pop()!!;
		expand(view_tree, m, f);
		foreach (c : m.tree.children_of(f))
		{
			if (m.tree.is_folder(c)) todo.push(c);
		}
	}
	render_tags();
}

<* Closes a folder and every opened folder below it (Alt + double click on an open folder). *>
fn void collapse_all(TreeView view_tree, Model* m, int id) => @pool()
{
	if (id <= 0 || id >= m.tree.len() || !m.tree.is_folder(id)) return;
	List{int} todo;
	todo.init(tmem);
	todo.push(id);
	while (todo.len())
	{
		int f = todo.pop()!!;
		if (f >= tree_items.len() || tree_items[f] == raven::INVALID_ID) continue;
		tree_items[f].set_expanded(false);
		if (!populated[f]) continue;   // nothing opened below a folder that never had items
		foreach (c : m.tree.children_of(f))
		{
			if (m.tree.is_folder(c)) todo.push(c);
		}
	}
	render_tags();
}

<* Recreates the items of the tree from Model.tree. *>
fn void render_tree(TreeView view_tree, Model* m)
{
	FileTree* t = &m.tree;
	view_tree.clear_items();
	tree_items.clear();
	populated.clear();
	closed_folders.clear();
	for (sz k = 0; k < t.len(); k++)
	{
		tree_items.push((TreeItem)raven::INVALID_ID);
		populated.push(false);
	}
	if (t.len() <= 1)
	{
		forget_open_folders();
		return;
	}
	populate(view_tree, m, 0);
	if (reopen.len())
	{
		reopen_folders(view_tree, m);
		return;
	}
	// open like a file manager: down a chain of single folders ("meshes" → "armor"),
	// and everything when a filter leaves few files
	if (m.filtered && t.node(0).files <= 5000)
	{
		// parents come before their children: one pass opens every folder
		foreach (id, &n : t.nodes)
		{
			if (id > 0 && n.entry < 0) expand(view_tree, m, (int)id);
		}
		return;
	}
	int id = 0;
	while (true)
	{
		int[] kids = t.children_of(id);
		if (kids.len != 1 || !t.is_folder(kids[0])) break;
		id = kids[0];
		expand(view_tree, m, id);
	}
}

<* Model-chosen selection (Select All / None) shown in the tree. *>
fn void render_tree_selection(TreeView view_tree, Model* m)
{
	view_tree.clear_selection();
	foreach (id : m.selection)
	{
		if (id < tree_items.len() && tree_items[id] != raven::INVALID_ID) tree_items[id].set_selected(true);
	}
}

<* Project files that left or joined the build: dimmed or not. *>
fn void render_included(Model* m)
{
	foreach (id, &n : m.tree.nodes)
	{
		if (n.entry < 0 || id >= tree_items.len() || tree_items[id] == raven::INVALID_ID) continue;
		if (n.included)
		{
			tree_items[id].set_text_color(0, 0, 0, 0);
		}
		else
		{
			tree_items[id].set_text_color(0.5f, 0.5f, 0.5f, 1.0f);
		}
	}
}

fn void tree_selection_changed(Id tree, Id item, void* user_data)
{
	TreeView t = (TreeView)tree;
	@pool()
	{
		CInt count = t.get_selection_count();
		int[] nodes = mem::talloc_array(int, count);
		sz n = 0;
		for (CInt k = 0; k < count; k++)
		{
			int id = node_of(t.get_selection(k));
			if (id > 0) nodes[n++] = id;  // not a placeholder of an unopened folder
		}
		dispatch({ .kind = SELECTION_CHANGED, .index = node_of(item), .nodes = nodes[:n] });
	};
}

fn void tree_activated(Id tree, Id item, void* user_data)
{
	dispatch({ .kind = ITEM_ACTIVATED, .index = node_of(item) });
}

fn CInt tree_event(Id widget, Event* event, void* user_data)
{
	render_tags();   // scrolled, opened, resized …: the rows may have moved
	switch (event.type)
	{
		case EventType.MOUSE_DOWN:
			// Alt + double click on a folder: open (or close) it with all its subfolders
			if (event.button == MouseButton.LEFT && event.clicks == 2 && event.modifiers.has(Modifier.ALT))
			{
				TreeView t = (TreeView)widget;
				TreeItem item = t.get_item_at(event.local_x, event.local_y);
				int id = node_of(item);
				if (id > 0 && model.tree.is_folder(id))
				{
					if (item.is_expanded())
					{
						collapse_all(t, &model, id);
					}
					else
					{
						expand_all(t, &model, id);
					}
					return raven::TRUE;
				}
			}
			drag_armed = event.button == MouseButton.LEFT && event.clicks == 1
				&& ((TreeView)widget).get_item_at(event.local_x, event.local_y) != raven::INVALID_ID;
			drag_x = event.local_x;
			drag_y = event.local_y;
		case EventType.MOUSE_UP:
			drag_armed = false;
			raven::task_post(&populate_opened, null);
		case EventType.MOUSE_MOVE:
			if (drag_armed && math::abs(event.local_x - drag_x) + math::abs(event.local_y - drag_y) > DRAG_DISTANCE)
			{
				drag_armed = false;
				// after this event: the tree has selected the pressed item by then
				raven::task_post(&drag_out, null);
			}
		case EventType.KEY_UP:
			raven::task_post(&populate_opened, null);  // → / Enter open folders too
		case EventType.KEY_DOWN:
			if (event.key == Key.SPACE)
			{
				dispatch({ .kind = TOGGLE_INCLUDE });
				return raven::TRUE;
			}
			if (event.key == Key.DELETE && model.mode == PROJECT)
			{
				delete_selected_files();
				return raven::TRUE;
			}
			if (event.key == Key.F2 && model.mode == PROJECT)
			{
				show_rename_dialog(model.focus > 0 ? model.focus : (model.selection.len() ? model.selection[0] : -1));
				return raven::TRUE;
			}
			if (event.key == Key.A && event.modifiers.has(Modifier.CTRL))
			{
				dispatch({ .kind = SELECT_ALL });
				return raven::TRUE;
			}
			if (event.key == Key.KP_MULTIPLY)
			{
				// * on the keypad (as in Explorer): everything below the selected folder
				TreeView t = (TreeView)widget;
				int id = t.get_selection_count() > 0 ? node_of(t.get_selection(0)) : -1;
				if (model.focus > 0) id = model.focus;
				if (id > 0 && !model.tree.is_folder(id)) id = model.tree.folder_of(id);
				expand_all(t, &model, id);
				return raven::TRUE;
			}
		default:
			break;
	}
	return raven::FALSE;
}

<*
 Drops on the tree. Files from the file manager are added to the project in
 the folder under the pointer (highlighted while dragging). A drag of the
 project's own items moves them there instead (project_drop).
*>
fn CInt tree_drop(Id target, DropEvent* event, void* user_data)
{
	TreeView t = (TreeView)target;
	if (event.drag_type || is_own_drop(event)) return project_drop(t, event);
	// the paths are only known once dropped: accept any drag from outside until then
	TreeItem item = t.get_item_at(event.local_x, event.local_y);
	int folder = model.mode == PROJECT ? model.tree.folder_of(node_of(item)) : 0;
	switch (event.phase)
	{
		case DropPhase.ENTER:
		case DropPhase.MOVE:
			if (folder > 0)
			{
				t.set_drop_highlight(tree_items[folder], false);
			}
			else
			{
				t.set_drop_highlight(raven::INVALID_ID, true);
			}
		case DropPhase.LEAVE:
			t.set_drop_highlight(raven::INVALID_ID, false);
		case DropPhase.DROPPED:
			t.set_drop_highlight(raven::INVALID_ID, false);
			if (!event.path_count) return raven::FALSE;
			dispatch_drop(event, folder);
	}
	return raven::TRUE;
}

<* The type of a drag of staged items inside the project tree (raven::drag_begin). *>
const ZString PROJECT_DRAG = "bam/project-items";

<*
 Project files dragged with the system's drag and drop (so they can leave
 the window for the file manager). When the same files come back to the tree
 it is not files to add: it is a move. Raven may hand over the drop only once
 the system's drag loop is over, so the paths are kept a little longer.
*>
List{String} own_paths;   // copies (mem) of the paths handed to the system drag
bool own_dragging;
bool own_moved;           // the last such drag ended in a move
std::time::Clock own_ended;

const long OWN_DROP_GRACE_NS = 3_000_000_000;

fn void own_paths_clear()
{
	foreach (p : own_paths) free(p.ptr);
	own_paths.clear();
}

fn void own_drag_begin(String[] paths)
{
	if (!own_paths.allocator) own_paths.init(mem);
	own_paths_clear();
	foreach (p : paths) own_paths.push(p.copy(mem));
	own_dragging = true;
	own_moved = false;
}

fn void own_drag_ended()
{
	own_dragging = false;
	own_ended = clock::now();
}

<*
 Whether this drop is the project's own files coming back (see own_paths).
 Before the drop the paths are not known: then it is while such a drag is
 under way, or just after.
*>
fn bool is_own_drop(DropEvent* event)
{
	if (model.mode != PROJECT || event.drag_type || !own_paths.len()) return false;
	if (!own_dragging && (long)own_ended.to_now() > OWN_DROP_GRACE_NS)
	{
		own_paths_clear();
		return false;
	}
	if (event.phase != DropPhase.DROPPED) return true;
	if (event.path_count != own_paths.len()) return false;
	for (CInt k = 0; k < event.path_count; k++)
	{
		String p = event.paths[k].str_view();
		bool found = false;
		foreach (o : own_paths) if (o.to_lower_tcopy().replace(tmem, "/", "\\") == p.to_lower_tcopy().replace(tmem, "/", "\\")) found = true;
		if (!found) return false;
	}
	return true;
}

<*
 A drag of the project's own items over the tree: Raven's drag of a
 selection with folders, or the system drag of staged files (own_paths).
 Dropped on a folder (or a file in it, or the empty space: the root) they
 move there. Only their paths in the archive change, never the files on
 disk. A folder can't go inside itself: the drop is refused there.
*>
fn CInt project_drop(TreeView t, DropEvent* event)
{
	if (model.mode != PROJECT) return raven::FALSE;
	if (event.drag_type && event.drag_type.str_view() != PROJECT_DRAG.str_view()) return raven::FALSE;
	int folder = model.tree.folder_of(node_of(t.get_item_at(event.local_x, event.local_y)));
	bool allowed = can_move_into(folder);
	switch (event.phase)
	{
		case DropPhase.ENTER:
		case DropPhase.MOVE:
			if (!allowed)
			{
				t.set_drop_highlight(raven::INVALID_ID, false);
				return raven::FALSE;
			}
			if (folder > 0)
			{
				t.set_drop_highlight(tree_items[folder], false);
			}
			else
			{
				t.set_drop_highlight(raven::INVALID_ID, true);
			}
		case DropPhase.LEAVE:
			t.set_drop_highlight(raven::INVALID_ID, false);
		case DropPhase.DROPPED:
			t.set_drop_highlight(raven::INVALID_ID, false);
			if (!allowed)
			{
				model.set_message("Not moved: a folder can't go inside itself.");
				view.render(&model);
				return raven::FALSE;
			}
			if (!event.drag_type)
			{
				own_paths_clear();
				own_moved = true;
			}
			dispatch({ .kind = MOVE_ITEMS, .index = folder });
	}
	return raven::TRUE;
}

<* False when the folder node `folder` is one of the selected folders or inside one. *>
fn bool can_move_into(int folder)
{
	foreach (id : model.selection)
	{
		if (id <= 0 || id >= model.tree.len() || !model.tree.is_folder(id)) continue;
		for (int up = folder; up > 0; up = model.tree.node(up).parent)
		{
			if (up == id) return false;
		}
	}
	return true;
}

<*
 A selection of a project holding folders: dragged with Raven's own drag,
 which only the tree takes (a move). A staged folder has no one place on
 disk to hand to the file manager.
*>
fn void project_folder_drag()
{
	@pool()
	{
		int[] tops = model.top_selection();
		if (!tops.len) return;
		DString ids;
		ids.init(tmem);
		foreach (id : tops) ids.appendf("%d ", id);
		String label = tops.len == 1 ? model.tree.node(tops[0]).name : string::tformat("%d items", tops.len);
		(void)raven::drag_begin(view.tree, PROJECT_DRAG, ids.str_view().zstr_tcopy(), label.zstr_tcopy());
	};
}

<* The status line after files were dragged out of the window. *>
fn void drag_out_copied(sz count) @private
{
	model.set_message("Copied %d item(s) out of %s.", count, model.mode != ARCHIVE ? "the project" : model.open.len() == 1 ? path_name(model.open[0].file_path) : "the archives");
	view.render(&model);
}

fn void dispatch_drop(DropEvent* event, int node)
{
	@pool()
	{
		String[] paths = mem::talloc_array(String, event.path_count);
		for (CInt k = 0; k < event.path_count; k++) paths[k] = event.paths[k].str_view();
		dispatch({ .kind = DROP_FILES, .index = node, .paths = paths });
	};
}

<*
 Drag to the file manager: the selection is written to a temporary folder
 and those files are dragged with the system's drag and drop, so a drop in
 Explorer (or on the desktop, or in another program) copies real files.
 Windows only (the shell's own drag, platform::drag_files). The Raven
 libraries shipped for Linux and macOS can't drag out of a window (they
 predate Rdrag_begin_external, which the bindings declare): there project
 items still move inside the tree, and archive files are extracted with
 Extract Selected.
*>
fn void drag_out(void* user_data)
{
	if (!model.selection.len()) return;
	const bool EXTERNAL = env::WIN32;
	if (model.mode == PROJECT)
	{
		bool folders = false;
		foreach (id : model.selection) if (id > 0 && id < model.tree.len() && model.tree.is_folder(id)) folders = true;
		if (folders || !EXTERNAL)
		{
			project_folder_drag();
			return;
		}
	}
	if (!EXTERNAL)
	{
		show_toast("Dragging files out of the window isn't available here yet: use Extract Selected", false);
		return;
	}
	NativeWindow native;
	if (!view.window.get_native_handle(&native)) return;
	@pool()
	{
		String[]? paths = model.export_selection();
		if (catch err = paths)
		{
			if (err == SELECTION_TOO_LARGE)
			{
				show_toast("Too much to drag at once: use Extract Selected", false);
			}
			else if (err != formats::NOTHING_TO_BUILD)
			{
				model.fail(err, "drag and drop");
				view.render(&model);
			}
			return;
		}
		if (!paths.len) return;
		// the staged files themselves are dragged: a drop back on the tree moves them in the project
		if (model.mode == PROJECT) own_drag_begin(paths);
		bool taken = platform::drag_files(native.window, paths);
		own_drag_ended();
		if (taken && !own_moved) drag_out_copied(paths.len);
	};
}

// ---------------------------------------------------------------- file dialogs

fn String? dialog_result(ZString z) @private
{
	if (!z) return io::FILE_NOT_FOUND~;
	return z.str_view().tcopy();
}

<* One archive or several (they are then shown together). *>
fn String[]? ask_open_archives()
{
	FileFilter[2] filters = { { "Bethesda archives (*.bsa, *.ba2)", "*.bsa;*.ba2" }, { "All files", "*" } };
	FileDialogDesc desc = {
		.parent = view.window, .title = "Open Archives (Ctrl / Shift + click to pick several)",
		.filters = &filters, .filter_count = 2, .flags = FileDialogFlags.MULTIPLE,
	};
	if (!raven::file_dialog_open(&desc)) return io::FILE_NOT_FOUND~;
	CInt n = raven::file_dialog_get_result_count();
	if (n <= 0) return io::FILE_NOT_FOUND~;
	String[] paths = mem::talloc_array(String, n);
	for (CInt i = 0; i < n; i++) paths[i] = raven::file_dialog_get_result(i).str_view().tcopy();
	return paths;
}

fn String? ask_open_project()
{
	FileFilter[1] filters = { { "BAM projects (*.bamproj)", "*.bamproj" } };
	FileDialogDesc desc = { .parent = view.window, .title = "Open Project", .filters = &filters, .filter_count = 1 };
	return dialog_result(raven::file_dialog_open(&desc));
}

<* `name` as a file name: the characters Windows refuses become '_' (temp memory). *>
fn String file_safe(String name)
{
	char[] out = mem::talloc_array(char, name.len);
	foreach (i, c : name) out[i] = c < 32 || "\\/:*?\"<>|".contains_char(c) ? '_' : c;
	return (String)out;
}

fn String? ask_save_project(String name)
{
	FileFilter[1] filters = { { "BAM projects (*.bamproj)", "*.bamproj" } };
	FileDialogDesc desc = {
		.parent = view.window, .title = "Save Project", .filters = &filters, .filter_count = 1,
		.file_name = string::tformat_zstr("%s.bamproj", file_safe(name)), .default_extension = "bamproj",
	};
	return dialog_result(raven::file_dialog_save(&desc));
}

fn String? ask_save_archive(String name, String ext)
{
	FileFilter[1] filters = { { ext == "ba2" ? "BA2 archive (*.ba2)" : "BSA archive (*.bsa)", ext == "ba2" ? "*.ba2" : "*.bsa" } };
	FileDialogDesc desc = {
		.parent = view.window, .title = "Build Archive", .filters = &filters, .filter_count = 1,
		.file_name = string::tformat_zstr("%s.%s", file_safe(name), ext), .default_extension = ext.zstr_tcopy(),
	};
	return dialog_result(raven::file_dialog_save(&desc));
}

fn String? ask_folder(String title)
{
	FileDialogDesc desc = { .parent = view.window, .title = title.zstr_tcopy() };
	return dialog_result(raven::file_dialog_select_folder(&desc));
}

// ---------------------------------------------------------------- error dialog

DString error_details;
bool error_details_ready;

<* Actions of the error dialog (error_dialog.xml). *>
fn bool on_error_action(Id sender, String action)
{
	switch (action)
	{
		case "error.close":
			raven::dialog_close(sender, 1);
		case "error.copy":
			raven::clipboard_set_text(error_details.zstr_view());
			show_toast("Error details copied to the clipboard", true);
		case "error.logs":
			dispatch({ .kind = SHOW_LOGS });
		default:
			return false;
	}
	return true;
}

<*
 The error dialog (error_dialog.xml): what happened, which file, what to
 try, and the precise debugging context (fault, File, Function, Line).
*>
fn void show_error(ErrorReport r)
{
	if (!view.window) return;
	@pool()
	{
		if (!error_details_ready)
		{
			error_details.init(mem);
			error_details_ready = true;
		}
		error_details.clear();
		error_details.append(r.to_text(tmem));

		Widget? card = load_template(ERROR_DIALOG_XML);
		if (catch card) return;
		child(card, "title", Label).set_text(string::tformat_zstr("⚠  %s", r.title));
		child(card, "summary", Label).set_text(r.summary.zstr_tcopy());
		Label subject = child(card, "subject", Label);
		subject.set_text(r.subject.zstr_tcopy());
		if (!r.subject.len) subject.set_visibility(Visibility.COLLAPSED);
		child(card, "remediation", Label).set_text(r.remediation.zstr_tcopy());
		child(card, "debug", Label).set_text(r.debug_text(tmem).zstr_tcopy());
		raven::dialog_open(view.window, card, null, null);
	};
}

fn void show_toast(String text, bool success)
{
	if (!view.toast) return;
	@pool()
	{
		view.toast.show_kind(text.zstr_tcopy(), success ? ToastKind.SUCCESS : ToastKind.INFO, 3.5);
	};
}
