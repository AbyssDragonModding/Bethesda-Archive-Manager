<*
 The user's settings: settings.toml beside the exe (folder), so a copy of
 BAM in another folder has its own; the launcher's updates never replace it
 (update.c3). It holds the theme and the game list: the games
 found by detection (the first start, or Auto Detect) and those added with
 + Add Game. A game the user removes leaves the list, so it stays out until
 it is added again or Auto Detect finds it. BAM looks for games by itself
 only when there is no settings.toml yet, or when the user sets auto_detect.

   theme = "system"                  # or "dark", "light"
   auto_detect = false               # true: look for installed games at every start
   [[games]]
   game = "SKYRIM_SE"
   store = "steam"                   # "steam", "gog", "other" or "added"
   folder = 'D:\Games\Skyrim Special Edition\Data'

 An entry whose folder can't be opened (a drive not plugged in) stays in the
 file but isn't shown, so it comes back with the drive.

 BAM writes the whole file each time something changes. The reader takes
 the part of TOML that file uses (comments, basic and literal strings,
 true / false, [[games]] tables) and skips anything else, so a file edited
 by hand never stops BAM from starting: a broken line or an unknown game is
 left out. Folders are written as literal strings ('…') so Windows paths
 need no doubled backslashes.
*>
module bam::core::settings;
import std::io, std::io::file, std::collections::list, std::os::env;
import bam::core::detection, bam::formats, bam::platform;

const String FILE_NAME = "settings.toml";

enum ThemeMode : char
{
	SYSTEM,   // follow the system's dark / light mode
	DARK,
	LIGHT,
}

const String[ThemeMode::len] THEME_NAMES = { "system", "dark", "light" };
const String[Store::len] STORE_KEYS = { "steam", "gog", "other", "added" };

fn String ThemeMode.name(self) => THEME_NAMES[self.ordinal];

struct UserSettings
{
	ThemeMode theme;
	bool auto_detect;         // look for installed games at every start (off: the saved list only)
	bool exists;              // read from a settings.toml (false: the first start)
	List{SavedGame} games;    // the game list (folders owned)
}

faultdef NOT_A_STRING;

enum Section : char @private
{
	TOP,
	GAMES,
	OTHER,
}

struct Entry @private
{
	Section section;
	bool has_game;
	GameId game;
	Store store;
	String folder;   // tmem
}

fn void UserSettings.init(&self, Allocator allocator)
{
	*self = {};
	self.games.init(allocator);
}

fn void UserSettings.free(&self)
{
	Allocator a = self.games.allocator;
	if (a)
	{
		foreach (g : self.games) alloc::free(a, g.dir.ptr);
	}
	self.games.free();
}

fn void UserSettings.finish_entry(&self, Entry* e) @private
{
	if (e.section != GAMES || !e.folder.len || !e.has_game) return;
	self.add_game(e.game, e.store, e.folder);
}

<* Reads settings.toml text; what it doesn't understand is skipped. *>
fn UserSettings parse(Allocator allocator, String text)
{
	UserSettings s;
	s.init(allocator);
	@pool()
	{
		Entry e;
		foreach (raw : text.tsplit("\n"))
		{
			String line = raw.trim();
			if (!line.len || line[0] == '#') continue;
			if (line[0] == '[')
			{
				s.finish_entry(&e);
				e = { .store = MANUAL };
				String name = line.trim("[] \t");
				e.section = line.starts_with("[[") && name == "games" ? GAMES : OTHER;
				continue;
			}
			sz? eq = line.index_of_char('=');
			if (catch eq) continue;
			String key = line[:eq].trim();
			String raw_value = line[eq + 1..].trim();
			if (e.section == TOP && key == "auto_detect")
			{
				s.auto_detect = raw_value.starts_with("true");
				continue;
			}
			String? value = string_value(raw_value);
			if (catch value) continue;
			switch (e.section)
			{
				case TOP:
					if (key != "theme") break;
					String want = value.to_lower_tcopy();
					foreach (i, name : THEME_NAMES)
					{
						if (name == want) s.theme = ThemeMode::from_ordinal(i);
					}
				case GAMES:
					switch (key)
					{
						case "folder":
							e.folder = value;
						case "store":
							String want = value.to_lower_tcopy();
							foreach (i, name : STORE_KEYS)
							{
								if (name == want) e.store = Store::from_ordinal(i);
							}
						case "game":
							foreach (def : detection::GAMES)
							{
								if (string::tformat("%s", def.id) != value) continue;
								e.game = def.id;
								e.has_game = true;
							}
					}
				case OTHER:
					break;
			}
		}
		s.finish_entry(&e);
	};
	return s;
}

fn int hex_digit(char c) @private
{
	switch
	{
		case c >= '0' && c <= '9': return c - '0';
		case c >= 'a' && c <= 'f': return c - 'a' + 10;
		case c >= 'A' && c <= 'F': return c - 'A' + 10;
		default: return -1;
	}
}

<* A TOML string value (`"basic"` or `'literal'`), followed by nothing but an optional comment (tmem). *>
fn String? string_value(String v)
{
	if (v.len < 2 || (v[0] != '"' && v[0] != '\'')) return NOT_A_STRING~;
	char quote = v[0];
	DString out;
	out.init(tmem);
	sz i = 1;
	while (i < v.len && v[i] != quote)
	{
		char c = v[i++];
		if (quote == '\'' || c != '\\')
		{
			out.append_char(c);
			continue;
		}
		if (i >= v.len) return NOT_A_STRING~;
		char esc = v[i++];
		switch (esc)
		{
			case 'b': out.append_char(8);
			case 't': out.append_char('\t');
			case 'n': out.append_char('\n');
			case 'f': out.append_char(12);
			case 'r': out.append_char('\r');
			case '"': out.append_char('"');
			case '\\': out.append_char('\\');
			case 'u':
			case 'U':
				int digits = esc == 'u' ? 4 : 8;
				if (i + digits > v.len) return NOT_A_STRING~;
				uint cp;
				for (int k = 0; k < digits; k++)
				{
					int d = hex_digit(v[i++]);
					if (d < 0) return NOT_A_STRING~;
					cp = cp * 16 + (uint)d;
				}
				if (cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) return NOT_A_STRING~;
				out.append_char32((Char32)cp);
			default:
				return NOT_A_STRING~;
		}
	}
	if (i >= v.len) return NOT_A_STRING~;   // no closing quote
	String rest = v[i + 1..].trim();
	if (rest.len && rest[0] != '#') return NOT_A_STRING~;
	return out.str_view();
}

