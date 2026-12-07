// The large preview's view cube (what a point on it picks, the view it
// gives), Preview All's merging of models, and texture lookup over several
// folders (a project's, then its game's).
module bam_nif_tests;
import std::io, std::io::file, std::io::path, std::math;
import bam::meshes;

fn bool near_rot(float[9] a, float[9] b)
{
	for (int i = 0; i < 9; i++) if (math::abs(a[i] - b[i]) > 1e-4f) return false;
	return true;
}

fn void the_cube_looks_from_each_side() @test
{
	// from the front: the first view turned to yaw 0, pitch 0
	View front = meshes::looking_from({ 0, 1, 0 });
	assert(near_rot(front.rot, meshes::turntable(0, 0).rot), "the front: %s", front.rot);
	// from the top, the front at the bottom of the screen: screen up is -Y
	View top = meshes::looking_from({ 0, 0, 1 });
	assert(near_rot(top.rot, { -1, 0, 0,  0, -1, 0,  0, 0, 1 }), "the top: %s", top.rot);
	// a corner: the viewer on the diagonal, Z still up the screen
	View corner = meshes::looking_from({ 1, 1, 1 }, 2.5f);
	float s = 1 / math::sqrt(3.0f);
	assert(math::abs(corner.rot[6] - s) < 1e-4f && math::abs(corner.rot[8] - s) < 1e-4f, "towards the corner: %s", corner.rot);
	assert(corner.rot[5] > 0 && corner.rot[2] == 0, "Z up, the right axis level: %s", corner.rot);
	assert(corner.zoom == 2.5f, "the zoom kept");
}

fn void the_cube_picks_faces_edges_and_corners() @test
{
	float[9] rot = meshes::looking_from({ 0, 1, 0 }).rot;   // the front face fills the middle
	int[3] dir;
	assert(meshes::cube_pick(rot, 0, 0, &dir) && dir == (int[3]){ 0, 1, 0 }, "the middle: the front %s", dir);
	// the front's right edge is on the screen's left (the model faces the viewer)
	assert(meshes::cube_pick(rot, -0.9f, 0, &dir) && dir == (int[3]){ 1, 1, 0 }, "front-right edge: %s", dir);
	assert(meshes::cube_pick(rot, 0, 0.9f, &dir) && dir == (int[3]){ 0, 1, 1 }, "front-top edge: %s", dir);
	assert(meshes::cube_pick(rot, 0.9f, -0.9f, &dir) && dir == (int[3]){ -1, 1, -1 }, "front-left-bottom corner: %s", dir);
	assert(!meshes::cube_pick(rot, 1.5f, 0, &dir), "outside the cube");
	// seen from a corner, three faces show: each picks itself in its middle
	float[9] tilted = meshes::looking_from({ 1, 1, 1 }).rot;
	foreach (face : (CubeFace[3]){ FRONT, RIGHT, TOP })
	{
		float[3] c = meshes::cube_project(tilted, meshes::to_float3(face.normal()));
		assert(meshes::cube_pick(tilted, c[0], c[1], &dir) && dir == face.normal(), "%s picks itself: %s", face, dir);
	}
	assert(CubeFace.BACK.facing(tilted) < 0, "the back is hidden");
}

fn void preview_all_merges_models() @test
{
	Mesh a = textured_quad(false);
	defer a.free();
	Mesh b = textured_quad(true);
	defer b.free();
	b.attach_map("t.dds", NORMAL, one_pixel(128, 128, 255));
	for (sz i = 0; i < b.pos.len(); i += 3) b.pos[i] += 5;   // stands to the side
	Mesh all;
	all.init(mem);
	defer all.free();
	all.append(&a);
	all.append(&b);
	assert(all.vertex_count() == 8 && all.triangle_count() == 4 && all.parts.len() == 2, "both: %d vertices, %d triangles", all.vertex_count(), all.triangle_count());
	assert(all.parts[1].first_tri == 2 && all.tris[6] == 4, "the second's triangles follow, on its own vertices");
	assert(all.parts[1].image == 1 && all.images.len() == 3, "its texture follows the first's");
	assert(all.parts[1].normal_map == 3 && all.parts[1].map(NORMAL) == 3, "its normal map too");
	assert(all.pos[12] == 4, "where it stands: %s", all.pos[12]);
	all.compute_shading();
	meshes::Bounds bb = meshes::bounds(&all);
	char[] px = mem::new_array(char, 40 * 40 * 4);
	defer free(px);
	meshes::render_rect(&all, &bb, meshes::default_view(), 40, 40, px, { 1, 1, 1 }, 1, LIT);
}

fn void textures_are_looked_for_in_each_folder() @test
{
	assert(meshes::archive_dir("C:\\Mod;D:\\Game\\Data") == "D:\\Game\\Data", "archives: the last folder");
	assert(meshes::archive_dir("D:\\Game\\Data") == "D:\\Game\\Data", "one folder");
	String mod = "build/lookup_test/mod";
	String game = "build/lookup_test/game";
	defer meshes::forget_texture_index();   // the game folder's archives were indexed (none)
	(void)path::mkdir("build/lookup_test/mod/textures", true);
	(void)path::mkdir("build/lookup_test/game/textures", true);
	file::save("build/lookup_test/game/textures/a.dds", "game")!!;
	file::save("build/lookup_test/game/textures/b.dds", "game")!!;
	file::save("build/lookup_test/mod/textures/a.dds", "mod")!!;
	String dirs = string::tformat("%s;%s", mod, game);
	assert((String)meshes::find_file("textures\\a.dds", dirs, null)!! == "mod", "the project's own first");
	assert((String)meshes::find_file("textures\\b.dds", dirs, null)!! == "game", "then the game's");
	if (try meshes::find_file("textures\\c.dds", dirs, null)) assert(false, "nowhere: not found");

	// a project's own files, by the paths they have in it, wherever they are on disk, first
	file::save("build/lookup_test/elsewhere.dds", "project")!!;
	meshes::set_project_files({ "Textures/Armor/A.dds", "textures\\b.dds" }, { "build/lookup_test/elsewhere.dds", "build/lookup_test/missing.dds" });
	defer meshes::clear_project_files();
	String project = string::tformat("%s;%s;%s", meshes::PROJECT_FILES, mod, game);
	assert((String)meshes::find_file("textures\\armor\\a.dds", project, null)!! == "project", "a staged texture under its archive path");
	assert((String)meshes::find_file("textures\\a.dds", project, null)!! == "mod", "not staged: the mod folder's");
	assert((String)meshes::find_file("textures\\b.dds", project, null)!! == "game", "staged but gone from disk: on to the folders");
	assert(meshes::archive_dir(meshes::PROJECT_FILES) == "", "a project's files have no archives");
	(void)file::delete("build/lookup_test/elsewhere.dds");
	(void)file::delete("build/lookup_test/game/textures/a.dds");
	(void)file::delete("build/lookup_test/game/textures/b.dds");
	(void)file::delete("build/lookup_test/mod/textures/a.dds");
}
