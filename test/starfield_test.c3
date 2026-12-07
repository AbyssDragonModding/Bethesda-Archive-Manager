module bam_starfield_tests;
import std::io, std::collections::list, std::math;
import bam::meshes, bam::formats::bin;

// ---------------------------------------------------------------- building small Starfield files

fn bin::Writer writer()
{
	bin::Writer w;
	w.init(tmem);
	return w;
}

fn void f32(bin::Writer* w, float f) => w.u32(bitcast(f, uint));

fn void sized(bin::Writer* w, String s)
{
	w.u32((uint)s.len);
	w.bytes(s);
}

fn void export_string(bin::Writer* w, String s)
{
	w.u8((char)(s.len + 1));
	w.bytes(s);
	w.u8(0);
}

<* NiObjectNET + NiAVObject of a Starfield file. *>
fn void av(bin::Writer* w, float[3] t, uint flags = 0)
{
	w.u32(uint::max);      // name
	w.u32(0);              // extra data
	w.u32(uint::max);      // controller
	w.u32(flags);
	foreach (v : t) f32(w, v);
	foreach (float v : { 1, 0, 0, 0, 1, 0, 0, 0, 1 }) f32(w, v);
	f32(w, 1);
	w.u32(uint::max);      // collision
}

<* A NIF 20.2.0.7 file of BS version 172, with a string table. *>
fn char[] starfield_nif(String[] types, ushort[] type_of, char[][] blocks, String[] strings, uint bsver = 172)
{
	bin::Writer w = writer();
	w.bytes("Gamebryo File Format, Version 20.2.0.7\n");
	w.u32(0x14020007);
	w.u8(1);
	w.u32(12);
	w.u32((uint)blocks.len);
	w.u32(bsver);
	export_string(&w, "");
	if (bsver > 130) w.u32(3);
	if (bsver < 131) export_string(&w, "");
	export_string(&w, "");
	export_string(&w, "");
	w.u16((ushort)types.len);
	foreach (t : types) sized(&w, t);
	foreach (t : type_of) w.u16(t);
	foreach (b : blocks) w.u32((uint)b.len);
	w.u32((uint)strings.len);
	w.u32(64);
	foreach (s : strings) sized(&w, s);
	w.u32(0);              // groups
	foreach (b : blocks) w.bytes(b);
	w.u32(1);
	w.u32(0);
	return w.view();
}

<* A .mesh file: one triangle, (0,0,0) (2,0,0) (0,2,0) with scale 2, UVs (0,0) (1,0) (0,1); `colored`: BGRA vertex colours. *>
fn char[] mesh_file(bool colored = false)
{
	bin::Writer w = writer();
	w.u32(2);              // version
	w.u32(3);
	foreach (ushort i : { 0, 1, 2 }) w.u16(i);
	f32(&w, 2);            // scale
	w.u32(0);              // weights per vertex
	w.u32(3);
	foreach (ushort v : { 0, 0, 0,  32767, 0, 0,  0, 32767, 0 }) w.u16(v);
	w.u32(3);
	foreach (ushort h : { 0, 0,  0x3C00, 0,  0, 0x3C00 }) w.u16(h);
	w.u32(0);              // second UVs
	if (colored)
	{
		w.u32(3);
		for (int i = 0; i < 3; i++) w.bytes((char[]){ 10, 20, 30, 40 });   // B, G, R, A
	}
	else
	{
		w.u32(0);          // colours
	}
	return w.view();
}

<* NiNode (moved up 10) → BSGeometry → BSLightingShaderProperty named after the material. *>
fn char[] starfield_model(bool inline_data)
{
	bin::Writer root = writer();
	av(&root, { 0, 0, 10 });
	root.u32(1);
	root.u32(1);
	bin::Writer geom = writer();
	av(&geom, { 0, 0, 0 }, inline_data ? 0x200 : 0);
	geom.zeros(16 + 24);
	geom.u32(uint::max);   // skin
	geom.u32(2);           // shader
	geom.u32(uint::max);   // alpha
	geom.u8(1);
	if (inline_data)
	{
		geom.bytes(mesh_file());
	}
	else
	{
		geom.u32(3);
		geom.u32(3);
		geom.u32(0);
		sized(&geom, "AB12\\CD34");
	}
	for (int i = 0; i < 3; i++) geom.u8(0);
	bin::Writer shader = writer();
	shader.u32(0);         // name: the material
	shader.u32(0);
	shader.u32(uint::max);
	return starfield_nif({ "NiNode", "BSGeometry", "BSLightingShaderProperty" }, { 0, 1, 2 },
		{ root.view(), geom.view(), shader.view() }, { "Materials\\Test\\Crate01.mat" });
}

fn char[]? test_geometry(void* ctx, String path)
{
	int* asked = ctx;
	(*asked)++;
	if (path != "geometries\\ab12\\cd34.mesh") return io::FILE_NOT_FOUND~;
	return mesh_file();
}

