module bam_platform_tests;
import std::io, std::io::file, std::io::path, std::collections::list;
import bam::platform, bam::core::detection;

// ---------------------------------------------------------------- exe icons without Windows

fn void put16(char[] b, usz at, uint v) @private
{
	b[at] = (char)(v & 0xFF);
	b[at + 1] = (char)((v >> 8) & 0xFF);
}

fn void put32(char[] b, usz at, uint v) @private
{
	put16(b, at, v & 0xFFFF);
	put16(b, at + 2, v >> 16);
}

<* A resource directory at `at` with one entry: numeric `id`, pointing at `target`. *>
fn void put_dir(char[] b, usz at, uint id, uint target) @private
{
	put16(b, at + 14, 1);   // one entry with a numeric id
	put32(b, at + 16, id);
	put32(b, at + 20, target);
}

<*
 A minimal 64-bit PE file whose only resources are an icon of one 2 × 2
 32-bit image: red, green / blue, transparent (rows top-down).
*>
fn char[] tiny_exe(Allocator allocator)
{
	const usz RSRC_AT = 0x200;
	const uint RSRC_RVA = 0x1000;
	char[] b = alloc::new_array(allocator, char, RSRC_AT + 256);
	b[0] = 'M';
	b[1] = 'Z';
	put32(b, 0x3C, 0x40);
	put32(b, 0x40, 0x0000_4550);   // "PE\0\0"
	put16(b, 0x44, 0x8664);
	put16(b, 0x46, 1);             // one section
	put16(b, 0x54, 240);           // optional header size
	usz opt = 0x58;
	put16(b, opt, 0x20B);          // PE32+
	put32(b, opt + 112 + 16, RSRC_RVA);
	put32(b, opt + 112 + 20, 256);
	usz sec = opt + 240;
	b[sec:6] = ".rsrc\0"[..];
	put32(b, sec + 8, 256);
	put32(b, sec + 12, RSRC_RVA);
	put32(b, sec + 16, 256);
	put32(b, sec + 20, (uint)RSRC_AT);

	char[] r = b[RSRC_AT..];
	// root: RT_ICON (3) and RT_GROUP_ICON (14)
	put16(r, 14, 2);
	put32(r, 16, 3);
	put32(r, 20, 0x8000_0000 | 32);
	put32(r, 24, 14);
	put32(r, 28, 0x8000_0000 | 56);
	put_dir(r, 32, 1, 0x8000_0000 | 80);    // RT_ICON › 1
	put_dir(r, 56, 1, 0x8000_0000 | 104);   // RT_GROUP_ICON › 1
	put_dir(r, 80, 1033, 128);              // › English: data entry
	put_dir(r, 104, 1033, 144);
	put32(r, 128, RSRC_RVA + 160);          // the image
	put32(r, 132, 64);
	put32(r, 144, RSRC_RVA + 224);          // the group
	put32(r, 148, 20);

	char[] dib = r[160:64];
	put32(dib, 0, 40);
	put32(dib, 4, 2);
	put32(dib, 8, 4);                       // twice the height: colours and mask
	put16(dib, 12, 1);
	put16(dib, 14, 32);
	// bottom row first: blue, transparent; then red, green (BGRA)
	char[16] px = { 255, 0, 0, 255,   0, 0, 0, 0,   0, 0, 255, 255,   0, 255, 0, 255 };
	dib[40:16] = px[..];

	char[] group = r[224:20];
	put16(group, 2, 1);
	put16(group, 4, 1);
	group[6] = 2;
	group[7] = 2;
	put16(group, 10, 1);
	put16(group, 12, 32);
	put32(group, 14, 64);
	put16(group, 18, 1);
	return b;
}

