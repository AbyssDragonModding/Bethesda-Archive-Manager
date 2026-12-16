<*
 Automatic game path resolver, and the games the user added by hand.

 Looks for each supported game in, in order:
   1. the registry keys the installers write (Windows): Bethesda's, then
      GOG's (GOG.com\Games\<product id>)
   2. every Steam library (libraryfolders.vdf) — Windows, Linux (+ Flatpak,
      Snap), macOS. Proton runs Steam's Windows games from the library itself.
   3. the GOG folders (C:\GOG Games, GOG Galaxy\Games…), whose game folders
      are recognised by the game's executable whatever they are called.
      Linux / macOS: also the games Heroic and Lutris installed (their
      installed.json / game .yml files) and the GOG folders inside Wine
      prefixes (~/.wine, Proton's compatdata, Heroic's, Lutris', CrossOver's
      and Whisky's bottles).
   4. common default folders (Bethesda.net, Xbox, C:\Games; ~/Games and the
      same folders inside Wine prefixes)
 Every install found is listed, so a game owned on Steam and on GOG shows
 twice; the store is worked out from the folder itself (store_of), not from
 where it was found, since GOG installers also write Bethesda's key.
 Games that are not found are left out, so the UI only shows installed games.

 Detection runs the first time BAM starts and when the user clicks Auto
 Detect; the list is then kept in settings.toml (settings.c3) with the games
 added by hand, so a game the user removed stays out of it.
 open_folder tells an install folder from a Data folder.
*>
module bam::core::detection;
import std::io, std::io::file, std::io::path, std::sort, std::collections::list, std::os::env;
import bam::formats, bam::platform;

enum GameId : char
{
	MORROWIND,
	OBLIVION,
	FALLOUT3,
	FALLOUT_NV,
	SKYRIM,
	SKYRIM_SE,
	FALLOUT4,
	FALLOUT76,
	STARFIELD,
}

<* Where an install came from; shown as a logo on the game's header. *>
enum Store : char
{
	STEAM,
	GOG,
	OTHER,     // Bethesda.net, Xbox, a copied folder… found in a default folder
	MANUAL,    // added by the user
}

const String[Store::len] STORE_NAMES = { "Steam", "GOG", "other", "added" };

struct GameDef
{
	GameId id;
	String title;
	String badge;          // short text shown in the game icon
	String registry;       // "Bethesda Softworks\<registry>", "installed path"
	String[3] steam_dirs;  // folder names under steamapps/common
	String data_dir;       // relative to the install folder
	float[3] color;        // badge tint, when the executable has no icon
	Target default_target; // archive format of this game
	String exe;            // the game's executable, relative to the install folder (its icon is the game's)
	String[3] gog_ids;     // GOG product ids (registry keys of GOG Galaxy and the offline installers)
	String marker;         // an archive only this game has (lower case): tells a folder without the exe apart
	String short_title;    // in place of the title when the store is added to it ("" the title)
}

// GOG ids from gogdb.org: the game's own id first, then the package (edition) ids.
const GameDef[*] GAMES = {
	{ MORROWIND, "Morrowind", "MW", "Morrowind", { "Morrowind", "", "" }, "Data Files", { 0.55f, 0.42f, 0.25f }, MORROWIND, "Morrowind.exe",
		{ "1435828767", "1440163901", "1432185303" }, "morrowind.bsa", "" },
	{ OBLIVION, "Oblivion", "OB", "Oblivion", { "Oblivion", "", "" }, "Data", { 0.35f, 0.55f, 0.30f }, OBLIVION, "Oblivion.exe",
		{ "1458058109", "2038522517", "1242989820" }, "oblivion - meshes.bsa", "" },
	{ FALLOUT3, "Fallout 3", "F3", "Fallout3", { "Fallout 3 goty", "Fallout 3", "" }, "Data", { 0.45f, 0.55f, 0.20f }, FALLOUT3_SKYRIM_LE, "Fallout3.exe",
		{ "1454315831", "1248282609", "" }, "fallout - voices.bsa", "" },
	{ FALLOUT_NV, "Fallout: New Vegas", "NV", "FalloutNV", { "Fallout New Vegas", "", "" }, "Data", { 0.75f, 0.50f, 0.20f }, FALLOUT3_SKYRIM_LE, "FalloutNV.exe",
		{ "1454587428", "1312824873", "" }, "fallout - voices1.bsa", "New Vegas" },
	{ SKYRIM, "Skyrim", "SK", "Skyrim", { "Skyrim", "", "" }, "Data", { 0.40f, 0.48f, 0.60f }, FALLOUT3_SKYRIM_LE, "TESV.exe",
		{ "", "", "" }, "skyrim - meshes.bsa", "" },
	{ SKYRIM_SE, "Skyrim Special Edition", "SE", "Skyrim Special Edition", { "Skyrim Special Edition", "Skyrim Anniversary Edition", "" }, "Data", { 0.30f, 0.50f, 0.75f }, SKYRIM_SE, "SkyrimSE.exe",
		{ "1711230643", "1801825368", "" }, "skyrim - meshes0.bsa", "Skyrim SE" },
	{ FALLOUT4, "Fallout 4", "F4", "Fallout4", { "Fallout 4", "", "" }, "Data", { 0.20f, 0.60f, 0.80f }, FO4_GENERAL, "Fallout4.exe",
		{ "1998527297", "", "" }, "fallout4 - meshes.ba2", "" },
	{ FALLOUT76, "Fallout 76", "76", "Fallout76", { "Fallout76", "Fallout 76", "" }, "Data", { 0.85f, 0.65f, 0.15f }, FO4_GENERAL, "Fallout76.exe",
		{ "", "", "" }, "seventysix - meshes.ba2", "" },
	{ STARFIELD, "Starfield", "SF", "Starfield", { "Starfield", "", "" }, "Data", { 0.60f, 0.45f, 0.80f }, STARFIELD_GENERAL, "Starfield.exe",
		{ "", "", "" }, "starfield - meshes01.ba2", "" },
};

fn GameDef def_of(GameId id) => GAMES[id.ordinal];

struct ArchiveRef
{
	String name;   // file name
	String path;   // full path
	long size;
}

struct DetectedGame
{
	GameDef def;
	Store store;
	bool shared;           // another install of the same game is listed: the title says which store
	String install_dir;
	String data_dir;
	String exe_path;       // "" when the executable is not there
	List{ArchiveRef} archives;
}

<* "Skyrim Special Edition", or "Skyrim SE (GOG)" when it is installed more than once (tmem). *>
fn String DetectedGame.label(&self)
{
	if (!self.shared) return self.def.title;
	String title = self.def.short_title.len ? self.def.short_title : self.def.title;
	return string::tformat("%s (%s)", title, STORE_NAMES[self.store.ordinal]);
}

<*
 Whether the game is really there. A game found by detection needs its exe:
 uninstalling leaves the Data folder behind when it holds files the game
 didn't install (Creation Club content, mods), and such a leftover is not a
 game to list. A game added by hand is the folder the user chose, exe or not.
*>
fn bool DetectedGame.installed(&self) => self.exe_path.len > 0 || self.store == MANUAL;

fn void DetectedGame.free(&self)
{
	free(self.install_dir.ptr);
	free(self.data_dir.ptr);
	if (self.exe_path.len) free(self.exe_path.ptr);
	foreach (a : self.archives)
	{
		free(a.name.ptr);
		free(a.path.ptr);
	}
	self.archives.free();
}

<* Every installed game, with the archives of its Data folder. *>
fn List{DetectedGame} detect_all(Allocator allocator)
{
	List{DetectedGame} found;
	found.init(allocator);
	@pool()
	{
		List{String} libraries = steam_libraries();
		List{String} gog = gog_folders();
		foreach (def : GAMES)
		{
			List{String} dirs;
			dirs.tinit();
			locate_all(def, libraries, gog, &dirs);
			// installs of one game in a steady order: Steam, GOG, then the others
			sz first = found.len();
			foreach (dir : dirs)
			{
				DetectedGame? g = open_install(allocator, def.id, dir, store_of(dir));
				if (catch g) continue;
				if (!g.installed())
				{
					g.free();
					continue;
				}
				sz at = found.len();
				while (at > first && found[at - 1].store.ordinal > g.store.ordinal) at--;
				found.insert_at(at, g);
			}
		}
	};
	mark_shared(&found);
	return found;
}

<*
 The game in `dir` (its install folder), with the archives of its Data folder.
 Fails when the Data folder holds no archive.
*>
fn DetectedGame? open_install(Allocator allocator, GameId id, String dir, Store store)
{
	GameDef def = def_of(id);
	@pool()
	{
		// Linux: "data" or "DATA" is the game's Data folder too
		String data = platform::find_nocase(tmem, dir, def.data_dir) ?? formats::path_join(tmem, dir, def.data_dir);
		return open_dirs(allocator, def, dir, data, store);
	};
}

<*
 The game in a folder the user picked: its install folder (it holds the
 Data folder), else the folder of the archives itself (the Data folder,
 whatever it is called), whose parent is taken as the install folder.
*>
fn DetectedGame? open_folder(Allocator allocator, GameId id, String folder, Store store)
{
	DetectedGame? g = open_install(allocator, id, folder, store);
	if (try g) return g;
	String parent = parent_dir(folder);
	return open_dirs(allocator, def_of(id), parent.len ? parent : folder, folder, store);
}

fn DetectedGame? open_dirs(Allocator allocator, GameDef def, String dir, String data, Store store) @private
{
	@pool()
	{
		if (!file::is_dir(data)) return io::FILE_NOT_FOUND~;
		List{ArchiveRef} archives;
		archives.init(allocator);
		list_archives(allocator, data, &archives);
		if (!archives.len())
		{
			archives.free();
			return io::FILE_NOT_FOUND~;
		}
		DetectedGame g = { .def = def, .store = store, .install_dir = dir.copy(allocator), .data_dir = data.copy(allocator), .archives = archives };
		String? exe = platform::find_nocase(tmem, dir, def.exe);
		if (try exe && file::is_file(exe)) g.exe_path = exe.copy(allocator);
		return g;
	};
}

<* Flags the games listed more than once, so their titles name the store. *>
fn void mark_shared(List{DetectedGame}* games)
{
	foreach (&g : *games)
	{
		g.shared = false;
		foreach (&o : *games)
		{
			if (o != g && o.def.id == g.def.id) g.shared = true;
		}
	}
}

<* Is the game whose archives are in `data_dir` already in the list? *>
fn bool is_listed(List{DetectedGame}* games, String data_dir)
{
	@pool()
	{
		String key = folder_key(data_dir);
		foreach (&g : *games)
		{
			if (folder_key(g.data_dir) == key) return true;
		}
	};
	return false;
}

<* A folder in a form that compares equal however it was spelt (tmem): lower case, \, no trailing separator. *>
fn String folder_key(String dir)
{
	String n = formats::normalize_path(tmem, dir);
	while (n.len > 0 && n[^1] == '\\') n = n[:n.len - 1];
	return n;
}

<*
 The store of an install, from the folder itself: GOG installs carry
 goggame-<id>.* files (goggame-<id>.info.download while Galaxy is still
 installing) or sit in GOG's own folders; Steam ones sit in a steamapps folder.
*>
fn Store store_of(String dir)
{
	@pool()
	{
		Path? where = path::tnew(dir);
		PathList? entries = path::ls(tmem, where, no_dirs: true);
		if (try entries)
		{
			foreach (p : entries)
			{
				if (p.basename().to_lower_tcopy().starts_with("goggame-")) return GOG;
			}
		}
		String key = folder_key(dir);
		if (key.contains("\\steamapps\\")) return STEAM;
		if (key.contains("\\gog galaxy\\games\\") || key.contains("\\gog games\\")) return GOG;
	};
	return OTHER;
}

<* The .bsa / .ba2 files directly inside a folder, sorted by name. *>
fn void list_archives(Allocator allocator, String dir, List{ArchiveRef}* out)
{
	@pool()
	{
		Path? where = path::tnew(dir);
		if (catch where) return;
		PathList? entries = path::ls(tmem, where, no_dirs: true);
		if (catch entries) return;
		foreach (p : entries)
		{
			String name = p.basename();
			String lower = name.to_lower_tcopy();
			if (!lower.ends_with(".bsa") && !lower.ends_with(".ba2")) continue;
			String full = formats::path_join(allocator, dir, name);
			out.push({ name.copy(allocator), full, file::get_size(full) ?? 0 });
		}
		quicksort(out.array_view(), fn int(ArchiveRef a, ArchiveRef b) => compare_names(a.name, b.name));
	};
}

fn int compare_names(String a, String b)
{
	sz n = a.len < b.len ? a.len : b.len;
	for (sz i = 0; i < n; i++)
	{
		char x = a[i] >= 'A' && a[i] <= 'Z' ? a[i] + 32 : a[i];
		char y = b[i] >= 'A' && b[i] <= 'Z' ? b[i] + 32 : b[i];
		if (x != y) return x < y ? -1 : 1;
	}
	return a.len < b.len ? -1 : (a.len > b.len ? 1 : 0);
}

<* Every folder `def` may be installed in (tmem), without repeats. *>
fn void locate_all(GameDef def, List{String} libraries, List{String} gog, List{String}* out) @private
{
	$if env::WIN32:
		if (def.registry.len)
		{
			String? reg = registry_install_path(def.registry);
			if (try reg && file::is_dir(reg)) add_unique(out, reg);
		}
		foreach (id : def.gog_ids)
		{
			if (!id.len) continue;
			String? reg = gog_install_path(id);
			if (try reg && file::is_dir(reg)) add_unique(out, reg);
		}
	$endif
	foreach (lib : libraries)
	{
		foreach (d : def.steam_dirs)
		{
			if (!d.len) continue;
			String candidate = formats::path_join(tmem, lib, string::tformat("steamapps/common/%s", d));
			if (file::is_dir(candidate)) add_unique(out, candidate);
		}
	}
	// GOG names its folders after the edition ("Fallout 4 GOTY"): the exe tells
	foreach (dir : gog)
	{
		if (has_file(dir, def.exe)) add_unique(out, dir);
	}
	foreach (root : default_roots())
	{
		foreach (d : def.steam_dirs)
		{
			if (!d.len) continue;
			String candidate = formats::path_join(tmem, root, d);
			if (file::is_dir(candidate)) add_unique(out, candidate);
		}
	}
}

fn bool has_file(String dir, String name) @private
{
	@pool()
	{
		String? p = platform::find_nocase(tmem, dir, name);
		if (catch p) return false;
		return file::is_file(p);
	};
}

<* The folders GOG installs games into (GOG Galaxy's and the offline installers' defaults). *>
fn List{String} gog_roots() @private
{
	List{String} roots;
	roots.tinit();
	$if env::WIN32:
		String? galaxy = registry_value("SOFTWARE\\WOW6432Node\\GOG.com\\GalaxyClient\\paths", "client", true);
		if (try galaxy) roots.push(formats::path_join(tmem, galaxy, "Games"));
		String[*] fixed = {
			"C:/GOG Games", "D:/GOG Games", "E:/GOG Games",
			"C:/Program Files (x86)/GOG Galaxy/Games", "C:/Program Files/GOG Galaxy/Games",
		};
		roots.push_all(&fixed);
	$else
		String home = env::tget_var("HOME") ?? "/";
		roots.push(string::tformat("%s/GOG Games", home));
		roots.push(string::tformat("%s/Games/Heroic", home));   // Heroic's default
		roots.push(string::tformat("%s/Games", home));          // Lutris' default (one folder per game)
		// GOG Galaxy or a GOG installer run in Wine
		foreach (c : wine_prefixes())
		{
			roots.push(formats::path_join(tmem, c, "GOG Games"));
			roots.push(formats::path_join(tmem, c, "Program Files (x86)/GOG Galaxy/Games"));
			roots.push(formats::path_join(tmem, c, "Program Files/GOG Galaxy/Games"));
		}
	$endif
	return roots;
}

<* The game folders inside the GOG folders (tmem). *>
fn List{String} gog_folders() @private
{
	List{String} dirs;
	dirs.tinit();
	foreach (root : gog_roots()) add_subfolders(root, &dirs);
	$if !env::WIN32:
		launcher_installs(&dirs);
	$endif
	return dirs;
}

<* Adds the folders directly inside `root` (tmem). *>
fn void add_subfolders(String root, List{String}* out)
{
	if (!file::is_dir(root)) return;
	Path? where = path::tnew(root);
	if (catch where) return;
	PathList? entries = path::ls(tmem, where);
	if (catch entries) return;
	foreach (p : entries)
	{
		String name = p.basename();
		if (name == "." || name == "..") continue;
		String full = formats::path_join(tmem, root, name);
		if (file::is_dir(full)) add_unique(out, full);
	}
}

fn List{String} default_roots() @private
{
	List{String} roots;
	roots.tinit();
	$if env::WIN32:
		String[*] fixed = {
			"C:/Program Files (x86)/Bethesda.net Launcher/games", "C:/XboxGames", "C:/Games", "D:/Games",
		};
		roots.push_all(&fixed);
	$else
		String home = env::tget_var("HOME") ?? "/";
		roots.push(string::tformat("%s/Games", home));
		foreach (c : wine_prefixes())
		{
			roots.push(formats::path_join(tmem, c, "Program Files (x86)/Bethesda.net Launcher/games"));
			roots.push(formats::path_join(tmem, c, "Games"));
		}
	$endif
	return roots;
}

<* The registry key (under HKLM) GOG Galaxy and the GOG offline installers write for a product; its `path` is the install folder (tmem). *>
fn String gog_registry_key(String product_id) => string::tformat("SOFTWARE\\WOW6432Node\\GOG.com\\Games\\%s", product_id);

// ---------------------------------------------------------------- telling a folder's game

<* The parent of a folder ("" at a root), in tmem when it trims a trailing separator. *>
fn String parent_dir(String dir)
{
	while (dir.len > 1 && (dir[^1] == '/' || dir[^1] == '\\')) dir = dir[:dir.len - 1];
	for (sz i = dir.len; i > 0; i--)
	{
		if (dir[i - 1] == '/' || dir[i - 1] == '\\') return i == 1 ? dir[:1] : dir[:i - 1];
	}
	return "";
}

<*
 The install folder of `def` that `folder` stands for: the folder itself
 when it holds the game's Data folder, else (the user picked the Data
 folder) its parent.