fn char[]? no_geometry(void* ctx, String path) => io::FILE_NOT_FOUND~;

fn bool near(float a, float b) => math::abs(a - b) < 1e-3f;

fn void assert_vertex(Mesh* m, sz i, float x, float y, float z)
{
	assert(near(m.pos[i * 3], x) && near(m.pos[i * 3 + 1], y) && near(m.pos[i * 3 + 2], z),
		"vertex %d: %s %s %s", i, m.pos[i * 3], m.pos[i * 3 + 1], m.pos[i * 3 + 2]);
}

// ---------------------------------------------------------------- the models

fn void reads_starfield_models_with_mesh_files() @test
{
	int asked;
	Mesh m = meshes::load(starfield_model(false), mem, &test_geometry, &asked)!!;
	defer m.free();
	assert(asked == 1, "the .mesh file is asked for once (%d)", asked);
	assert(m.shapes == 1 && m.vertex_count() == 3 && m.triangle_count() == 1, "%d shapes, %d triangles", m.shapes, m.triangle_count());
	assert(!m.partial);
	assert_vertex(&m, 0, 0, 0, 10);
	assert_vertex(&m, 1, 2, 0, 10);       // 32767 × scale 2 / 32767, moved by the node
	assert_vertex(&m, 2, 0, 2, 10);
	assert(near(m.uv[2], 1) && near(m.uv[5], 1));
	assert(m.parts[0].material == "Materials\\Test\\Crate01.mat", "material: %s", m.parts[0].material);
	assert(m.parts[0].texture == "" && m.parts[0].key() == m.parts[0].material, "a Starfield part is known by its material");
	assert(meshes::texture_count(&m) == 1);
}

fn char[]? colored_geometry(void* ctx, String path) => mesh_file(true);

<* A .mesh file's vertex colours are kept (as RGBA), but unused until the material says how. *>
fn void reads_starfield_vertex_colours() @test
{
	Mesh m = meshes::load(starfield_model(false), mem, &colored_geometry, null)!!;
	defer m.free();
	assert(m.col.len() == 12, "%d", m.col.len());
	assert(m.col[0] == 30 && m.col[1] == 20 && m.col[2] == 10 && m.col[3] == 40, "BGRA → RGBA: %s", m.col.array_view());
	assert(m.parts[0].vertex_use == NONE, "not used yet");
	m.set_vertex_use("Materials\\Test\\Crate01.mat", LERP);
	assert(m.parts[0].vertex_use == LERP && m.parts[0].material_tint);
}

<*
 A material's first layer takes the vertex colours as its tint when its
 material object's ParamBool 0 says so; "Lerp" unless its colour type (here
 inherited from a template) says "Multiply".
*>
fn void reads_a_materials_vertex_tint() @test
{
	bin::Writer yes = writer();
	yes.u16(0);
	yes.u8(1);
	yes.u16(0xFFFF);
	bin::Writer yes_obj = writer();
	yes_obj.u8(1);
	char[] db_data = material_db(
		{
			{ "materials\\test\\multiply.mat", 1, 0 },
			{ "", 2, 0 },
			{ "", 3, 10 },
			{ "", 10, 0 },
			{ "materials\\test\\lerp.mat", 4, 0 },
			{ "", 5, 0 },
			{ "", 6, 0 },
			{ "materials\\test\\plain.mat", 7, 0 },
			{ "", 8, 0 },
			{ "", 9, 0 },
		},
		{
			{ 1, 0, "BSMaterial::LayerID", id_diff(2), true },
			{ 2, 0, "BSMaterial::MaterialID", id_diff(3), true },
			{ 3, 0, "BSMaterial::ParamBool", yes.view(), true },
			{ 10, 0, "BSMaterial::MaterialOverrideColorTypeComponent", string_value("Multiply", false), false },
			{ 4, 0, "BSMaterial::LayerID", id_diff(5), true },
			{ 5, 0, "BSMaterial::MaterialID", id_diff(6), true },
			{ 6, 0, "BSMaterial::ParamBool", yes_obj.view(), false },
			{ 7, 0, "BSMaterial::LayerID", id_diff(8), true },
			{ 8, 0, "BSMaterial::MaterialID", id_diff(9), true },
			{ 9, 1, "BSMaterial::ParamBool", yes_obj.view(), false },   // not ParamBool 0
		});
	meshes::MaterialDb db = meshes::load_material_db(db_data, mem)!!;
	defer db.free();
	assert(db.vertex_tint_mode("materials\\test\\multiply.mat")!! == MULTIPLY);
	assert(db.vertex_tint_mode("materials\\test\\lerp.mat")!! == LERP);
	assert(db.vertex_tint_mode("materials\\test\\plain.mat")!! == NONE);
}