fn void exe_icon_from_resources() @test => @pool()
{
	String dir = "build/platform_test";
	(void)path::mkdir(dir, true);
	String exe = string::tformat("%s/tiny.exe", dir);
	file::save(exe, tiny_exe(tmem))!!;

	char[] rgba = platform::pe_icon(exe, 2, tmem)!!;
	char[16] want = { 255, 0, 0, 255,   0, 255, 0, 255,   0, 0, 255, 255,   0, 0, 0, 0 };
	assert(rgba == want[..], "red, green / blue, transparent");

	char[] one = platform::pe_icon(exe, 1, tmem)!!;
	assert(one[3] == 191, "three of the four pixels show");
	assert(one[0] == 85 && one[1] == 85 && one[2] == 85, "colours averaged by what shows");

	char[] big = platform::pe_icon(exe, 4, tmem)!!;
	assert(big.len == 64 && big[0] == 255 && big[3] == 255, "scaled up");

	file::save(exe, "MZ not a real exe")!!;
	assert(@catch(platform::pe_icon(exe, 2, tmem)) == platform::NO_ICON);
}

fn void dib_mask_without_alpha() @test => @pool()
{
	// 24-bit 1 × 1: no alpha of its own, the mask hides the pixel
	char[] dib = alloc::new_array(tmem, char, 40 + 4 + 4);
	put32(dib, 0, 40);
	put32(dib, 4, 1);
	put32(dib, 8, 2);
	put16(dib, 12, 1);
	put16(dib, 14, 24);
	dib[40] = 10;
	dib[41] = 20;
	dib[42] = 30;
	dib[44] = 0x80;   // the mask's first bit: transparent
	int w;
	int h;
	char[] px = platform::decode_dib_icon(dib, &w, &h, tmem)!!;
	assert(w == 1 && h == 1);
	assert(px[0] == 30 && px[1] == 20 && px[2] == 10 && px[3] == 0);
	dib[44] = 0;
	px = platform::decode_dib_icon(dib, &w, &h, tmem)!!;
	assert(px[3] == 255);
}

// ---------------------------------------------------------------- file names whatever their case

fn void find_nocase_walk() @test => @pool()
{
	String root = "build/platform_test/case";
	if (try p = path::tnew(root) && path::exists(p)) (void)path::rmtree(p);
	path::mkdir(string::tformat("%s/Data/Textures/Armor", root), true)!!;
	file::save(string::tformat("%s/Data/Textures/Armor/Iron.DDS", root), "x")!!;
	String found = platform::find_nocase_walk(tmem, root, "data\\textures\\armor\\iron.dds")!!;
	assert(file::exists(found));
	$if platform::CASE_SENSITIVE_FILES:
		assert(found.ends_with("Iron.DDS") && found.contains("Textures"), "the case on disk");
	$endif
	assert(@catch(platform::find_nocase_walk(tmem, root, "data/textures/armor/steel.dds")));
	// what is there is found by any system's version
	assert(!@catch(platform::find_nocase(tmem, root, "Data/Textures/Armor/Iron.DDS")));
}

// ---------------------------------------------------------------- Heroic and Lutris

fn void launcher_files() @test => @pool()
{
	String heroic = `{"installed": [
		{"platform": "windows", "install_path": "/home/me/Games/Heroic/Fallout 4 GOTY", "appName": "1998527297"},
		{"install_path" : "/home/me/Games/Heroic/Odd \"Name\" \\ here"}
	]}`;
	List{String} paths = detection::json_string_values(heroic, "install_path");
	assert(paths.len() == 2);
	assert(paths[0] == "/home/me/Games/Heroic/Fallout 4 GOTY");
	assert(paths[1] == "/home/me/Games/Heroic/Odd \"Name\" \\ here", "escapes undone");

	String lutris = "game:\n  exe: /home/me/Games/skyrim/drive_c/Games/Skyrim/SkyrimSE.exe\n  prefix: '/home/me/Games/skyrim'\nname: Skyrim\n";
	List{String} exes = detection::yaml_values(lutris, "exe");
	assert(exes.len() == 1 && exes[0].ends_with("SkyrimSE.exe"));
	List{String} prefixes = detection::yaml_values(lutris, "prefix");
	assert(prefixes.len() == 1 && prefixes[0] == "/home/me/Games/skyrim", "quotes taken off");
}
