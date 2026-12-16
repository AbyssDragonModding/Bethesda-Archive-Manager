module bam_archive_split_tests;
import std::io, std::io::file, std::io::path, std::os::env, std::thread, std::collections::list;
import bam::formats, bam::formats::dds, bam::formats::bsa, bam::core::project, bam::core::jobs, bam::textures;

fn void roles_follow_cao() @test
{
	// Skyrim SE: .dds below textures\ or interface\ (and .png below textures\) go to the textures archive
	assert(formats::role_of(SKYRIM_SE, "textures\\armor\\iron.dds") == TEXTURE);
	assert(formats::role_of(SKYRIM_SE, "interface\\icons\\x.dds") == TEXTURE);
	assert(formats::role_of(SKYRIM_SE, "textures\\armor\\iron.png") == TEXTURE);
	assert(formats::role_of(SKYRIM_SE, "textures\\armor\\iron.tga") == STANDARD, "CAO keeps .tga in the main archive");
	assert(formats::role_of(SKYRIM_SE, "meshes\\odd\\a.dds") == STANDARD, "a .dds outside textures stays in main");
	assert(formats::role_of(SKYRIM_SE, "meshes\\armor\\iron.nif") == STANDARD);
	// Fallout 4: .png stays in Main
	assert(formats::role_of(FO4_GENERAL, "textures\\a.png") == STANDARD);
	assert(formats::role_of(FO4_TEXTURES, "textures\\a.dds") == TEXTURE);
	// older games: one archive, no textures role
	assert(formats::role_of(OBLIVION, "textures\\a.dds") == STANDARD);
	assert(formats::role_of(FALLOUT3_SKYRIM_LE, "textures\\a.dds") == STANDARD);
	// stored, not compressed
	foreach (String p : { "sound\\fx\\hit.wav", "sound\\voice\\mod.esp\\a.fuz", "sound\\voice\\a.lip", "music\\x.xwm",
		"scripts\\quest.pex", "strings\\mod_english.strings", "interface\\menu.swf", "seq\\mod.seq" })
	{
		assert(formats::role_of(SKYRIM_SE, p) == INCOMPRESSIBLE, "%s is stored", p);
	}
	// never packed
	foreach (String p : { "mymod.esp", "readme.txt", "mymod.bsa", "skse\\plugins\\x.dll", "fomod\\info.xml",
		"mcm\\config\\mymod\\settings.ini", "meshes\\a\\b.json", "music\\x.mp3" })
	{
		assert(formats::role_of(SKYRIM_SE, p) == LEFT_OUT, "%s stays out", p);
	}
}

fn void compression_skips_stored_files() @test
{
	assert(!formats::compressible("sound\\fx\\hit.wav"));
	assert(!formats::compressible("scripts\\quest.pex"));
	assert(!formats::compressible("sound\\voice\\a.lip"));
	assert(formats::compressible("meshes\\a.nif"));
	assert(formats::compressible("textures\\a.dds"));
}

fn void size_limits_follow_cao() @test
{
	assert(formats::max_archive_size(SKYRIM_SE) == 2000ul * 1024 * 1024);
	assert(formats::max_archive_size(OBLIVION) == 2000ul * 1024 * 1024);
	assert(formats::max_archive_size(FO4_GENERAL) == 4000ul * 1024 * 1024);
	assert(formats::max_archive_size(STARFIELD_TEXTURES) == 4000ul * 1024 * 1024);
}