*>
fn String install_dir_of(GameDef def, String folder)
{
	@pool()
	{
		String? data = platform::find_nocase(tmem, folder, def.data_dir);
		if (try data && file::is_dir(data)) return folder;
	};
	String parent = parent_dir(folder);
	return parent.len ? parent : folder;
}

<*
 Which game is in `folder`, the install folder or its Data folder: by the
 game's executable, else by an archive only that game has. Fails when
 neither tells.
*>
fn GameId? identify_folder(String folder)
{
	String parent = parent_dir(folder);
	foreach (def : GAMES)
	{
		if (has_file(folder, def.exe)) return def.id;
	}
	foreach (def : GAMES)
	{
		if (parent.len && has_file(parent, def.exe)) return def.id;
	}
	foreach (def : GAMES)
	{
		@pool()
		{
			if (has_file(folder, def.marker) || has_file(folder, string::tformat("%s/%s", def.data_dir, def.marker))) return def.id;
		};
	}
	return io::FILE_NOT_FOUND~;
}

// ---------------------------------------------------------------- the saved game list

<* A game of the list as settings.toml keeps it. *>
struct SavedGame
{
	GameId id;
	Store store;
	String dir;    // its Data folder (or, written by hand, its install folder)
}

<* Where BAM keeps its settings (created on demand): %LOCALAPPDATA%\BethesdaArchiveManager and the like. *>
fn String settings_dir(Allocator allocator)
{
	String dir;
	@pool()
	{
		$switch:
			$case env::WIN32:
				dir = formats::path_join(allocator, env::tget_var("LOCALAPPDATA") ?? ".", "BethesdaArchiveManager");
			$case env::DARWIN:
				dir = formats::path_join(allocator, env::tget_var("HOME") ?? ".", "Library/Application Support/BethesdaArchiveManager");
			$default:
				String base = env::tget_var("XDG_CONFIG_HOME") ?? string::tformat("%s/.config", env::tget_var("HOME") ?? ".");
				dir = formats::path_join(allocator, base, "bethesda-archive-manager");
		$endswitch
	};
	(void)path::mkdir(dir, true);
	return dir;
}