fn void db_string(bin::Writer* w, String s)
{
	w.u16((ushort)(s.len + 1));
	w.bytes(s);
	w.u8(0);
}

<* A material's alpha, decal and effect settings, inherited from a template, as NifSkope uses them. *>
fn void reads_a_materials_alpha_settings() @test
{
	// AlphaSettingsComponent (OBJT): opacity, test at 0.5, its blender takes the vertex colours' green
	bin::Writer alpha = writer();
	alpha.u8(1);
	f32(&alpha, 0.5f);
	db_string(&alpha, "MATERIAL_LAYER_0");
	db_string(&alpha, "Linear");
	alpha.u8(0);
	alpha.u8(1);
	db_string(&alpha, "Green");
	alpha.u32(0);                   // OpacityUVStream → ID
	foreach (float f : { 0.5f, 0.05f, 0.5f, 0 }) f32(&alpha, f);
	alpha.u8(0);
	// DecalSettingsComponent (OBJT) of a template: a decal at half alpha, added
	bin::Writer decal = writer();
	decal.u8(1);
	f32(&decal, 0.5f);
	decal.u32(0xFFFFFFFF);
	decal.u8(0);
	decal.u8(0);
	decal.u8(0);                    // ProjectedDecalSetting: UseParallaxOcclusionMapping,
	db_string(&decal, "");          //   SurfaceHeightMap,
	f32(&decal, 1);                 //   ParallaxOcclusionScale,
	decal.u8(0);                    //   ParallaxOcclusionShadows,
	decal.u8(8);                    //   MaxParralaxOcclusionSteps,
	db_string(&decal, "Undefined"); //   RenderLayer,
	decal.u8(0);                    //   UseGBufferNormals
	db_string(&decal, "Additive");
	decal.u8(0);
	// its child's DIFF: alpha 0.25 (field 1), the rest inherited
	bin::Writer decal_diff = writer();
	decal_diff.u16(1);
	f32(&decal_diff, 0.25f);
	decal_diff.u16(0xFFFF);
	// EffectSettingsComponent (DIFF): VertexColorBlend (6), MaterialOverallAlpha 0.5 (20)
	bin::Writer effect = writer();
	effect.u16(6);
	effect.u8(1);
	effect.u16(20);
	f32(&effect, 0.5f);
	effect.u16(0xFFFF);
	char[] db_data = material_db(
		{
			{ "materials\\test\\cutout.mat", 1, 0 },
			{ "materials\\test\\decal.mat", 2, 3 },
			{ "", 3, 0 },
			{ "materials\\test\\effect.mat", 4, 0 },
			{ "materials\\test\\deferred.mat", 5, 0 },
			{ "materials\\test\\plain.mat", 6, 0 },
		},
		{
			{ 1, 0, "BSMaterial::AlphaSettingsComponent", alpha.view(), false },
			{ 3, 0, "BSMaterial::DecalSettingsComponent", decal.view(), false },
			{ 2, 0, "BSMaterial::DecalSettingsComponent", decal_diff.view(), true },
			{ 4, 0, "BSMaterial::EffectSettingsComponent", effect.view(), true },
			{ 4, 0, "BSMaterial::ShaderRouteComponent", string_value("Effect", false), false },
			{ 5, 0, "BSMaterial::EffectSettingsComponent", effect.view(), true },
		});
	meshes::MaterialDb db = meshes::load_material_db(db_data, mem)!!;
	defer db.free();

	meshes::MaterialAlpha a = db.starfield_alpha("materials\\test\\cutout.mat")!!;
	assert(a.starfield && a.test && a.ref == 128 && !a.blend && a.vertex_channel == 2, "cut out at 0.5, alpha × green: %s", a);
	a = db.starfield_alpha("materials\\test\\decal.mat")!!;
	assert(a.blend && a.add && !a.test && near(a.transparency, 0.75f) && !a.vertex_channel, "an added decal at the child's alpha: %s", a);
	a = db.starfield_alpha("materials\\test\\effect.mat")!!;
	assert(a.blend && !a.add && a.test && a.ref == 2 && a.vertex_blend && a.vertex_channel == 4 && near(a.transparency, 0.5f), "an effect blending its vertex colours: %s", a);
	a = db.starfield_alpha("materials\\test\\deferred.mat")!!;
	assert(!a.blend && !a.test && !a.vertex_blend, "effect settings on the deferred route: not an effect: %s", a);
	a = db.starfield_alpha("materials\\test\\plain.mat")!!;
	assert(a.starfield && !a.blend && !a.test && !a.vertex_channel, "nothing said: solid: %s", a);
}

fn void reads_starfield_inline_geometry() @test
{
	Mesh m = meshes::load(starfield_model(true), mem)!!;
	defer m.free();
	assert(m.triangle_count() == 1 && !m.partial, "the shape's own mesh data (flag 0x200) needs no .mesh file");
	assert_vertex(&m, 1, 2, 0, 10);
}

