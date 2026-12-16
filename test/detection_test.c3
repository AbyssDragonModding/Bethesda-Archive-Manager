module bam_detection_tests;
import std::io, std::io::file, std::io::path, std::collections::list;
import bam::core::detection, bam::formats;

<* A fresh, empty folder under build/detection_test (heap). *>
fn String test_dir(String name) => @pool()
{
	String dir = string::format(mem, "build/detection_test/%s", name);
	Path p = path::tnew(dir)!!;
	if (path::exists(p)) path::rmtree(p)!!;
	path::mkdir(p, true)!!;
	return dir;
}

<* Creates `rel` (and its folders) under `dir`, with a few bytes in it. *>
fn void touch(String dir, String rel) => @pool()
{
	String full = formats::path_join(tmem, dir, rel);
	String parent = detection::parent_dir(full);
	if (parent.len) path::mkdir(parent, true)!!;
	file::save(full, "x")!!;
}

fn void gog_ids() @test
{
	// every id is a number, and no two games share one
	foreach (i, def : detection::GAMES)
	{
		foreach (id : def.gog_ids)
		{
			if (!id.len) continue;
			foreach (c : id) assert(c >= '0' && c <= '9', "%s: %s", def.title, id);
			foreach (j, other : detection::GAMES)
			{
				if (i == j) continue;
				foreach (o : other.gog_ids) assert(o != id, "%s and %s share %s", def.title, other.title, id);
			}
		}
	}
	assert(detection::def_of(SKYRIM_SE).gog_ids[0] == "1711230643");
	assert(detection::def_of(FALLOUT4).gog_ids[0] == "1998527297");
	assert(detection::def_of(MORROWIND).gog_ids[0] == "1435828767");
	@pool()
	{
		assert(detection::gog_registry_key("1711230643") == "SOFTWARE\\WOW6432Node\\GOG.com\\Games\\1711230643");
	};
}

fn void store_of_folder() @test
{
	String gog = test_dir("store/GOG Games/Skyrim Anniversary Edition");
	defer free(gog);
	touch(gog, "goggame-1711230643.info");
	assert(detection::store_of(gog) == GOG);

	// Galaxy still installing: the .info file is not there yet
	String installing = test_dir("store/somewhere/Fallout New Vegas");
	defer free(installing);
	touch(installing, "goggame-1454587428.info.download");
	assert(detection::store_of(installing) == GOG);
	// GOG's own folder, without the goggame files
	String galaxy = test_dir("store/GOG Galaxy/Games/Oblivion");
	defer free(galaxy);
	assert(detection::store_of(galaxy) == GOG);

	String steam = test_dir("store/SteamLibrary/steamapps/common/Fallout 4");
	defer free(steam);
	assert(detection::store_of(steam) == STEAM);

	String other = test_dir("store/XboxGames/Starfield");
	defer free(other);
	assert(detection::store_of(other) == OTHER);
	assert(detection::store_of("build/detection_test/store/missing") == OTHER);
}

fn void parent_and_keys() @test
{
	assert(detection::parent_dir("C:\\Games\\Skyrim\\Data") == "C:\\Games\\Skyrim");
	assert(detection::parent_dir("C:/Games/Skyrim/Data/") == "C:/Games/Skyrim");
	assert(detection::parent_dir("/games") == "/");
	assert(detection::parent_dir("Data") == "");
	@pool()
	{
		assert(detection::folder_key("D:/Games/Skyrim/") == detection::folder_key("d:\\games\\SKYRIM"));
	};
}

fn void identify_folders() @test
{
	// by the executable, from the install folder or its Data folder
	String sse = test_dir("identify/Skyrim Special Edition");
	defer free(sse);
	touch(sse, "SkyrimSE.exe");
	touch(sse, "Data/Skyrim - Textures0.bsa");
	assert(detection::identify_folder(sse)!! == SKYRIM_SE);
	@pool()
	{
		String data = formats::path_join(tmem, sse, "Data");
		assert(detection::identify_folder(data)!! == SKYRIM_SE);
		assert(detection::install_dir_of(detection::def_of(SKYRIM_SE), data) == sse);
	};
	assert(detection::install_dir_of(detection::def_of(SKYRIM_SE), sse) == sse);

	// Morrowind's Data folder is "Data Files"
	String mw = test_dir("identify/Morrowind");
	defer free(mw);
	touch(mw, "Morrowind.exe");
	touch(mw, "Data Files/Morrowind.bsa");
	@pool()
	{
		String data = formats::path_join(tmem, mw, "Data Files");
		assert(detection::identify_folder(data)!! == MORROWIND);
		assert(detection::install_dir_of(detection::def_of(MORROWIND), data) == mw);
	};

	// no executable: an archive only that game has
	String nv = test_dir("identify/copied");
	defer free(nv);
	touch(nv, "Data/Fallout - Voices1.bsa");
	touch(nv, "Data/Fallout - Meshes.bsa");
	assert(detection::identify_folder(nv)!! == FALLOUT_NV);
	String fo3 = test_dir("identify/fo3 data");
	defer free(fo3);
	touch(fo3, "Fallout - Voices.bsa");
	assert(detection::identify_folder(fo3)!! == FALLOUT3);

	// nothing tells
	String unknown = test_dir("identify/unknown");
	defer free(unknown);
	touch(unknown, "Data/MyMod.bsa");
	assert(@catch(detection::identify_folder(unknown)));
}

