module bam_tests;
import std::io, std::io::file, std::io::path, std::os::env, std::collections::list;
import bam::core::filetree, bam::core::project, bam::formats, bam::textures;

const String[*] PATHS = {
	"textures\\armor\\iron.dds",
	"meshes\\armor\\iron.nif",
	"meshes\\armor\\steel.nif",
	"meshes\\Clutter\\bowl.nif",
	"meshes\\armor\\Banded.nif",
	"readme.txt",
};

fn Item path_item(void* context, sz i) => { PATHS[i], (long)(i + 1) * 10, (long)(i + 1), true };

fn void tree_groups_folders_first_by_name() @test
{
	FileTree t;
	t.init();
	defer t.free();
	t.build(PATHS.len, &path_item, null);

	int[] top = t.children_of(0);
	assert(top.len == 3, "meshes, textures, readme.txt");
	assert(t.node(top[0]).name == "meshes");
	assert(t.node(top[1]).name == "textures");
	assert(t.node(top[2]).name == "readme.txt" && t.node(top[2]).entry == 5);

	int meshes = top[0];
	assert(t.node(meshes).files == 4);
	assert(t.node(meshes).size == 20 + 30 + 40 + 50);
	int[] in_meshes = t.children_of(meshes);
	assert(t.node(in_meshes[0]).name == "armor");
	assert(t.node(in_meshes[1]).name == "Clutter", "case-insensitive order");
	int[] armor = t.children_of(in_meshes[0]);
	assert(t.node(armor[0]).name == "Banded.nif");
	assert(t.node(armor[1]).name == "iron.nif");
	assert(t.node(armor[2]).name == "steel.nif");
	@pool()
	{
		assert(t.path_of(armor[1], tmem) == "meshes\\armor\\iron.nif");
	};
}

fn void tree_collects_each_entry_once() @test
{
	FileTree t;
	t.init();
	defer t.free();
	t.build(PATHS.len, &path_item, null);
	int meshes = t.children_of(0)[0];
	int armor = t.children_of(meshes)[0];
	List{sz} out;
	out.init(mem);
	defer out.free();
	List{bool} seen;
	seen.init(mem);
	defer seen.free();
	@pool()
	{
		int[2] both = { meshes, armor };   // armor is inside meshes: no duplicates
		t.collect(&both, &out, &seen);
	};
	assert(out.len() == 4);
	assert(t.folder_of(t.children_of(armor)[0]) == armor, "a drop on a file goes into its folder");
}

fn void tree_filter_keeps_matching_files() @test
{
	FileTree t;
	t.init();
	defer t.free();
	bool[*] keep = { false, true, false, false, false, false };
	t.build(PATHS.len, &path_item, null, &keep);
	assert(t.node(0).files == 1);
	assert(t.len() == 4, "root, meshes, armor, iron.nif");
}

fn void project_keeps_dropped_files_location() @test
{
	@pool()
	{
		String dir = formats::path_join(tmem, env::tget_var("TEMP") ?? ".", "bam_test_project");
		Path p = path::tnew(dir)!!;
		if (file::is_dir(dir)) path::rmtree(p)!!;
		path::mkdir(formats::path_join(tmem, dir, "loose\\sub"), true)!!;
		file::save(formats::path_join(tmem, dir, "loose\\sub\\a.nif"), "abc")!!;
		file::save(formats::path_join(tmem, dir, "single.dds"), "12345")!!;

		Project pr;
		pr.init();
		defer pr.free();
		String[2] dropped = { formats::path_join(tmem, dir, "loose"), formats::path_join(tmem, dir, "single.dds") };
		sz added = pr.add_paths(&dropped, "textures\\armor")!!;
		assert(added == 2);
		assert(pr.files.len() == 2);
		assert(pr.files[0].path == "textures\\armor\\loose\\sub\\a.nif");
		assert(pr.files[1].path == "textures\\armor\\single.dds");
		assert(pr.files[1].size == 5);

		pr.files[1].tag = ROUGHNESS;
		String manifest = formats::path_join(tmem, dir, "t.bamproj");
		pr.save(manifest)!!;
		Project back;
		back.init();
		defer back.free();
		back.load(manifest)!!;
		assert(back.files.len() == 2);
		assert(back.files[0].path == "textures\\armor\\loose\\sub\\a.nif");
		assert(back.files[0].size == 3, "size read from the file's own location");
		assert(back.location(&back.files[1], tmem) == formats::path_join(tmem, dir, "single.dds"));
		assert(back.files[0].tag == AUTO && back.files[1].tag == ROUGHNESS, "tags set by hand are saved");
		path::rmtree(p)!!;
	};
}