fn void names_follow_cao() @test
{
	@pool()
	{
		assert(formats::archive_name(tmem, "MyMod", SKYRIM_SE, false, 0) == "MyMod.bsa");
		assert(formats::archive_name(tmem, "MyMod", SKYRIM_SE, true, 0) == "MyMod - Textures.bsa");
		assert(formats::archive_name(tmem, "MyMod", SKYRIM_SE, false, 1) == "MyMod1.bsa");
		assert(formats::archive_name(tmem, "MyMod", SKYRIM_SE, true, 2) == "MyMod2 - Textures.bsa");
		assert(formats::archive_name(tmem, "MyMod", FO4_GENERAL, false, 0) == "MyMod - Main.ba2");
		assert(formats::archive_name(tmem, "MyMod", FO4_TEXTURES, true, 0) == "MyMod - Textures.ba2");
		assert(formats::archive_name(tmem, "MyMod", STARFIELD_GENERAL, false, 1) == "MyMod1 - Main.ba2");
		assert(formats::base_name("MyMod - Main.ba2") == "MyMod");
		assert(formats::base_name("MyMod - Textures.bsa") == "MyMod");
		assert(formats::base_name("MyMod.bsa") == "MyMod");

		ArchivePlan tex = { .target = SKYRIM_SE, .textures = true, .index = 0 };
		assert(formats::plan_path(tmem, "C:\\Mods\\MyMod.bsa", &tex, true, false) == "C:\\Mods\\MyMod - Textures.bsa");
		ArchivePlan main = { .target = FO4_GENERAL, .index = 1 };
		assert(formats::plan_path(tmem, "/mods/MyMod - Main.ba2", &main, true, false) == "/mods/MyMod1 - Main.ba2");
		// one archive asked for: the chosen file, then numbered ones beside it
		ArchivePlan first = { .target = OBLIVION, .index = 0 };
		ArchivePlan next = { .target = OBLIVION, .index = 1 };
		assert(formats::plan_path(tmem, "D:\\out\\Anything.bsa", &first, false, true) == "D:\\out\\Anything.bsa");
		assert(formats::plan_path(tmem, "D:\\out\\Anything.bsa", &next, false, false) == "D:\\out\\Anything1.bsa");
	};
}

const String[*] MOD = {
	"meshes\\armor\\iron.nif",
	"mymod.esp",
	"sound\\fx\\hit.wav",
	"textures\\armor\\iron.dds",
	"textures\\armor\\iron_n.dds",
	"textures\\armor\\steel.dds",
};

fn void sets_split_textures_and_fill_by_size() @test
{
	ulong[MOD.len] sizes = { 100, 5, 50, 400, 400, 400 };
	String[] paths = &MOD;

	// Skyrim SE: main + textures, the plugin left out
	List{ArchivePlan} sse = formats::plan_archives(mem, SKYRIM_SE, paths, &sizes, true, 0);
	defer formats::free_plans(&sse);
	assert(sse.len() == 2);
	assert(!sse[0].textures && sse[0].target == SKYRIM_SE && sse[0].files.len() == 2 && sse[0].size == 150);
	assert(sse[1].textures && sse[1].files.len() == 3);

	// Fallout 4: GNRL + DX10, whichever BA2 kind was picked
	List{ArchivePlan} fo4 = formats::plan_archives(mem, FO4_TEXTURES, paths, &sizes, true, 0);
	defer formats::free_plans(&fo4);
	assert(fo4.len() == 2 && fo4[0].target == FO4_GENERAL && fo4[1].target == FO4_TEXTURES);

	// Oblivion: one archive whatever the option says
	List{ArchivePlan} obl = formats::plan_archives(mem, OBLIVION, paths, &sizes, true, 0);
	defer formats::free_plans(&obl);
	assert(obl.len() == 1 && obl[0].files.len() == 5);

	// full archives: a new, numbered one is started; never over the limit
	List{ArchivePlan} capped = formats::plan_archives(mem, SKYRIM_SE, paths, &sizes, true, 800);
	defer formats::free_plans(&capped);
	assert(capped.len() == 3, "main, textures, textures 1: %d", capped.len());
	assert(capped[1].textures && capped[1].index == 0 && capped[1].size == 800);
	assert(capped[2].textures && capped[2].index == 1 && capped[2].size == 400);
	foreach (&p : capped) assert(p.size <= 800);

	// a file bigger than the limit gets an archive of its own
	List{ArchivePlan} big = formats::plan_archives(mem, OBLIVION, paths, &sizes, false, 300);
	defer formats::free_plans(&big);
	foreach (&p : big) assert(p.size <= 300 || p.files.len() == 1);

	// a project packs what the user included, even a file CAO leaves out
	List{ArchivePlan} all = formats::plan_archives(mem, OBLIVION, paths, &sizes, false, 0, skip_left_out: false);
	defer formats::free_plans(&all);
	assert(all.len() == 1 && all[0].files.len() == MOD.len);
}