fn void starfield_shapes_without_their_mesh_files() @test
{
	Mesh m = meshes::load(starfield_model(false), mem)!!;
	defer m.free();
	assert(m.triangle_count() == 0 && m.partial, "without a reader the shape is left out, and the model is partial");

	Mesh n = meshes::load(starfield_model(false), mem, &no_geometry, null)!!;
	defer n.free();
	assert(n.triangle_count() == 0 && n.partial && n.missing_geometry == 1);
}

fn void mesh_file_paths() @test
{
	assert(meshes::mesh_file_path("27DB\\5A09") == "geometries\\27db\\5a09.mesh");
	assert(meshes::mesh_file_path("geometries/27db/5a09.mesh") == "geometries\\27db\\5a09.mesh");
	assert(meshes::normalize_material_path("Data\\Materials\\A\\B.mat") == "materials\\a\\b.mat");
	assert(meshes::normalize_material_path("a/b.MAT") == "materials\\a\\b.mat");
}

fn void bethesda_crc() @test
{
	// the resource ID of materials\setdressing\airpurifier\airpurifier01.mat, as Starfield's database has it
	assert(meshes::bethesda_crc("airpurifier01") == 0xe36c5614, "%x", meshes::bethesda_crc("airpurifier01"));
	assert(meshes::bethesda_crc("materials\\setdressing\\airpurifier") == 0x90f907e0);
}

// ---------------------------------------------------------------- a component database (.cdb)

struct Db
{
	bin::Writer w;
	DString strings;
}

fn uint Db.str(&self, String s)
{
	String all = self.strings.str_view();
	sz at = 0;
	while (at < all.len)
	{
		sz end = at;
		while (all[end]) end++;
		if (all[at:end - at] == s) return (uint)at;
		at = end + 1;
	}
	uint o = (uint)self.strings.len();
	self.strings.append(s);
	self.strings.append('\0');
	return o;
}

fn void chunk(bin::Writer* w, String tag, char[] data)
{
	w.bytes(tag);
	w.u32((uint)data.len);
	w.bytes(data);
}

struct Obj
{
	String path;   // "" none: not a material file
	uint id;
	uint parent;
}

struct Comp
{
	uint object;
	ushort index;
	String type;
	char[] data;   // after the type
	bool diff;
}

fn char[] id_diff(uint id)
{
	bin::Writer w = writer();
	w.u16(0);
	w.u16(0);
	w.u32(id);
	w.u16(0xFFFF);
	w.u16(0xFFFF);
	return w.view();
}

fn char[] string_value(String s, bool diff)
{
	bin::Writer w = writer();
	if (diff) w.u16(0);
	w.u16((ushort)(s.len + 1));
	w.bytes(s);
	w.u8(0);
	if (diff) w.u16(0xFFFF);
	return w.view();
}

fn char[] material_db(Obj[] objects, Comp[] comps)
{
	DString strings = dstring::temp();
	Db db = { .strings = strings };
	uint t_index = db.str("BSComponentDB2::DBFileIndex");
	uint t_objects = db.str("BSComponentDB2::DBFileIndex::ObjectInfo");
	uint t_comps = db.str("BSComponentDB2::DBFileIndex::ComponentInfo");
	foreach (c : comps) db.str(c.type);

	bin::Writer data = writer();
	bin::Writer b = writer();
	b.u32(t_index);
	b.u8(0);
	chunk(&data, "OBJT", b.view());
	b = writer();
	b.u32(t_objects);
	b.u32((uint)objects.len);
	foreach (o : objects)
	{
		String p = meshes::normalize_material_path(o.path.len ? o.path : "x\\none.dds");
		sz slash = p.rindex_of_char('\\')!!;
		String name = p[slash + 1..];
		b.u32(meshes::bethesda_crc(name[:name.rindex_of_char('.')!!]));
		b.u32(o.path.len ? 0x0074616D : 0x12345678);
		b.u32(meshes::bethesda_crc(p[:slash]));
		b.u32(o.id);
		b.u32(o.parent);
		b.zeros(12);
		b.u8(1);
	}
	chunk(&data, "LIST", b.view());
	b = writer();
	b.u32(t_comps);
	b.u32((uint)comps.len);
	foreach (c : comps)
	{
		b.u32(c.object);
		b.u16(c.index);
		b.u16(0);
	}
	chunk(&data, "LIST", b.view());
	foreach (c : comps)
	{
		b = writer();
		b.u32(db.str(c.type));
		b.bytes(c.data);
		chunk(&data, c.diff ? "DIFF" : "OBJT", b.view());
	}

	bin::Writer w = writer();
	bin::Writer h = writer();
	h.u32(4);
	h.u32(0);
	chunk(&w, "BETH", h.view());
	chunk(&w, "STRT", db.strings.str_view());
	h = writer();
	h.u32(0);
	chunk(&w, "TYPE", h.view());
	w.bytes(data.view());
	return w.view();
}