fn void saved_games_join_the_list() @test
{
	String steam = test_dir("join/steamapps/common/Fallout 4");
	defer free(steam);
	touch(steam, "Fallout4.exe");
	touch(steam, "Data/Fallout4 - Meshes.ba2");
	String gog = test_dir("join/GOG Games/Fallout 4 GOTY");
	defer free(gog);
	touch(gog, "Fallout4.exe");
	touch(gog, "goggame-1998527297.info");
	touch(gog, "Data/Fallout4 - Meshes.ba2");
	touch(gog, "Data/Fallout4 - Textures1.ba2");
	String mw = test_dir("join/Morrowind");
	defer free(mw);
	touch(mw, "Data Files/Morrowind.bsa");

	List{DetectedGame} games;
	games.init(mem);
	defer
	{
		foreach (&g : games) g.free();
		games.free();
	}
	DetectedGame first = detection::open_install(mem, FALLOUT4, steam, detection::store_of(steam))!!;
	assert(first.store == STEAM && first.archives.len() == 1 && first.exe_path.len);
	games.push(first);
	detection::mark_shared(&games);
	@pool()
	{
		assert(games[0].label() == "Fallout 4", "one install: the plain title");
	};

	String steam_data = formats::path_join(mem, steam, "Data");
	defer free(steam_data);
	SavedGame[4] saved = {
		{ FALLOUT4, MANUAL, gog },
		{ MORROWIND, MANUAL, mw },
		{ FALLOUT4, MANUAL, steam_data },                             // already listed (by its Data folder)
		{ SKYRIM_SE, MANUAL, "build/detection_test/join/gone" },      // folder no longer there
	};
	detection::open_saved_games(mem, &games, &saved);
	assert(games.len() == 3);
	// in game order: Morrowind first, then both Fallout 4 installs together
	assert(games[0].def.id == MORROWIND && games[0].store == MANUAL && !games[0].exe_path.len);
	assert(games[1].def.id == FALLOUT4 && games[1].store == STEAM);
	assert(games[2].def.id == FALLOUT4 && games[2].store == MANUAL && games[2].archives.len() == 2);
	@pool()
	{
		assert(detection::is_listed(&games, formats::path_join(tmem, gog, "Data")));
		assert(!detection::is_listed(&games, gog), "compared by the Data folder");
	};
	@pool()
	{
		assert(games[0].label() == "Morrowind");
		assert(games[1].label() == "Fallout 4 (Steam)");
		assert(games[2].label() == "Fallout 4 (added)");
		games[2].def = detection::def_of(SKYRIM_SE);
		games[1].def = detection::def_of(SKYRIM_SE);
		assert(games[1].label() == "Skyrim SE (Steam)", "a long title is shortened when the store is added");
	};

	// a detected game whose exe is gone was uninstalled: its leftover Data folder is not listed
	String leftover = test_dir("join/leftover/steamapps/common/Skyrim Special Edition");
	defer free(leftover);
	touch(leftover, "Data/ccbgssse001-fish.bsa");
	String leftover_data = formats::path_join(mem, leftover, "Data");
	defer free(leftover_data);
	DetectedGame stale = detection::open_install(mem, SKYRIM_SE, leftover, STEAM)!!;
	assert(!stale.installed());
	stale.free();
	SavedGame[2] again = { { SKYRIM_SE, STEAM, leftover_data }, { SKYRIM_SE, MANUAL, leftover_data } };
	detection::open_saved_games(mem, &games, again[:1]);
	assert(games.len() == 3, "a saved Steam game without its exe stays hidden");
	detection::open_saved_games(mem, &games, again[1:1]);
	assert(games.len() == 4 && games[3].store == MANUAL, "added by hand: listed, exe or not");

	// a folder without archives is not a game
	String empty = test_dir("join/empty");
	defer free(empty);
	touch(empty, "Fallout4.exe");
	assert(@catch(detection::open_install(mem, FALLOUT4, empty, MANUAL)));
}

fn void open_a_picked_folder() @test
{
	// the install folder, or its Data folder: the same game
	String sse = test_dir("picked/Skyrim");
	defer free(sse);
	touch(sse, "SkyrimSE.exe");
	touch(sse, "Data/Skyrim - Meshes0.bsa");
	DetectedGame a = detection::open_folder(mem, SKYRIM_SE, sse, MANUAL)!!;
	defer a.free();
	@pool()
	{
		DetectedGame b = detection::open_folder(tmem, SKYRIM_SE, formats::path_join(tmem, sse, "Data"), MANUAL)!!;
		assert(detection::folder_key(a.data_dir) == detection::folder_key(b.data_dir));
		assert(detection::folder_key(a.install_dir) == detection::folder_key(b.install_dir));
		assert(b.exe_path.len, "the exe is found beside the Data folder");
	};

	// a folder of archives with another name: it is the Data folder
	String loose = test_dir("picked/My Archives");
	defer free(loose);
	touch(loose, "MyMod.bsa");
	DetectedGame c = detection::open_folder(mem, FALLOUT3, loose, MANUAL)!!;
	defer c.free();
	assert(c.archives.len() == 1 && detection::folder_key(c.data_dir) == detection::folder_key(loose));

	String empty = test_dir("picked/empty");
	defer free(empty);
	assert(@catch(detection::open_folder(mem, FALLOUT3, empty, MANUAL)));
}