fn void project_renames_and_removes_files() @test
{
	@pool()
	{
		Project pr;
		pr.init();
		defer pr.free();
		pr.source = "C:\\Mod";
		pr.files.push({ "meshes\\iron.nif", 1, true, "", AUTO });
		pr.files.push({ "textures\\armor\\iron.dds", 2, true, "", NORMAL });
		pr.files.push({ "textures\\armor\\iron_n.dds", 3, true, "D:\\Work\\n.dds", AUTO });
		pr.files.push({ "textures\\other.dds", 4, true, "", AUTO });

		// a file: the new name, its bytes still read from where they were, its tag kept
		assert(pr.rename("textures\\armor\\iron.dds", "Steel.dds", false)!! == 1);
		StagedFile* f = &pr.files[2];   // sorted: iron_n.dds comes first
		assert(f.path == "textures\\armor\\steel.dds");
		assert(f.origin == formats::path_join(tmem, "C:\\Mod", "textures\\armor\\iron.dds"), "joined with the system's separator");
		assert(f.tag == NORMAL);

		// a folder: every file below moves; a file added from elsewhere keeps its own location
		assert(pr.rename("textures\\armor", "plate", true)!! == 2);
		assert(pr.files[1].path == "textures\\other.dds");
		assert(pr.files[2].path == "textures\\plate\\iron_n.dds");
		assert(pr.files[2].origin == "D:\\Work\\n.dds");
		assert(pr.files[3].path == "textures\\plate\\steel.dds");

		// taken and bad names are refused
		assert(@catch(pr.rename("textures\\other.dds", "plate", false)) == project::NAME_TAKEN);
		assert(@catch(pr.rename("textures\\other.dds", "a\\b.dds", false)) == project::BAD_NAME);
		assert(@catch(pr.rename("textures\\other.dds", "  ", false)) == project::BAD_NAME);
		assert(pr.rename("textures\\other.dds", "OTHER.dds", false)!! == 0);

		// removing leaves the others in order
		sz[2] gone = { 2, 0 };
		pr.remove(&gone);
		assert(pr.files.len() == 2);
		assert(pr.files[0].path == "textures\\other.dds");
		assert(pr.files[1].path == "textures\\plate\\steel.dds");
	};
}

fn void project_makes_empty_folders() @test
{
	@pool()
	{
		Project pr;
		pr.init();
		defer pr.free();
		pr.source = "C:\\Mod";
		pr.files.push({ "textures\\armor\\iron.dds", 1, true, "", AUTO });

		// made where asked, lower case like every archive path; taken and bad names refused
		assert(pr.add_folder("textures", "New Folder")!! == "textures\\new folder");
		assert(pr.add_folder("", "meshes")!! == "meshes");
		assert(@catch(pr.add_folder("textures", "armor")) == project::NAME_TAKEN);
		assert(@catch(pr.add_folder("textures", "NEW folder")) == project::NAME_TAKEN);
		assert(@catch(pr.add_folder("", "a|b")) == project::BAD_NAME);

		// the tree shows them even without files
		FileTree t;
		t.init();
		defer t.free();
		t.build(1, fn Item(void* c, sz i) => { ((Project*)c).files[i].path, 1, 1, true }, &pr, {}, pr.folders.array_view());
		int[] top = t.children_of(0);
		assert(top.len == 2);
		assert(t.node(top[0]).name == "meshes" && t.node(top[0]).child_count == 0);
		int[] tex = t.children_of(top[1]);
		assert(tex.len == 2);
		assert(t.node(tex[0]).name == "armor");
		assert(t.node(tex[1]).name == "new folder" && t.is_folder(tex[1]));

		// renaming an empty folder moves no file but changes its name
		bool changed;
		assert(pr.rename("textures\\new folder", "decals", true, &changed)!! == 0);
		assert(changed);
		assert(pr.folders[0] == "textures\\decals");
		// a folder holding files cannot take the name of a made one
		assert(@catch(pr.rename("textures\\armor", "decals", true)) == project::NAME_TAKEN);

		// saved and loaded with the project
		String dir = env::tget_var("TEMP") ?? ".";
		String manifest = formats::path_join(tmem, dir, "bam_folders_test.bamproj");
		pr.save(manifest)!!;
		Project back;
		back.init();
		defer back.free();
		back.load(manifest)!!;
		(void)file::delete(manifest);
		assert(back.folders.len() == 2);
		assert(back.folders[0] == "textures\\decals");

		// Delete on a folder forgets it and the made folders below it
		assert(pr.remove_folder("textures") == 1);
		assert(pr.folders.len() == 1 && pr.folders[0] == "meshes");
	};
}