fn char[] test_db()
{
	bin::Writer id3 = writer();
	id3.u32(3);
	bin::Writer normal = writer();
	normal.u16(11);
	normal.bytes("normal.dds\0");
	// a flat colour: Color → Value → x, y, z (no Enabled: a template decides)
	bin::Writer red = writer();
	red.u16(1);
	red.u16(0);
	red.u16(0);
	f32(&red, 1);
	red.u16(1);
	f32(&red, 0);
	red.u16(2);
	f32(&red, 0);
	red.u16(0xFFFF);
	red.u16(0xFFFF);
	red.u16(0xFFFF);
	return material_db(
		{
			{ "Materials\\Test\\Crate01.mat", 1, 0 },
			{ "", 2, 0 },
			{ "", 3, 0 },
			{ "", 4, 5 },
			{ "", 5, 0 },     // a template texture set: its colour texture is inherited
			{ "materials\\test\\flat.mat", 6, 0 },
			{ "", 7, 0 },
			{ "", 8, 0 },
			{ "", 9, 0 },
		},
		{
			{ 1, 0, "BSMaterial::LayerID", id_diff(2), true },
			{ 2, 0, "BSMaterial::MaterialID", id3.view(), false },
			{ 3, 0, "BSMaterial::TextureSetID", id_diff(4), true },
			{ 5, 0, "BSMaterial::MRTextureFile", string_value("Data\\Textures\\test\\crate01_color.dds", true), true },
			{ 4, 1, "BSMaterial::MRTextureFile", normal.view(), false },
			{ 4, 0, "BSComponentDB::CTName", string_value("ignored", true), true },
			{ 6, 0, "BSMaterial::LayerID", id_diff(7), true },
			{ 7, 0, "BSMaterial::MaterialID", id_diff(8), true },
			{ 8, 0, "BSMaterial::TextureSetID", id_diff(9), true },
			{ 9, 0, "BSMaterial::TextureReplacement", red.view(), true },
		});
}

fn void reads_material_databases() @test
{
	char[] data = test_db();
	meshes::MaterialDb db = meshes::load_material_db(data, mem)!!;
	defer db.free();
	assert(db.has("materials\\test\\crate01.mat"));
	String color = db.color_texture("Materials\\Test\\Crate01.mat")!!;
	assert(color == "Data\\Textures\\test\\crate01_color.dds", "material → layer → material → texture set → its parent's colour: %s", color);
	assert(@catch(db.color_texture("materials\\test\\missing.mat")));
	assert(@catch(db.color_texture("materials\\test\\flat.mat")), "the flat material has no colour texture");
	char[4] flat = db.flat_color("materials\\test\\flat.mat")!!;
	assert(flat[0] == 255 && flat[1] == 0 && flat[2] == 0 && flat[3] == 255, "%s %s %s %s", flat[0], flat[1], flat[2], flat[3]);

	List{String} all;
	all.init(tmem);
	db.all_textures("materials\\test\\crate01.mat", &all, tmem);
	assert(all.len() == 1, "the preview's database keeps only colour textures");

	meshes::MaterialDb full = meshes::load_material_db(data, mem, all_slots: true)!!;
	defer full.free();
	List{String} every;
	every.init(tmem);
	full.all_textures("materials\\test\\crate01.mat", &every, tmem);
	assert(every.len() == 2 && every[0] == "Data\\Textures\\test\\crate01_color.dds" && every[1] == "normal.dds", "%d textures", every.len());

	assert(@catch(meshes::load_material_db("not a database", mem)));
}

const String MAT_JSON = `{
  "Objects": [
    {
      "Components": [
        { "Data": { "ID": "res:00000001:00000002:00000000" }, "Index": 0, "Type": "BSMaterial::LayerID" }
      ],
      "Parent": "materials\\layered\\root\\layeredmaterials.mat"
    },
    {
      "Components": [
        { "Data": { "FileName": "Data\\Textures\\mod\\other_normal.dds" }, "Index": 1, "Type": "BSMaterial::MRTextureFile" },
        { "Data": { "FileName": "Data\\Textures\\mod\\box_color.dds" }, "Index": 0, "Type": "BSMaterial::MRTextureFile" }
      ],
      "ID": "res:00000003:00000002:00000000",
      "Parent": "materials\\layered\\root\\texturesets.mat"
    },
    {
      "Components": [
        { "Data": { "ID": "res:00000003:00000002:00000000" }, "Index": 0, "Type": "BSMaterial::TextureSetID" }
      ],
      "ID": "res:00000004:00000002:00000000",
      "Parent": "materials\\layered\\root\\materials.mat"
    },
    {
      "Components": [
        { "Data": { "ID": "res:00000004:00000002:00000000" }, "Index": 0, "Type": "BSMaterial::MaterialID" }
      ],
      "ID": "res:00000001:00000002:00000000",
      "Parent": "materials\\layered\\root\\layers.mat"
    }
  ],
  "Version": 1
}`;