fn String make_mod(String name) @private
{
	String dir = formats::path_join(tmem, env::tget_var("TEMP") ?? ".", name);
	if (file::is_dir(dir)) path::rmtree(path::tnew(dir)!!)!!;
	char[2000] text;
	foreach (i, &c : text) *c = (char)('a' + i % 5);
	foreach (f : MOD)
	{
		String full = formats::path_join(tmem, dir, f);
		// path_join gave `full` the system's separator: on Linux and macOS a '\\' would be part of a name
		path::mkdir(full[:full.rindex_of_char(path::PREFERRED_SEPARATOR)!!], true)!!;
		if (f.ends_with(".dds"))
		{
			// a 16 × 16 BC1 texture with all its mipmaps
			DdsInfo info = { .width = 16, .height = 16, .mips = 5, .dxgi = dds::DXGI_BC1_UNORM };
			char[] dds_file = mem::talloc_array(char, dds::DX10_HEADER + (sz)dds::surface_size(&info));
			dds_file[..] = 0;
			uint h = dds::build(&info, dds_file);
			file::save(full, dds_file[:h + (sz)dds::surface_size(&info)])!!;
		}
		else
		{
			file::save(full, &text)!!;
		}
	}
	return dir;
}

fn void run(Job* job) @private
{
	while (job.is_running()) (void)thread::sleep_ms(5);
}

fn void projects_build_a_cao_set() @test
{
	@pool()
	{
		String dir = make_mod("bam_test_cao_set");
		Project p;
		p.init();
		defer p.free();
		assert(p.options.split_textures && p.options.auto_flags, "new projects pack like CAO");
		p.stage_folder(dir)!!;
		foreach (&f : p.files) assert(f.included == (f.path != "mymod.esp"), "%s", f.path);

		String out = formats::path_join(tmem, dir, "MyMod.bsa");
		Job* job = jobs::start_build(&p, out)!!;
		run(job);
		assert(job.get_state() == DONE, "%d errors", job.errors.load());
		assert(job.archive_count() == 2);
		job.free();

		Archive* main = formats::open(out)!!;
		defer main.close();
		assert(main.len() == 2, "nif and wav: %d", main.len());
		// meshes: retain strings; sounds: retain file names; no textures: no embedded names
		assert(main.archive_flags & bsa::TES4_RETAIN_STRINGS);
		assert(main.archive_flags & bsa::TES4_RETAIN_FILE_NAMES);
		assert(!(main.archive_flags & bsa::TES4_EMBED_NAMES));
		foreach (&e : main.entries)
		{
			assert(e.compressed == !e.path.ends_with(".wav"), "%s", e.path);
		}

		Archive* tex = formats::open(formats::path_join(tmem, dir, "MyMod - Textures.bsa"))!!;
		defer tex.close();
		assert(tex.len() == 3);
		assert(tex.archive_flags & bsa::TES4_EMBED_NAMES, "textures archive embeds names, as Bethesda's");
		assert(!(tex.archive_flags & bsa::TES4_RETAIN_STRINGS));
		foreach (i, &e : tex.entries) assert(tex.read(tmem, i)!!.len == e.size);

		// Fallout 4: Main (GNRL) and Textures (DX10)
		p.options.target = FO4_GENERAL;
		String ba2 = formats::path_join(tmem, dir, "MyMod - Main.ba2");
		Job* job2 = jobs::start_build(&p, ba2)!!;
		run(job2);
		assert(job2.get_state() == DONE, "%d errors", job2.errors.load());
		job2.free();
		Archive* gnrl = formats::open(ba2)!!;
		defer gnrl.close();
		assert(gnrl.kind == BA2_GNRL && gnrl.len() == 2);
		Archive* dx10 = formats::open(formats::path_join(tmem, dir, "MyMod - Textures.ba2"))!!;
		defer dx10.close();
		assert(dx10.kind == BA2_DX10 && dx10.len() == 3);

		// saved and loaded: the options come back; a project from 1.2.2 (no keys) keeps one archive
		String manifest = formats::path_join(tmem, dir, "mymod.bamproj");
		p.save(manifest)!!;
		Project back;
		back.init();
		defer back.free();
		back.load(manifest)!!;
		assert(back.options.split_textures && back.options.auto_flags);
		file::save(manifest, string::tformat("[project]\nversion=1\nname=Old\ntarget=SKYRIM_SE\nsource=%s\n[files]\n+meshes\\armor\\iron.nif\n", dir))!!;
		back.load(manifest)!!;
		assert(!back.options.split_textures && !back.options.auto_flags);

		// one archive asked for: everything in the file chosen
		p.options.target = SKYRIM_SE;
		p.options.split_textures = false;
		String one = formats::path_join(tmem, dir, "Single.bsa");
		Job* job3 = jobs::start_build(&p, one)!!;
		run(job3);
		assert(job3.get_state() == DONE && job3.archive_count() == 1);
		job3.free();
		Archive* single = formats::open(one)!!;
		defer single.close();
		assert(single.len() == 5);
	};
}