<* Opens the games of the saved list that are not listed yet; those whose folder is gone or empty, or (found by detection) whose exe is gone, are skipped. *>
fn void open_saved_games(Allocator allocator, List{DetectedGame}* games, SavedGame[] saved)
{
	foreach (m : saved)
	{
		DetectedGame? g = open_folder(allocator, m.id, m.dir, m.store);
		if (catch g) continue;
		if (!g.installed() || is_listed(games, g.data_dir))
		{
			g.free();
			continue;
		}
		insert_game(games, g);
	}
	mark_shared(games);
}

<* Moves the games of `found` (from detect_all) that are not listed yet into `games`; frees the rest. Returns how many were added. *>
fn int merge_games(List{DetectedGame}* games, List{DetectedGame}* found)
{
	int added;
	foreach (&g : *found)
	{
		if (is_listed(games, g.data_dir))
		{
			g.free();
			continue;
		}
		insert_game(games, *g);
		added++;
	}
	found.free();
	mark_shared(games);
	return added;
}

<* Puts a game after the others of its kind, so installs of one game sit together; returns its index. *>
fn sz insert_game(List{DetectedGame}* games, DetectedGame g)
{
	sz at = games.len();
	foreach (i, &o : *games)
	{
		if (o.def.id.ordinal > g.def.id.ordinal)
		{
			at = i;
			break;
		}
	}
	games.insert_at(at, g);
	return at;
}