fn void reads_mat_files() @test
{
	String color = meshes::mat_file_color(MAT_JSON)!!;
	assert(color == "Data\\Textures\\mod\\box_color.dds", "the first layer's colour texture: %s", color);
	List{String} all;
	all.init(tmem);
	meshes::mat_file_textures(MAT_JSON, &all, tmem)!!;
	assert(all.len() == 2 && all[0] == "Data\\Textures\\mod\\box_color.dds", "the colour first, then the rest");
	assert(@catch(meshes::mat_file_color("{ not json")));
}

fn void reads_bgsm_textures() @test
{
	bin::Writer w = writer();
	w.bytes("BGSM");
	w.u32(2);
	w.zeros(40);
	sized(&w, "Armor\\Iron\\Iron_d.dds\0");
	sized(&w, "\0");
	sized(&w, "Armor\\Iron\\Iron_n.DDS\0");
	w.zeros(9);
	List{String} found;
	found.init(tmem);
	meshes::bgsm_textures(w.view(), &found, tmem);
	assert(found.len() == 2 && found[0] == "Armor\\Iron\\Iron_d.dds" && found[1] == "Armor\\Iron\\Iron_n.DDS", "%d found", found.len());
}

// ---------------------------------------------------------------- a model's files, for extraction

struct FakeFiles
{
	String[] paths;
	String[] contents;   // "" for a file that is only there
}

fn bool fake_exists(void* ctx, String path)
{
	FakeFiles* f = ctx;
	foreach (p : f.paths) if (p == path) return true;
	return false;
}

fn char[]? fake_read(void* ctx, String path)
{
	FakeFiles* f = ctx;
	foreach (i, p : f.paths) if (p == path) return (char[])f.contents[i];
	return io::FILE_NOT_FOUND~;
}

fn char[] bgsm_file(String[] textures)
{
	bin::Writer w = writer();
	w.bytes("BGSM");
	w.u32(2);
	w.zeros(30);
	foreach (t : textures)
	{
		w.u32((uint)t.len + 1);
		w.bytes(t);
		w.u8(0);
	}
	return w.view();
}

fn bool has(List{String}* l, String s)
{
	foreach (x : *l) if (x == s) return true;
	return false;
}

fn void collects_a_fallout4_models_files() @test
{
	bin::Writer root = writer();
	root.zeros(8);
	bin::Writer lighting = writer();
	lighting.u32(1);                         // shader type (before Fallout 76)
	lighting.u32(0);                         // name: the material
	lighting.zeros(16);
	bin::Writer set = writer();
	set.u32(3);
	sized(&set, "Armor\\Iron\\Iron_d.dds");
	sized(&set, "");
	sized(&set, "Textures/Armor/Iron/Iron_n.dds");
	bin::Writer effect = writer();
	effect.u32(1);
	effect.zeros(12);
	sized(&effect, "Effects\\Glow.dds");
	char[] model = starfield_nif({ "NiNode", "BSLightingShaderProperty", "BSShaderTextureSet", "BSEffectShaderProperty" }, { 0, 1, 2, 3 },
		{ root.view(), lighting.view(), set.view(), effect.view() }, { "Materials\\Armor\\Iron.BGSM", "Glow" }, bsver: 130);

	List{String} refs;
	refs.init(tmem);
	meshes::model_references(model, &refs, tmem)!!;
	assert(refs.len() == 4, "%d references", refs.len());
	assert(has(&refs, "textures\\armor\\iron\\iron_d.dds") && has(&refs, "textures\\armor\\iron\\iron_n.dds"));
	assert(has(&refs, "textures\\effects\\glow.dds") && has(&refs, "materials\\armor\\iron.bgsm"));

	char[] bgsm = bgsm_file({ "Armor\\Iron\\Iron_d.dds", "Armor\\Iron\\Iron_s.dds" });
	FakeFiles files = {
		{ "textures\\armor\\iron\\iron_d.dds", "textures\\armor\\iron\\iron_n.dds", "materials\\armor\\iron.bgsm", "textures\\armor\\iron\\iron_s.dds" },
		{ "", "", (String)bgsm, "" },
	};
	meshes::RelatedSource src = { &files, &fake_exists, &fake_read, "" };
	List{String} found;
	List{String} missing;
	found.init(tmem);
	missing.init(tmem);
	meshes::related_files(model, &src, &found, &missing, tmem)!!;
	assert(found.len() == 4, "%d found", found.len());
	assert(has(&found, "materials\\armor\\iron.bgsm") && has(&found, "textures\\armor\\iron\\iron_s.dds"), "the material's own textures come along");
	assert(missing.len() == 1 && missing[0] == "textures\\effects\\glow.dds", "what can't be found is told");
}