<* `s` as a TOML string: literal ('…') when it can be, so backslashes stay single. *>
fn void append_string(DString* out, String s) @private
{
	bool literal = true;
	foreach (c : s)
	{
		if (c == '\'' || c < 0x20 || c == 0x7F) literal = false;
	}
	if (literal)
	{
		out.appendf("'%s'", s);
		return;
	}
	out.append_char('"');
	foreach (c : s)
	{
		switch
		{
			case c == '"': out.append("\\\"");
			case c == '\\': out.append("\\\\");
			case c == '\n': out.append("\\n");
			case c == '\t': out.append("\\t");
			case c == '\r': out.append("\\r");
			case c < 0x20 || c == 0x7F: out.appendf("\\u%04X", (uint)c);
			default: out.append_char(c);
		}
	}
	out.append_char('"');
}

fn String UserSettings.format(&self, Allocator allocator)
{
	DString s;
	s.init(tmem);
	s.append("# Bethesda Archive Manager settings. BAM rewrites this file when a setting\n");
	s.append("# changes, so edit it while BAM is closed.\n\n");
	s.append("# \"system\" follows the system's dark or light mode; \"dark\" or \"light\" keeps one.\n");
	s.appendf("theme = \"%s\"\n", self.theme.name());
	s.append("\n# true: look for installed games at every start and add those missing from the\n");
	s.append("# list, as the Auto Detect button does. false: open the list below as it is.\n");
	s.appendf("auto_detect = %s\n", self.auto_detect ? "true" : "false");
	s.append("\n# The games on the left: which game, where it came from (\"steam\", \"gog\",\n");
	s.append("# \"other\", or \"added\" with + Add Game) and its Data folder. A game removed\n");
	s.append("# from the list is taken out of here.\n");
	foreach (g : self.games)
	{
		s.appendf("[[games]]\ngame = \"%s\"\nstore = \"%s\"\nfolder = ", g.id, STORE_KEYS[g.store.ordinal]);
		append_string(&s, g.dir);
		s.append("\n");
	}
	return s.copy_str(allocator);
}

<*
 Where settings.toml is kept: beside the exe (`exe`: its full path), so a copy of BAM
 carries its settings; the settings folder when the exe's path isn't known or (Linux)
 its folder can't be written to. macOS: always the settings folder
 (~/Library/Application Support): the exe is inside the app, which macOS may run from
 a read-only copy (App Translocation) and which is replaced whole by a new download.
*>
fn String folder(Allocator allocator, String exe)
{
	$if env::DARWIN:
		return detection::settings_dir(allocator);
	$else
		String dir = detection::parent_dir(exe);
		if (!dir.len || !platform::is_writable_dir(dir)) return detection::settings_dir(allocator);
		return dir.copy(allocator);
	$endif
}

<* settings.toml in `dir`; the defaults when there is none. *>
fn UserSettings load(Allocator allocator, String dir)
{
	@pool()
	{
		char[]? data = file::load_temp(formats::path_join(tmem, dir, FILE_NAME));
		if (catch data) return parse(allocator, "");
		UserSettings s = parse(allocator, (String)data);
		s.exists = true;
		return s;
	};
}

fn void? UserSettings.save(&self, String dir)
{
	@pool()
	{
		file::save(formats::path_join(tmem, dir, FILE_NAME), self.format(tmem))!;
	};
}

fn bool UserSettings.has_game(&self, String folder)
{
	@pool()
	{
		String key = detection::folder_key(folder);
		foreach (g : self.games)
		{
			if (detection::folder_key(g.dir) == key) return true;
		}
	};
	return false;
}

<* Puts a game on the list (by its Data folder); one listed already is not added twice. *>
fn void UserSettings.add_game(&self, GameId id, Store store, String folder)
{
	if (self.has_game(folder)) return;
	self.games.push({ id, store, folder.copy(self.games.allocator) });
}

<* Takes the games whose folder opens to `data_dir` off the list; true if there was one. *>
fn bool UserSettings.remove_game(&self, String data_dir)
{
	bool found;
	@pool()
	{
		String key = detection::folder_key(data_dir);
		for (sz i = self.games.len(); i > 0; i--)
		{
			SavedGame m = self.games[i - 1];
			// an install folder written by hand opens to its Data folder; a folder that is gone is compared as written
			String opened = detection::folder_key(m.dir);
			if (opened != key)
			{
				DetectedGame? same = detection::open_folder(tmem, m.id, m.dir, m.store);
				if (try same) opened = detection::folder_key(same.data_dir);
			}
			if (opened != key) continue;
			alloc::free(self.games.allocator, m.dir.ptr);
			self.games.remove_at(i - 1);
			found = true;
		}
	};
	return found;
}

<* Puts every game of `games` on the list (those already on it stay as they are). *>
fn void UserSettings.add_games(&self, List{DetectedGame}* games)
{
	foreach (&g : *games) self.add_game(g.def.id, g.store, g.data_dir);
}