<* Every Steam library folder (the main install included). *>
fn List{String} steam_libraries() @private
{
	List{String} libs;
	libs.tinit();
	List{String} roots;
	roots.tinit();
	$if env::WIN32:
		String? hklm = registry_value("SOFTWARE\\WOW6432Node\\Valve\\Steam", "InstallPath", true);
		if (try hklm) roots.push(hklm);
		String? hkcu = registry_value("Software\\Valve\\Steam", "SteamPath", false);
		if (try hkcu) roots.push(hkcu);
		roots.push("C:/Program Files (x86)/Steam");
		roots.push("C:/Program Files/Steam");
	$else
		String home = env::tget_var("HOME") ?? "/";
		$if env::DARWIN:
			roots.push(string::tformat("%s/Library/Application Support/Steam", home));
		$else
			roots.push(string::tformat("%s/.steam/steam", home));
			roots.push(string::tformat("%s/.local/share/Steam", home));
			roots.push(string::tformat("%s/.var/app/com.valvesoftware.Steam/.local/share/Steam", home));   // Flatpak
			roots.push(string::tformat("%s/snap/steam/common/.local/share/Steam", home));                   // Snap
		$endif
		// Windows Steam installed in a Wine prefix (CrossOver, Lutris…)
		foreach (c : wine_prefixes(false))
		{
			roots.push(formats::path_join(tmem, c, "Program Files (x86)/Steam"));
		}
	$endif
	foreach (root : roots)
	{
		if (!file::is_dir(root)) continue;
		add_unique(&libs, root);
		String vdf = formats::path_join(tmem, root, "steamapps/libraryfolders.vdf");
		char[]? text = file::load_temp(vdf);
		if (catch text) continue;
		foreach (line : ((String)text).tsplit("\n"))
		{
			String t = line.trim();
			if (!t.starts_with("\"path\"")) continue;
			String rest = t[6..].trim();
			if (rest.len < 2) continue;
			String value = rest[1:rest.len - 2].treplace("\\\\", "\\");
			if (file::is_dir(value)) add_unique(&libs, value);
		}
	}
	return libs;
}