// ---------------------------------------------------------------- Fallout 76: materials instead of texture sets

const String FO76_MATERIAL = "C:\\projects\\Fallout4\\Build\\PC\\Data\\materials\\SetDressing\\Greebs\\Greebs02.BGSM";

<* A Fallout 76 model: one triangle whose lighting shader only names a .bgsm (the block stops after its name). *>
fn char[] fallout76_model()
{
	bin::Writer root = writer();
	av(&root, { 0, 0, 0 });
	root.u32(1);
	root.u32(1);
	bin::Writer shape = writer();
	av(&shape, { 0, 0, 0 });
	shape.zeros(16 + 24);                    // bounding sphere and box
	shape.u32(uint::max);                    // skin
	shape.u32(2);                            // shader
	shape.u32(uint::max);                    // alpha
	shape.u64(2 | 1ul << 44);                // 8 bytes a vertex: half3 + half
	shape.u32(1);
	shape.u16(3);
	shape.u32(3 * 8 + 6);
	foreach (ushort h : { 0, 0, 0, 0,  0x3C00, 0, 0, 0,  0, 0x3C00, 0, 0 }) shape.u16(h);
	shape.u16(0);
	shape.u16(1);
	shape.u16(2);
	bin::Writer lighting = writer();
	lighting.u32(0);                         // name: the material
	lighting.u32(0);                         // extra data
	lighting.u32(uint::max);                 // controller
	return starfield_nif({ "NiNode", "BSTriShape", "BSLightingShaderProperty" }, { 0, 1, 2 },
		{ root.view(), shape.view(), lighting.view() }, { FO76_MATERIAL }, bsver: 155);
}

fn void reads_fallout76_materials() @test
{
	char[] model = fallout76_model();
	Mesh m = meshes::load(model, mem)!!;
	defer m.free();
	assert(m.triangle_count() == 1);
	assert(m.parts.len() == 1 && m.parts[0].texture == "" && m.parts[0].material == FO76_MATERIAL, "the shape keeps its material");
	assert(meshes::is_bgsm(m.parts[0].material));
	assert(meshes::normalize_material_path(FO76_MATERIAL) == "materials\\setdressing\\greebs\\greebs02.bgsm", "the path where the file was made is cut");

	List{String} refs;
	refs.init(tmem);
	meshes::model_references(model, &refs, tmem)!!;
	assert(refs.len() == 1 && refs[0] == "materials\\setdressing\\greebs\\greebs02.bgsm", "%d references", refs.len());
}

fn char[] bgsm_with(uint version, sz header, String[] textures)
{
	bin::Writer w = writer();
	w.bytes("BGSM");
	w.u32(version);
	w.zeros(header - 8);
	foreach (t : textures)
	{
		w.u32((uint)t.len + 1);
		w.bytes(t);
		w.u8(0);
	}
	w.zeros(40);
	return w.view();
}

fn void finds_a_materials_colour_texture() @test
{
	assert(meshes::bgsm_color(bgsm_with(22, 60, { "setdressing/greebs/greebs01_d.dds", "setdressing/greebs/greebs01_n.dds" }))!! == "setdressing/greebs/greebs01_d.dds", "Fallout 76");
	assert(meshes::bgsm_color(bgsm_with(2, 63, { "Armor/Iron_d.dds", "Armor/Iron_n.dds" }))!! == "Armor/Iron_d.dds", "Fallout 4");
	assert(meshes::bgsm_color(bgsm_with(22, 60, { "", "Armor/Iron_n.dds" }))!! == "", "no colour texture");
	assert(meshes::bgsm_color(bgsm_with(2, 38, { "Armor\\Iron\\Iron_n.dds", "Armor\\Iron\\Iron_d.dds" }))!! == "Armor\\Iron\\Iron_d.dds", "another layout: the first texture that isn't a normal map");
	assert(@catch(meshes::bgsm_color((char[])"not a material file at all, but long enough to be read by it".tcopy())), "not a material file");
}

fn void collects_a_starfield_models_files() @test
{
	char[] model = starfield_model(false);
	List{String} refs;
	refs.init(tmem);
	meshes::model_references(model, &refs, tmem)!!;
	assert(refs.len() == 2 && has(&refs, "geometries\\ab12\\cd34.mesh") && has(&refs, "materials\\test\\crate01.mat"), "%d references", refs.len());

	// a mod's .mat file: it comes along with its textures
	FakeFiles files = {
		{ "geometries\\ab12\\cd34.mesh", "materials\\test\\crate01.mat", "textures\\mod\\box_color.dds" },
		{ "", MAT_JSON, "" },
	};
	meshes::RelatedSource src = { &files, &fake_exists, &fake_read, "" };
	List{String} found;
	List{String} missing;
	found.init(tmem);
	missing.init(tmem);
	meshes::related_files(model, &src, &found, &missing, tmem)!!;
	assert(found.len() == 3 && has(&found, "textures\\mod\\box_color.dds"), "%d found", found.len());
	assert(missing.len() == 1 && missing[0] == "textures\\mod\\other_normal.dds");
}

