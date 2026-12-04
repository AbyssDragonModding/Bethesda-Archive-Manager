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