fn void add_unique(List{String}* list, String value) @private
{
	String norm = folder_key(value);
	foreach (s : *list)
	{
		if (folder_key(s) == norm) return;
	}
	list.push(value);
}

module bam::core::detection @feat(WIN32);
import std::io, std::os::win32;

fn String? registry_value(String key, String value, bool machine) @private
{
	char[1024] buf;
	Win32_DWORD size = (Win32_DWORD)buf.len;
	Win32_HKEY root = machine ? win32::HKEY_LOCAL_MACHINE : win32::HKEY_CURRENT_USER;
	Win32_LSTATUS status = win32::regGetValueA(root, (Win32_LPCSTR)key.zstr_tcopy(), (Win32_LPCSTR)value.zstr_tcopy(), win32::RRF_RT_REG_SZ, null, &buf, &size);
	if (status != 0 || size <= 1) return io::FILE_NOT_FOUND~;
	return ((ZString)&buf).tcopy();
}

fn String? registry_install_path(String game) @private
{
	String key = string::tformat("SOFTWARE\\WOW6432Node\\Bethesda Softworks\\%s", game);
	return registry_value(key, "Installed Path", true);
}

<* The folder GOG Galaxy or a GOG offline installer put a game in, by its product id. *>
fn String? gog_install_path(String product_id) @private
{
	return registry_value(gog_registry_key(product_id), "path", true);
}

