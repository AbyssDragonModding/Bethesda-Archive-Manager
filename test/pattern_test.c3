module bam_pattern_tests;
import bam::core::pattern;

fn void archive_filters() @test
{
	String[5] names = { "Skyrim - Textures0.bsa", "Skyrim - Meshes1.bsa", "Skyrim - Sounds.bsa", "Dawnguard.bsa", "Starfield - Textures01.ba2" };
	assert(pattern::matches_any("", names[2]), "empty: everything");
	assert(pattern::matches_any("  |  ", names[2]), "blank terms: everything");
	assert(pattern::matches_any("*textures", names[0]));
	assert(pattern::matches_any("TEXTURES", names[0]), "case-insensitive");
	assert(!pattern::matches_any("*textures", names[1]));
	assert(pattern::matches_any("*textures | *meshes", names[1]));
	assert(!pattern::matches_any("*textures | *meshes", names[2]));
	assert(pattern::matches_any("*textures|*meshes", names[4]), "no spaces needed");
	assert(pattern::matches_any("skyrim*1", names[1]));
	assert(!pattern::matches_any("skyrim*1", names[0]));
	assert(pattern::matches_any("*.ba2", names[4]) && !pattern::matches_any("*.ba2", names[3]));
	assert(pattern::matches_any("textures0?.b", names[4]), "? is one character");
	assert(!pattern::matches_any("textures0?.b", names[0]));
	assert(pattern::matches_any("*", names[3]));
}

fn void file_filter_words_and_tags() @test
{
	String[3] normal = { "normal", "Normal", "" };
	String[2] model = { "model_normal", "Model-Space Normal" };
	String[4] height = { "height", "Height / Parallax", "Height", "Parallax" };
	String[2] guessed = { "auto", "diffuse" };
	String[] none = {};
	String iron_n = "textures/armor/iron/ironcuirass_n.dds";
	String iron_d = "textures/armor/iron/ironcuirass.dds";
	String mesh = "meshes/armor/iron/ironcuirass.nif";

	// plain words: anywhere in the path, as before
	assert(pattern::matches_file("ironcuirass_n", iron_n, normal[:2]));
	assert(pattern::matches_file("IRON", mesh, none), "ignores case");
	assert(!pattern::matches_file("steel", iron_n, normal[:2]));
	assert(pattern::matches_file("", mesh, none), "empty: everything");
	assert(pattern::matches_file("armor*_n.dds", iron_n, normal[:2]), "wildcards");
	// several words: all of them
	assert(pattern::matches_file("iron .nif", mesh, none));
	assert(!pattern::matches_file("iron .dds", mesh, none));

	// tag words: the whole type name, with wildcards
	assert(pattern::matches_file("tag:normal", iron_n, normal[:2]));
	assert(pattern::matches_file("TAG:Normal", iron_n, normal[:2]), "ignores case");
	assert(pattern::matches_file("#normal", iron_n, normal[:2]), "# is short for tag:");
	assert(!pattern::matches_file("tag:normal", iron_n, model[..]), "a whole name: not Model-Space Normal");
	assert(pattern::matches_file("tag:*normal", iron_n, model[..]), "unless a wildcard asks");
	assert(pattern::matches_file("tag:parallax", iron_n, height[..]));
	assert(pattern::matches_file("tag:diff*", iron_d, guessed[..]), "a name that doesn't tell is diffuse");
	assert(!pattern::matches_file("tag:normal", mesh, none), "not a texture: no tag matches");
	assert(!pattern::matches_file("tag:*", mesh, none));

	// mixed, and alternatives
	assert(pattern::matches_file("iron tag:normal", iron_n, normal[:2]));
	assert(!pattern::matches_file("steel tag:normal", iron_n, normal[:2]));
	assert(pattern::matches_file("steel | tag:normal", iron_n, normal[:2]));
	assert(pattern::matches_file("tag:spec* | tag:normal", iron_n, normal[:2]));

	assert(pattern::has_tag_words("iron tag:normal"));
	assert(pattern::has_tag_words("#glow"));
	assert(pattern::has_tag_words("a | TAG:x"));
	assert(!pattern::has_tag_words("iron_n.dds"));
	assert(!pattern::has_tag_words("my#file"), "# only at the start of a word");
}
