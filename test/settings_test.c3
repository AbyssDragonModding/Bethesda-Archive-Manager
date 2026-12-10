module bam_settings_tests;
import std::io, std::io::file, std::io::path, std::collections::list, std::os::env;
import bam::core::detection, bam::core::settings, bam::formats;

<* A fresh, empty folder under build/settings_test (heap). *>
fn String test_dir(String name) => @pool()
{
	String dir = string::format(mem, "build/settings_test/%s", name);
	Path p = path::tnew(dir)!!;
	if (path::exists(p)) path::rmtree(p)!!;
	path::mkdir(p, true)!!;
	return dir;
}

fn void touch(String dir, String rel) => @pool()
{
	String full = formats::path_join(tmem, dir, rel);
	String parent = detection::parent_dir(full);
	if (parent.len) path::mkdir(parent, true)!!;
	file::save(full, "x")!!;
}

fn void reads_what_it_understands() @test
{
	String text = `# comment
theme = "Dark"   # a comment after the value
auto_detect = true

[[games]]
game = "SKYRIM_SE"
store = "Steam"
folder = 'D:\Games\Skyrim Special Edition\Data'

[[games]]
game = "NOT_A_GAME"
folder = 'C:\x'

[[games]]
folder = "E:\\Fallout 4"   # the game comes after the folder; no store: added by hand
game = "FALLOUT4"

[[games]]
game = "STARFIELD"

[window]
game = "OBLIVION"
folder = 'C:\not\a\game'

[[games]]
game = "OBLIVION"
store = "gog"
broken line
folder = unquoted
folder = "C:\\GOG Games\\Oblivion\\Data"
[[games]]
game = "OBLIVION"
store = "gog"
folder = "c:\\gog games\\OBLIVION\\data\\"
`;
	UserSettings s = settings::parse(mem, text.treplace("\n", "\r\n"));
	defer s.free();
	assert(s.theme == DARK && s.auto_detect);
	assert(s.games.len() == 3, "the same folder twice is listed once");
	assert(s.games[0].id == SKYRIM_SE && s.games[0].store == STEAM && s.games[0].dir == "D:\\Games\\Skyrim Special Edition\\Data");
	assert(s.games[1].id == FALLOUT4 && s.games[1].store == MANUAL && s.games[1].dir == "E:\\Fallout 4");
	assert(s.games[2].id == OBLIVION && s.games[2].store == GOG && s.games[2].dir == "C:\\GOG Games\\Oblivion\\Data");
	assert(s.has_game("c:/gog games/oblivion/data"));
}

fn void defaults() @test
{
	UserSettings s = settings::parse(mem, "theme = \"purple\"\nthis is not toml at all [[\n");
	defer s.free();
	assert(s.theme == SYSTEM && !s.auto_detect && !s.games.len(), "off unless the user turns it on");
}

fn void strings() @test => @pool()
{
	assert(settings::string_value(`"a\tb\\c\"d\u00e9\U0001F600"`)!! == "a\tb\\c\"d\u00e9\U0001F600");
	assert(settings::string_value(`'C:\Games\'  # literal`)!! == "C:\\Games\\");
	assert(@catch(settings::string_value(`"unterminated`)));
	assert(@catch(settings::string_value(`"bad \q escape"`)));
	assert(@catch(settings::string_value(`"x" trailing`)));
	assert(@catch(settings::string_value(`true`)));
}

fn void written_and_read_back() @test
{
	UserSettings s;
	s.init(mem);
	defer s.free();
	s.theme = LIGHT;
	s.auto_detect = true;
	s.add_game(MORROWIND, GOG, "C:\\GOG Games\\Morrowind\\Data Files");
	s.add_game(OBLIVION, MANUAL, "D:\\Bob's Games\\Oblivion\\Data");   // a quote: written as a basic string
	s.add_game(FALLOUT4, STEAM, "C:\\Steam\\steamapps\\common\\Fallout 4\\Data");
	s.add_game(FALLOUT4, STEAM, "c:/steam/steamapps/common/fallout 4/data");
	assert(s.games.len() == 3);

	String text = s.format(mem);
	defer free(text);
	assert(text.contains("folder = 'C:\\GOG Games\\Morrowind\\Data Files'"), "paths as literal strings");
	UserSettings back = settings::parse(mem, text);
	defer back.free();
	assert(back.theme == LIGHT && back.auto_detect);
	assert(back.games.len() == 3);
	assert(back.games[0].id == MORROWIND && back.games[0].store == GOG && back.games[0].dir == "C:\\GOG Games\\Morrowind\\Data Files");
	assert(back.games[1].id == OBLIVION && back.games[1].store == MANUAL && back.games[1].dir == "D:\\Bob's Games\\Oblivion\\Data");
	assert(back.games[2].id == FALLOUT4 && back.games[2].store == STEAM);
}