<* Windows "Apps use light theme" setting; true when the user picked dark mode. *>
fn bool? system_prefers_dark()
{
	uint value;
	Win32_DWORD size = 4;
	Win32_LSTATUS status = win32::regGetValueA(win32::HKEY_CURRENT_USER,
		"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", "AppsUseLightTheme",
		win32::RRF_RT_REG_DWORD, null, &value, &size);
	if (status != 0) return io::FILE_NOT_FOUND~;
	return value == 0;
}

module bam::core::detection @feat(!WIN32);
import std::io, std::os::process, std::os::env;

<* macOS: AppleInterfaceStyle; Linux: GTK theme name / color-scheme. *>
fn bool? system_prefers_dark()
{
	@pool()
	{
		char[512] buf;
		$if env::DARWIN:
			String? out = process::run_capture_stdout(&buf, { "defaults", "read", "-g", "AppleInterfaceStyle" });
			if (try out) return out.contains("Dark");
			return false;
		$else
			String? out = process::run_capture_stdout(&buf, { "gsettings", "get", "org.gnome.desktop.interface", "color-scheme" });
			if (try out) return out.contains("dark");
			String? gtk = env::tget_var("GTK_THEME");
			if (try gtk) return gtk.to_lower_tcopy().contains("dark");
			return io::FILE_NOT_FOUND~;
		$endif
	};
}

