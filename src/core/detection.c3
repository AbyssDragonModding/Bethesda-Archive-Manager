<*
 Automatic game path resolver.

 Looks for each supported game in, in order:
   1. the registry keys the installers write (Windows)
   2. every Steam library (libraryfolders.vdf) — Windows, Linux (+ Flatpak), macOS
   3. common default folders (GOG, Bethesda.net, Xbox)
 Games that are not found are left out, so the UI only shows installed games.
*>
module bam::core::detection;
import std::io, std::io::file, std::io::path, std::sort, std::collections::list, std::os::env;
import bam::formats;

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
}

const GameDef[*] GAMES = {
	{ MORROWIND, "Morrowind", "MW", "Morrowind", { "Morrowind", "", "" }, "Data Files", { 0.55f, 0.42f, 0.25f }, MORROWIND, "Morrowind.exe" },
	{ OBLIVION, "Oblivion", "OB", "Oblivion", { "Oblivion", "", "" }, "Data", { 0.35f, 0.55f, 0.30f }, OBLIVION, "Oblivion.exe" },
	{ FALLOUT3, "Fallout 3", "F3", "Fallout3", { "Fallout 3 goty", "Fallout 3", "" }, "Data", { 0.45f, 0.55f, 0.20f }, FALLOUT3_SKYRIM_LE, "Fallout3.exe" },
	{ FALLOUT_NV, "Fallout: New Vegas", "NV", "FalloutNV", { "Fallout New Vegas", "", "" }, "Data", { 0.75f, 0.50f, 0.20f }, FALLOUT3_SKYRIM_LE, "FalloutNV.exe" },
	{ SKYRIM, "Skyrim", "SK", "Skyrim", { "Skyrim", "", "" }, "Data", { 0.40f, 0.48f, 0.60f }, FALLOUT3_SKYRIM_LE, "TESV.exe" },
	{ SKYRIM_SE, "Skyrim Special Edition", "SE", "Skyrim Special Edition", { "Skyrim Special Edition", "Skyrim Anniversary Edition", "" }, "Data", { 0.30f, 0.50f, 0.75f }, SKYRIM_SE, "SkyrimSE.exe" },
	{ FALLOUT4, "Fallout 4", "F4", "Fallout4", { "Fallout 4", "", "" }, "Data", { 0.20f, 0.60f, 0.80f }, FO4_GENERAL, "Fallout4.exe" },
	{ FALLOUT76, "Fallout 76", "76", "Fallout76", { "Fallout76", "Fallout 76", "" }, "Data", { 0.85f, 0.65f, 0.15f }, FO4_GENERAL, "Fallout76.exe" },
	{ STARFIELD, "Starfield", "SF", "Starfield", { "Starfield", "", "" }, "Data", { 0.60f, 0.45f, 0.80f }, STARFIELD_GENERAL, "Starfield.exe" },
};

struct ArchiveRef
{
	String name;   // file name
	String path;   // full path
	long size;
}

struct DetectedGame
{
	GameDef def;
	String install_dir;
	String data_dir;
	String exe_path;       // "" when the executable is not there
	List{ArchiveRef} archives;
}

<* Every installed game, with the archives of its Data folder. *>
fn List{DetectedGame} detect_all(Allocator allocator)
{
	List{DetectedGame} found;
	found.init(allocator);
	@pool()
	{
		List{String} libraries = steam_libraries();
		foreach (def : GAMES)
		{
			String? dir = locate(def, libraries);
			if (catch dir) continue;
			String data = formats::path_join(allocator, dir, def.data_dir);
			if (!file::is_dir(data)) continue;
			DetectedGame g = { .def = def, .install_dir = dir.copy(allocator), .data_dir = data };
			String exe = formats::path_join(tmem, dir, def.exe);
			if (file::exists(exe)) g.exe_path = exe.copy(allocator);
			g.archives.init(allocator);
			list_archives(allocator, data, &g.archives);
			if (!g.archives.len()) continue;
			found.push(g);
		}
	};
	return found;
}

<* The .bsa / .ba2 files directly inside a folder, sorted by name. *>
fn void list_archives(Allocator allocator, String dir, List{ArchiveRef}* out)
{
	@pool()
	{
		PathList? entries = path::ls(tmem, path::tnew(dir)!!, no_dirs: true);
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

fn String? locate(GameDef def, List{String} libraries) @private
{
	$if env::WIN32:
		if (def.registry.len)
		{
			String? reg = registry_install_path(def.registry);
			if (try reg && file::is_dir(reg)) return reg;
		}
	$endif
	foreach (lib : libraries)
	{
		foreach (d : def.steam_dirs)
		{
			if (!d.len) continue;
			String candidate = formats::path_join(tmem, lib, string::tformat("steamapps/common/%s", d));
			if (file::is_dir(candidate)) return candidate;
		}
	}
	foreach (root : default_roots())
	{
		foreach (d : def.steam_dirs)
		{
			if (!d.len) continue;
			String candidate = formats::path_join(tmem, root, d);
			if (file::is_dir(candidate)) return candidate;
		}
	}
	return io::FILE_NOT_FOUND~;
}

fn List{String} default_roots() @private
{
	List{String} roots;
	roots.tinit();
	$if env::WIN32:
		String[*] fixed = {
			"C:/GOG Games", "C:/Program Files (x86)/GOG Galaxy/Games", "C:/Program Files (x86)/Bethesda.net Launcher/games",
			"C:/XboxGames", "C:/Games", "D:/Games", "D:/GOG Games",
		};
		roots.push_all(&fixed);
	$else
		String home = env::tget_var("HOME") ?? "/";
		roots.push(string::tformat("%s/Games", home));
		roots.push(string::tformat("%s/GOG Games", home));
	$endif
	return roots;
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
			roots.push(string::tformat("%s/.var/app/com.valvesoftware.Steam/.local/share/Steam", home));
		$endif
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
	String norm = formats::normalize_path(tmem, value);
	foreach (s : *list)
	{
		if (formats::normalize_path(tmem, s) == norm) return;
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