fn void project_moves_items_between_folders() @test
{
	@pool()
	{
		String dir = formats::path_join(tmem, env::tget_var("TEMP") ?? ".", "bam_test_move");
		Path p = path::tnew(dir)!!;
		if (file::is_dir(dir)) path::rmtree(p)!!;
		path::mkdir(formats::path_join(tmem, dir, "textures\\armor"), true)!!;
		String iron = formats::path_join(tmem, dir, "textures\\armor\\iron.dds");
		file::save(iron, "iron")!!;

		Project pr;
		pr.init();
		defer pr.free();
		pr.source = dir;
		pr.files.push({ "meshes\\iron.nif", 1, true, "", AUTO });
		pr.files.push({ "textures\\armor\\iron.dds", 2, true, "", NORMAL });
		pr.files.push({ "textures\\armor\\iron_n.dds", 3, true, "D:\\Work\\n.dds", AUTO });
		pr.files.push({ "textures\\other.dds", 4, true, "", AUTO });
		pr.folders.push("textures\\armor\\empty");
		pr.folders.push("decals");

		// a file: a new path in the archive, its bytes still read from where they were, its tag kept
		String[1] one = { "textures\\armor\\iron.dds" };
		bool[1] file_flag = { false };
		assert(pr.move(&one, &file_flag, "decals")!! == 1);
		assert(pr.files.len() == 4, "moved, not copied");
		assert(pr.files[0].path == "decals\\iron.dds");
		assert(pr.files[0].origin == iron);
		assert(pr.files[0].tag == NORMAL);
		foreach (&f : pr.files) assert(f.path != "textures\\armor\\iron.dds", "gone from the old place");
		assert(file::is_file(iron), "the file on disk stays where it is");

		// dropped on the folder it is already in: nothing changes
		String[1] same = { "decals\\iron.dds" };
		assert(pr.move(&same, &file_flag, "decals")!! == 0);
		assert(pr.files[0].path == "decals\\iron.dds");

		// a folder can't go into itself or a folder below it
		String[1] armor = { "textures\\armor" };
		bool[1] folder_flag = { true };
		assert(@catch(pr.move(&armor, &folder_flag, "textures\\armor")) == project::MOVE_INTO_ITSELF);
		assert(@catch(pr.move(&armor, &folder_flag, "textures\\armor\\empty")) == project::MOVE_INTO_ITSELF);

		// a folder takes its files and made folders along
		assert(pr.move(&armor, &folder_flag, "")!! == 1);
		assert(pr.files[0].path == "armor\\iron_n.dds");
		assert(pr.files[0].origin == "D:\\Work\\n.dds");
		assert(pr.folders[0] == "armor\\empty");

		// a name already taken in the folder: nothing moves
		pr.files.push({ "meshes\\other.dds", 5, true, "", AUTO });
		String[2] two = { "textures\\other.dds", "meshes\\iron.nif" };
		bool[2] two_flags = { false, false };
		assert(@catch(pr.move(&two, &two_flags, "meshes")) == project::NAME_TAKEN);
		assert(pr.files.len() == 5);

		// several at once, into the root and into a made folder
		String[2] many = { "meshes\\iron.nif", "textures\\other.dds" };
		assert(pr.move(&many, &two_flags, "decals")!! == 2);
		assert(pr.files.len() == 5);
		assert(pr.files[1].path == "decals\\iron.dds");
		assert(pr.files[2].path == "decals\\iron.nif");
		assert(pr.files[3].path == "decals\\other.dds");
		assert(pr.files[3].origin == formats::path_join(tmem, dir, "textures\\other.dds"));
		assert(pr.dirty);
		path::rmtree(p)!!;
	};
}