// ---------------------------------------------------------------- Linux / macOS: Wine, Heroic, Lutris

module bam::core::detection;
import std::collections::list;

<*
 The string values of `"key": "..."` anywhere in a JSON text (tmem), escapes
 undone. Enough for Heroic's and Legendary's installed.json, which hold one
 "install_path" per game, without parsing (and rejecting) the whole file.
*>
fn List{String} json_string_values(String text, String key)
{
	List{String} out;
	out.tinit();
	String quoted = string::tformat("\"%s\"", key);
	sz from = 0;
	while (from < text.len)
	{
		sz? at = text[from..].index_of(quoted);
		if (catch at) break;
		sz i = from + at + quoted.len;
		from = i;
		while (i < text.len && (text[i] == ' ' || text[i] == '\t' || text[i] == '\r' || text[i] == '\n')) i++;
		if (i >= text.len || text[i] != ':') continue;
		i++;
		while (i < text.len && (text[i] == ' ' || text[i] == '\t' || text[i] == '\r' || text[i] == '\n')) i++;
		if (i >= text.len || text[i] != '"') continue;
		i++;
		DString v;
		v.tinit();
		while (i < text.len && text[i] != '"')
		{
			char c = text[i++];
			if (c == '\\' && i < text.len)
			{
				char e = text[i++];
				switch (e)
				{
					case 'n': v.append_char('\n');
					case 't': v.append_char('\t');
					default: v.append_char(e);   // \\ \/ \"
				}
				continue;
			}
			v.append_char(c);
		}
		from = i;
		out.push(v.str_view());
	}
	return out;
}

<*
 The values of `key:` lines in a YAML text (tmem), quotes taken off: enough
 for the `exe:` and `prefix:` of Lutris' game files.
*>
fn List{String} yaml_values(String text, String key)
{
	List{String} out;
	out.tinit();
	String prefix = string::tformat("%s:", key);
	foreach (line : text.tsplit("\n"))
	{
		String t = line.trim();
		if (!t.starts_with(prefix)) continue;
		String v = t[prefix.len..].trim();
		if (v.len >= 2 && (v[0] == '"' || v[0] == '\'') && v[^1] == v[0]) v = v[1:v.len - 2];
		if (v.len) out.push(v);
	}
	return out;
}

module bam::core::detection @feat(!WIN32);
import std::io, std::io::file, std::io::path, std::collections::list, std::os::env;
import bam::formats;

<*
 The drive_c folders of the Wine prefixes worth a look (tmem): ~/.wine,
 $WINEPREFIX, Lutris' (one per game in ~/Games, or named in its game files),
 Heroic's, Bottles', CrossOver's and Whisky's bottles and, `with_proton`,
 Proton's (steamapps/compatdata/<id>/pfx, for games added to Steam by hand).