fn void saved_in_the_settings_folder() @test
{
	String dir = test_dir("save");
	defer free(dir);
	UserSettings none = settings::load(mem, dir);
	assert(none.theme == SYSTEM && !none.exists && !none.auto_detect && !none.games.len(), "no settings.toml yet: the defaults");
	none.free();

	UserSettings s;
	s.init(mem);
	defer s.free();
	s.theme = DARK;
	s.add_game(FALLOUT76, STEAM, "C:\\Games\\Fallout76\\Data");
	s.save(dir)!!;
	UserSettings back = settings::load(mem, dir);
	defer back.free();
	assert(back.exists && back.theme == DARK && !back.auto_detect && back.games.len() == 1 && back.games[0].id == FALLOUT76);
	String text = back.format(tmem);
	assert(text.contains("auto_detect = false"), "written as off by default");
}

fn void remove_a_game() @test
{
	String dir = test_dir("remove/Skyrim");
	defer free(dir);
	touch(dir, "SkyrimSE.exe");
	touch(dir, "Data/Skyrim - Meshes0.bsa");
	UserSettings s;
	s.init(mem);
	defer s.free();
	s.add_game(SKYRIM_SE, MANUAL, dir);                     // written by hand as its install folder
	s.add_game(FALLOUT3, STEAM, "Z:\\gone\\Fallout 3\\Data");   // a folder no longer there
	@pool()
	{
		// the game is known by its Data folder
		assert(s.remove_game(formats::path_join(tmem, dir, "Data")));
		assert(s.games.len() == 1);
		assert(s.remove_game("z:/gone/fallout 3/data"), "a gone folder is matched as written");
		assert(!s.games.len());
		assert(!s.remove_game("C:\\x"));
	};
}

<* The list as the app keeps it: detection once, then the saved list; a removed game stays out until Auto Detect. *>
fn void the_list_is_saved() @test
{
	String steam = test_dir("list/steamapps/common/Fallout 4");
	defer free(steam);
	touch(steam, "Fallout4.exe");
	touch(steam, "Data/Fallout4 - Meshes.ba2");
	String mw = test_dir("list/Morrowind");
	defer free(mw);
	touch(mw, "Data Files/Morrowind.bsa");

	// "detection" finds Fallout 4; Morrowind was added by hand
	List{DetectedGame} found;
	found.init(mem);
	found.push(detection::open_install(mem, FALLOUT4, steam, STEAM)!!);
	List{DetectedGame} games;
	games.init(mem);
	defer
	{
		foreach (&g : games) g.free();
		games.free();
	}
	assert(detection::merge_games(&games, &found) == 1);
	UserSettings s;
	s.init(mem);
	defer s.free();
	s.add_games(&games);
	DetectedGame added = detection::open_folder(mem, MORROWIND, mw, MANUAL)!!;
	s.add_game(MORROWIND, MANUAL, added.data_dir);
	added.free();
	s.add_game(SKYRIM_SE, STEAM, "build/settings_test/list/gone/Data");   // a drive not plugged in

	// the next start: the saved list, in game order; the gone folder is left out but kept
	foreach (&g : games) g.free();
	games.clear();
	detection::open_saved_games(mem, &games, s.games.array_view());
	assert(games.len() == 2);
	assert(games[0].def.id == MORROWIND && games[0].store == MANUAL);
	assert(games[1].def.id == FALLOUT4 && games[1].store == STEAM && games[1].exe_path.len);
	assert(s.games.len() == 3);

	// Fallout 4 removed: it isn't opened again
	s.remove_game(games[1].data_dir);
	games.get_ref(1).free();
	games.remove_at(1);
	foreach (&g : games) g.free();
	games.clear();
	detection::open_saved_games(mem, &games, s.games.array_view());
	assert(games.len() == 1 && games[0].def.id == MORROWIND);

	// Auto Detect finds it again
	List{DetectedGame} again;
	again.init(mem);
	again.push(detection::open_install(mem, FALLOUT4, steam, STEAM)!!);
	again.push(detection::open_folder(mem, MORROWIND, mw, OTHER)!!);   // listed already: not twice
	assert(detection::merge_games(&games, &again) == 1);
	s.add_games(&games);
	assert(games.len() == 2 && games[0].store == MANUAL && games[1].def.id == FALLOUT4);
	assert(s.games.len() == 3);
}

fn void kept_beside_the_exe() @test => @pool()
{
	$switch:
		$case env::WIN32:
			assert(settings::folder(tmem, "C:/Tools/BAM/Bethesda-Archive-Manager.exe") == "C:/Tools/BAM");
		$case env::DARWIN:
			// inside the app bundle, which may be read-only: Application Support
			assert(settings::folder(tmem, "/Applications/BAM.app/Contents/MacOS/Bethesda-Archive-Manager") == detection::settings_dir(tmem));
		$default:
			(void)path::mkdir("build", true);
			assert(settings::folder(tmem, "build/Bethesda-Archive-Manager") == "build");
			assert(settings::folder(tmem, "/proc/no-such-folder/Bethesda-Archive-Manager") == detection::settings_dir(tmem), "a folder that can't be written to");
	$endswitch
	assert(settings::folder(tmem, "") == detection::settings_dir(tmem), "no exe path: the settings folder");
}