fn void textures_the_game_reads_are_kept() @test
{
	@pool()
	{
		// a 64 × 64 BC3 texture with all its mipmaps (zero blocks: transparent)
		DdsInfo info = { .width = 64, .height = 64, .mips = 7, .dxgi = dds::DXGI_BC3_UNORM };
		char[] file = mem::talloc_array(char, dds::DX10_HEADER + (sz)dds::surface_size(&info));
		file[..] = 0;
		uint h = dds::build(&info, file);
		file = file[:h + (sz)dds::surface_size(&info)];

		TextureSettings s = textures::defaults_for(SKYRIM_SE);
		assert(s.keep_compatible, "CAO's default");
		Processed kept = textures::process("textures\\a\\leaf.dds", file, &s, mem)!!;
		assert(kept.outcome == UNCHANGED);

		// turned off: converted to the rule (BC7 with alpha)
		s.keep_compatible = false;
		Processed again = textures::process("textures\\a\\leaf.dds", file, &s, mem)!!;
		assert(again.outcome == CONVERTED);
		assert(dds::parse(again.data)!!.dxgi == dds::DXGI_BC7_UNORM);
		free(again.data.ptr);

		// a downscale always converts
		s = textures::defaults_for(SKYRIM_SE);
		s.downscale = 1;
		Processed small = textures::process("textures\\a\\leaf.dds", file, &s, mem)!!;
		assert(small.outcome == CONVERTED);
		free(small.data.ptr);

		// a texture missing mipmaps is converted
		DdsInfo flat = { .width = 64, .height = 64, .mips = 1, .dxgi = dds::DXGI_BC3_UNORM };
		char[] one = mem::talloc_array(char, dds::DX10_HEADER + (sz)dds::surface_size(&flat));
		one[..] = 0;
		uint h1 = dds::build(&flat, one);
		s = textures::defaults_for(SKYRIM_SE);
		Processed mipped = textures::process("textures\\a\\leaf.dds", one[:h1 + (sz)dds::surface_size(&flat)], &s, mem)!!;
		assert(mipped.outcome == CONVERTED);
		free(mipped.data.ptr);

		// what each game reads
		assert(textures::game_reads(SKYRIM_SE, dds::DXGI_BC7_UNORM_SRGB));
		assert(textures::game_reads(SKYRIM_SE, dds::DXGI_BC5_UNORM));
		assert(!textures::game_reads(OBLIVION, dds::DXGI_BC7_UNORM));
		assert(textures::game_reads(OBLIVION, dds::DXGI_BC1_UNORM));
		assert(!textures::game_reads(SKYRIM_SE, dds::DXGI_B8G8R8A8_UNORM), "uncompressed textures get compressed");
	};
}