fn void finds_a_materials_normal_map() @test
{
	char[] f = bgsm_with(22, 60, { "x/a_d.dds", "x/a_n.dds", "x/a_s.dds" });
	assert(meshes::bgsm_slot(f, 1)!! == "x/a_n.dds");
	assert(meshes::bgsm_slot(f, 2)!! == "x/a_s.dds");
	assert(meshes::bgsm_slot(bgsm_with(2, 63, { "x/a_d.dds", "" }), 1)!! == "", "an empty slot");
}

fn void reads_a_materials_alpha() @test
{
	char[] glass = bgsm_with(2, 63, { "Glass/glass_d.dds" });
	glass[32] = 1;          // blended
	glass[41] = 100;        // test threshold
	glass[42] = 1;          // tested
	meshes::MaterialAlpha a = meshes::bgsm_alpha(glass)!!;
	assert(a.blend && a.test && a.ref == 100);
	meshes::MaterialAlpha solid = meshes::bgsm_alpha(bgsm_with(22, 60, { "a_d.dds" }))!!;
	assert(!solid.blend && !solid.test, "Fallout 76: the same place");

	// a .bgem (effect material) reads as a .bgsm does
	char[] effect = bgsm_with(2, 63, { "effects/glow.dds", "", "", "effects/glow_n.dds" });
	effect[0:4] = ((char[])"BGEM")[..];
	assert(meshes::bgsm_color(effect)!! == "effects/glow.dds", "an effect's base texture");
	assert(meshes::bgsm_slot(effect, 3)!! == "effects/glow_n.dds", "an effect's normal map");
	assert(@ok(meshes::bgsm_alpha(effect)));
	assert(@catch(meshes::bgsm_alpha((char[])"BGSX and some more bytes to make it long enough for the check ..".tcopy())), "not a material file");
}

fn void takes_alpha_from_the_material_file() @test
{
	Mesh m;
	m.init(mem);
	defer m.free();
	m.parts.push({ .tri_count = 0, .material = "materials/glass.bgsm".copy(mem), .alpha_test = true, .alpha_ref = 10, .image = -1 });
	m.parts.push({ .tri_count = 0, .texture = "glass_d.dds".copy(mem), .material = "materials/other.bgsm".copy(mem), .image = -1 });
	m.set_alpha("materials/glass.bgsm", { .blend = true });
	assert(m.parts[0].alpha_blend && !m.parts[0].alpha_test && m.parts[0].material_alpha, "the material's settings, not the model's");
	assert(!m.parts[1].alpha_blend && !m.parts[1].material_alpha, "other materials keep theirs");
}

<* A .bgem: `textures` empty texture slots, `gap` zero bytes, the six flags (falloff on), then colour, scale and falloff. *>
fn char[] bgem_with(uint version, sz header, uint textures, uint gap)
{
	bin::Writer w = writer();
	w.bytes("BGEM");
	w.u32(version);
	w.zeros(20);
	f32(&w, 0.5f);          // 28: alpha
	w.zeros(header - 32);
	for (uint i = 0; i < textures; i++)
	{
		w.u32(1);
		w.u8(0);
	}
	w.zeros(gap);
	foreach (char b : { 0, 1, 1, 0, 0, 0 }) w.u8(b);   // blood, effect lighting, falloff, ...
	foreach (float f : { 0.2f, 0.4f, 0.6f, 2, 0.9f, 0.3f, 1, 0 }) f32(&w, f);
	w.zeros(16);
	return w.view();
}

fn void reads_an_effect_materials_look() @test
{
	foreach (char[] data : { bgem_with(2, 63, 5, 0), bgem_with(22, 60, 10, 6) })
	{
		meshes::EffectMaterial e = meshes::bgem_effect(data)!!;
		assert(near(e.color[0], 0.4f) && near(e.color[1], 0.8f) && near(e.color[2], 1.2f), "colour × scale: %s", e.color);
		assert(near(e.color[3], 0.5f), "the material's alpha");
		assert(e.falloff && near(e.falloff_params[0], 0.9f) && near(e.falloff_params[1], 0.3f) && near(e.falloff_params[2], 1) && near(e.falloff_params[3], 0));
	}
	// version 22's layout found even when the file says otherwise
	assert(@ok(meshes::bgem_effect(bgem_with(15, 60, 10, 6))));
	assert(@catch(meshes::bgem_effect(bgsm_with(2, 63, { "a_d.dds" }))), "a .bgsm is no effect");
}