*>
fn List{String} wine_prefixes(bool with_proton = true) @private
{
	List{String} out;
	out.tinit();
	String home = env::tget_var("HOME") ?? "/";
	add_prefix(&out, formats::path_join(tmem, home, ".wine"));
	String? wine_prefix = env::tget_var("WINEPREFIX");
	if (try wine_prefix && wine_prefix.len) add_prefix(&out, wine_prefix);
	// folders whose subfolders are prefixes
	List{String} parents;
	parents.tinit();
	parents.push(formats::path_join(tmem, home, "Games"));
	parents.push(formats::path_join(tmem, home, "Games/Heroic/Prefixes"));
	parents.push(formats::path_join(tmem, home, "Games/Heroic/Prefixes/default"));
	$if env::DARWIN:
		parents.push(formats::path_join(tmem, home, "Library/Application Support/CrossOver/Bottles"));
		parents.push(formats::path_join(tmem, home, "Library/Containers/com.isaacmarovitz.Whisky/Bottles"));
	$else
		parents.push(formats::path_join(tmem, home, ".cxoffice"));   // CrossOver
		parents.push(formats::path_join(tmem, home, ".local/share/bottles/bottles"));
		parents.push(formats::path_join(tmem, home, ".var/app/com.usebottles.bottles/data/bottles/bottles"));
	$endif
	foreach (parent : parents)
	{
		List{String} subs;
		subs.tinit();
		add_subfolders(parent, &subs);
		foreach (s : subs) add_prefix(&out, s);
	}
	foreach (p : lutris_values("prefix")) add_prefix(&out, p);
	if (with_proton)
	{
		foreach (lib : steam_libraries())
		{
			List{String} subs;
			subs.tinit();
			add_subfolders(formats::path_join(tmem, lib, "steamapps/compatdata"), &subs);
			foreach (s : subs) add_prefix(&out, formats::path_join(tmem, s, "pfx"));
		}
	}
	return out;
}

fn void add_prefix(List{String}* out, String prefix) @private
{
	String c = formats::path_join(tmem, prefix, "drive_c");
	if (file::is_dir(c)) add_unique(out, c);
}

<* The install folders Heroic (GOG; Epic through Legendary) and Lutris recorded, added to `dirs` (tmem). *>
fn void launcher_installs(List{String}* dirs) @private
{
	String home = env::tget_var("HOME") ?? "/";
	String[*] heroic = {
		".config/heroic/gog_store/installed.json",
		".var/app/com.heroicgameslauncher.hgl/config/heroic/gog_store/installed.json",
		"Library/Application Support/heroic/gog_store/installed.json",
		".config/legendary/installed.json",
		".config/heroic/legendaryConfig/legendary/installed.json",
		".var/app/com.heroicgameslauncher.hgl/config/heroic/legendaryConfig/legendary/installed.json",
		"Library/Application Support/heroic/legendaryConfig/legendary/installed.json",
	};
	foreach (rel : heroic)
	{
		char[]? text = file::load_temp(formats::path_join(tmem, home, rel));
		if (catch text) continue;
		foreach (v : json_string_values((String)text, "install_path"))
		{
			if (file::is_dir(v)) add_unique(dirs, v);
		}
	}
	foreach (exe : lutris_values("exe"))
	{
		if (!exe.starts_with("/")) continue;   // relative to a working folder we don't know
		String dir = parent_dir(exe);
		if (dir.len && file::is_dir(dir)) add_unique(dirs, dir);
	}
}

<* The values of `key:` in Lutris' game files (tmem). *>
fn List{String} lutris_values(String key) @private
{
	List{String} out;
	out.tinit();
	String home = env::tget_var("HOME") ?? "/";
	String[*] folders = {
		".config/lutris/games",
		".local/share/lutris/games",
		".var/app/net.lutris.Lutris/config/lutris/games",
		".var/app/net.lutris.Lutris/data/lutris/games",
	};
	foreach (rel : folders)
	{
		String dir = formats::path_join(tmem, home, rel);
		if (!file::is_dir(dir)) continue;
		Path? where = path::tnew(dir);
		if (catch where) continue;
		PathList? entries = path::ls(tmem, where, no_dirs: true);
		if (catch entries) continue;
		foreach (p : entries)
		{
			if (!p.basename().ends_with(".yml")) continue;
			char[]? text = file::load_temp(formats::path_join(tmem, dir, p.basename()));
			if (catch text) continue;
			out.push_all(yaml_values((String)text, key).array_view());
		}
	}
	return out;
}
