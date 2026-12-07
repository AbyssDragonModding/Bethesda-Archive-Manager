<*
 Reads the shapes of a .nif model, for the preview: every triangle of every
 visible shape, placed where the model's nodes put it, with its diffuse
 texture's path. Nothing else (no lighting materials, collision or animation).

 Read: the NIF 20.2.0.7 files of Fallout 3 / New Vegas (BS version 34),
 Skyrim (83), Skyrim Special Edition (100), Fallout 4 (130) and Fallout 76
 (155). Their header gives every block's type and size, so the blocks that
 don't matter here are skipped without being understood. The older files of
 Morrowind (4.0.0.2) and Oblivion (20.0.0.4/5, 10.x) give no sizes: see
 nif_old.c3.

 Starfield's .nif files (BS version 172 / 173) keep their shapes in
 separate .mesh files, read through a GeometryReader: see starfield.c3.

 Shapes:
 - NiTriShape / NiTriStrips and their kin (Morrowind to Skyrim):
   the vertices and triangles are in the NiTriShapeData / NiTriStripsData block.
 - BSTriShape and its kin (Skyrim SE, Fallout 4, Fallout 76): the vertices
   and triangles are in the block itself. A skinned Skyrim SE shape keeps
   them in its NiSkinPartition instead (and says it has none itself).
 Hidden nodes and shapes (flag bit 0: editor markers and the like) and
 RootCollisionNode (collision shapes) are left out.

 Each shape becomes a Part: its triangles, its diffuse texture's path (the
 first of its BSShaderTextureSet, or the texture of a BSEffectShaderProperty)
 and its NiAlphaProperty: whether it cuts out pixels (alpha test) and
 whether it is see-through (alpha blending). The vertices
 carry their UVs. The textures themselves are found and decoded elsewhere
 (textures.c3), into Mesh.images.
*>
module bam::meshes;
import std::io, std::collections::list, std::math;
import bam::formats::bin;

faultdef NOT_A_NIF, UNSUPPORTED_NIF, BAD_NIF;

<* One shape of the model: a run of triangles with one material. *>
struct Part
{
	uint first_tri;
	uint tri_count;
	String texture;     // as the file gives it ("" none); allocated with the mesh
	String material;    // Starfield: the .mat path naming its textures ("" none); allocated with the mesh
	String normal;      // the normal map's path as the file gives it ("" none or in the material); allocated with the mesh
	bool alpha_test;
	char alpha_ref;     // pixels with less alpha are cut out
	bool alpha_blend;   // see-through: laid over what is behind it by its alpha
	bool material_alpha;   // the three above (and transparency) come from its material file (Fallout 4, 76), not the model
	float transparency; // its material's alpha taken from 1 (NiMaterialProperty, the shader's alpha, a .bgsm's): all its pixels let that much more through, when blended or tested
	bool starfield_alpha;   // Starfield's material rules: alpha from the opacity map, else the vertex alpha (never the colour texture's)
	char vertex_channel;    // Starfield: alpha × this channel of the vertex colour + 1 (1 red … 4 alpha); 0: none
	bool vertex_blend;      // Starfield: an effect blending in its vertex colours (colour and alpha × them)
	bool alpha_add;     // blended by adding its light (NiAlphaProperty: destination factor ONE): glows
	// an effect (BSEffectShaderProperty): unlit, its texture tinted by its colour, faded at grazing angles
	bool effect;
	float[4] effect_color;   // RGB × its scale, and A
	bool falloff;
	float[4] falloff_params; // start and stop angle (cosines), start and stop opacity
	bool material_effect;    // the four above come from its .bgem (Fallout 4, 76)
	int image;          // index in Mesh.images, -1: drawn plain
	// lighting maps (the large preview): index in Mesh.images + 1, 0: none
	int normal_map;
	int rough_map;      // Starfield: roughness (red)
	int metal_map;      // Starfield: metalness (red)
	int opacity_map;    // Starfield: alpha (red), in place of the colour texture's
	int[LightMap::len] maps;   // every lighting map (the four above too): index in Mesh.images + 1, 0: none
	String[LightMap::len] map_path;   // the maps the model names, as written ("" none: NORMAL is `normal`); allocated with the mesh
	Look look;               // how its maps and light are put together
	bool material_look;      // `look` (and map_path) come from its material file (Fallout 4, 76, Starfield)
	VertexUse vertex_use;    // how its vertex colours (Mesh.col) are put on it
	bool material_tint;      // vertex_use comes from its material (Starfield), not the model
}

<*
 How a part's maps and the light make its colour, as the game's shader
 does (NifSkope's take on it). `known` false: nothing was read, and the
 preview's own defaults (DEFAULT_LOOK) are used.
*>
struct Look
{
	bool known;
	// the highlight
	bool spec;               // a highlight at all
	float[3] spec_color;
	float spec_strength;
	float gloss;             // its power (Fallout 4 / 76 smooth_spec: the smoothness, 0..1)
	bool spec_from_normal;   // the normal map's alpha masks it (Oblivion to Skyrim, without a specular map)
	bool spec_needs_alpha;   // none when the normal map stores no alpha (older games)
	bool smooth_spec;        // the SPECULAR map is Fallout 4's: red specular, green smoothness
	// light of its own
	bool emit;               // an emissive colour (× the GLOW map, when there is one)
	float[3] emissive;       // its colour × its multiple
	bool glow_add;           // the glow is added as is (Fallout 4 / 76), not as light on the texture's colour
	bool glow_guess;         // Oblivion: a glow map named after the texture (x_g.dds) when the model names none
	// reflections
	bool env;                // an environment (the CUBE map; else a plain studio one) masked by ENV_MASK / the normal alpha
	float env_scale;
	// the surface
	bool parallax;           // the HEIGHT map shifts the texture with the view
	bool model_space;        // the normal map is in model space (Skyrim _msn)
	bool tint;               // the colour × tint_color (Skyrim skin and hair)
	float[3] tint_color;
	bool facegen;            // Skyrim faces: DETAIL and TINT_MASK overlaid on the colour
	bool palette;            // greyscale to palette: the colour is read from the PALETTE map by the texture's green
	float palette_scale;     // and the palette's row (× the vertex red)
	// light through and around it (Skyrim's LIGHT_MASK and BACKLIGHT maps; Fallout 4's powers)
	bool rim;
	bool soft;
	bool backlight;
	float effect1;           // soft light's wrap (Skyrim lighting effect 1; Fallout 4 subsurface rolloff)
	float effect2;           // rim light's power
	float backlight_power;   // Fallout 4: the colour lit from behind
	// Fallout 76: physically based (REFLECT: reflectance; LIGHTING: smoothness, occlusion, transmission, emission mask)
	bool f76_pbr;
	// Starfield: the emissive map's tint (RGB × A), when its material turns emission on
	bool sf_emit;
	float[4] sf_emissive;
}

<* What a part without a look of its own gets: the preview's plain white highlight. *>
const Look DEFAULT_LOOK = {
	.spec = true,
	.spec_color = { 1, 1, 1 },
	.spec_strength = 1,
	.gloss = 40,
	.env_scale = 1,
	.palette_scale = 1,
	.effect2 = 2,
};

<* A look read from a model or material: the defaults, `known`. *>
fn Look look_new()
{
	Look l = DEFAULT_LOOK;
	l.known = true;
	return l;
}

<* How a part uses its vertex colours. *>
enum VertexUse : char
{
	RGBA,        // colour × vertex colour, alpha × vertex alpha (every game but Starfield)
	NONE,        // not used (Starfield, until its material says otherwise)
	MULTIPLY,    // colour × vertex colour (Starfield materials)
	LERP,        // colour mixed towards the vertex colour by its alpha (Starfield materials)
}

<* The maps a part can have besides its colour texture, for lighting. *>
enum LightMap : char
{
	NORMAL,
	ROUGHNESS,     // Starfield (red)
	METALNESS,     // Starfield (red)
	OPACITY,       // Starfield (red)
	SPECULAR,      // a highlight mask (red); Fallout 4: smooth-spec (_s); Morrowind / Oblivion: the gloss map
	GLOW,          // glow / emissive colour
	HEIGHT,        // parallax (red)
	CUBE,          // an environment cube map: its six faces one under another
	ENV_MASK,      // where the environment shows (red)
	DARK,          // Morrowind / Oblivion: × the colour
	DETAIL,        // Morrowind / Oblivion: × 2 the colour; Skyrim faces: overlaid
	DECAL,         // Morrowind / Oblivion: laid over the colour by its alpha
	BACKLIGHT,     // Skyrim: light from behind (_b)
	LIGHT_MASK,    // Skyrim: rim and soft light (the glow slot)
	TINT_MASK,     // Skyrim faces: overlaid
	PALETTE,       // Fallout 4 / 76: greyscale to palette (_grad)
	REFLECT,       // Fallout 76: reflectance (_r)
	LIGHTING,      // Fallout 76: smoothness, occlusion, transmission, emission mask (_l)
	OCCLUSION,     // Starfield: ambient occlusion (red)
}

<* Decoded texture pixels: RGBA, rows top to bottom. *>
struct Picture
{
	char[] rgba;
	uint width;
	uint height;
}

<* The model's triangles, in the model's own space (Z up). *>
struct Mesh
{
	Allocator allocator;
	List{float} pos;    // x, y, z per vertex
	List{float} uv;     // u, v per vertex
	List{char} col;     // vertex colours, RGBA per vertex (white where a shape has none or doesn't use them); empty: none at all
	List{uint} tris;    // three vertex indices per triangle
	List{Part} parts;
	List{Picture} images;
	// lighting (the large preview; empty until compute_shading)
	List{float} nrm;    // smooth normal per vertex: x, y, z
	List{float} tan;    // tangent per vertex (along U): x, y, z, and the bitangent's sign
	uint shapes;
	bool partial;       // some blocks couldn't be read (an old file's block type this doesn't know)
	bool pbr;           // Starfield: physically based materials (roughness, metalness)
	uint missing_geometry;   // Starfield: .mesh files not found
}

fn void Mesh.init(&self, Allocator allocator)
{
	self.allocator = allocator;
	self.pos.init(allocator);
	self.uv.init(allocator);
	self.col.init(allocator);
	self.tris.init(allocator);
	self.parts.init(allocator);
	self.images.init(allocator);
	self.nrm.init(allocator);
	self.tan.init(allocator);
}

fn void Mesh.free(&self)
{
	if (!self.allocator)
	{
		*self = {};
		return;
	}
	foreach (&p : self.parts)
	{
		if (p.texture.len) alloc::free(self.allocator, p.texture.ptr);
		if (p.material.len) alloc::free(self.allocator, p.material.ptr);
		if (p.normal.len) alloc::free(self.allocator, p.normal.ptr);
		foreach (s : p.map_path) if (s.len) alloc::free(self.allocator, s.ptr);
	}
	foreach (&i : self.images) if (i.rgba.len) alloc::free(self.allocator, i.rgba.ptr);
	self.pos.free();
	self.uv.free();
	self.col.free();
	self.tris.free();
	self.parts.free();
	self.images.free();
	self.nrm.free();
	self.tan.free();
	*self = {};
}

<* How every part using material `material` (Starfield) takes its vertex colours. *>
fn void Mesh.set_vertex_use(&self, String material, VertexUse use)
{
	foreach (&p : self.parts)
	{
		if (p.material != material) continue;
		p.vertex_use = use;
		p.material_tint = true;
	}
}

<* The alpha settings a part took from its material (Mesh.set_alpha gives them back). *>
fn MaterialAlpha Part.alpha_settings(&self) => {
	.blend = self.alpha_blend,
	.test = self.alpha_test,
	.ref = self.alpha_ref,
	.transparency = self.transparency,
	.starfield = self.starfield_alpha,
	.add = self.alpha_add,
	.vertex_channel = self.vertex_channel,
	.vertex_blend = self.vertex_blend,
};

<* Gives the alpha settings of material file `material` to every part using it: the game takes them over the model's. *>
fn void Mesh.set_alpha(&self, String material, MaterialAlpha alpha)
{
	foreach (&p : self.parts)
	{
		if (p.material != material) continue;
		p.alpha_blend = alpha.blend;
		p.alpha_test = alpha.test;
		p.alpha_ref = alpha.ref;
		p.transparency = alpha.transparency;
		p.material_alpha = true;
		if (!alpha.starfield) continue;
		p.starfield_alpha = true;
		p.alpha_add = alpha.add;
		p.vertex_channel = alpha.vertex_channel;
		p.vertex_blend = alpha.vertex_blend;
		if (alpha.vertex_blend)
		{
			// an effect's colour × the vertex colour
			p.vertex_use = MULTIPLY;
			p.material_tint = true;
		}
	}
}

<* Gives the look of effect material `material` (a .bgem) to every part using it. *>
fn void Mesh.set_effect(&self, String material, EffectMaterial e)
{
	foreach (&p : self.parts)
	{
		if (p.material != material) continue;
		p.effect = true;
		p.effect_color = e.color;
		p.falloff = e.falloff;
		p.falloff_params = e.falloff_params;
		p.material_effect = true;
	}
}

<* Gives the look read from material file `material` (Fallout 4, 76, Starfield) to every part using it. *>
fn void Mesh.set_look(&self, String material, Look look)
{
	foreach (&p : self.parts)
	{
		if (p.material != material) continue;
		p.look = look;
		p.material_look = true;
	}
}

<*
 A part naming the same texture, material and maps as `self`, without its
 triangles or pictures (strings allocated with `allocator`): what a job
 finding its textures works on.
*>
fn Part Part.copy_for_maps(&self, Allocator allocator)
{
	Part q = { .image = -1, .look = self.look, .vertex_use = self.vertex_use };
	q.texture = self.texture.len ? self.texture.copy(allocator) : "";
	q.material = self.material.len ? self.material.copy(allocator) : "";
	q.normal = self.normal.len ? self.normal.copy(allocator) : "";
	foreach (i, s : self.map_path) q.map_path[i] = s.len ? s.copy(allocator) : "";
	return q;
}

<* The picture index + 1 of the part's `kind` map (0: none). *>
fn int Part.map(&self, LightMap kind) @inline => self.maps[kind.ordinal];

<* Gives `picture` (allocated with the mesh's allocator) as the `kind` map of every part whose Part.key is `key`. *>
fn void Mesh.attach_map(&self, String key, LightMap kind, Picture picture)
{
	int index = (int)self.images.len() + 1;
	self.images.push(picture);
	foreach (&p : self.parts)
	{
		if (p.key() != key) continue;
		p.maps[kind.ordinal] = index;
		switch (kind)
		{
			case NORMAL: p.normal_map = index;
			case ROUGHNESS: p.rough_map = index;
			case METALNESS: p.metal_map = index;
			case OPACITY:
				p.opacity_map = index;
				// Starfield's alpha settings aren't read: cut out at its default threshold (0.5)
				if (!p.alpha_test && !p.alpha_blend)
				{
					p.alpha_test = true;
					p.alpha_ref = 128;
				}
			default:
		}
	}
}

<*
 Gives `picture` (pixels allocated with the mesh's allocator) to every part
 whose texture is `key` (Part.key: its material when it names no texture).
*>
fn void Mesh.attach(&self, String key, Picture picture)
{
	int index = (int)self.images.len();
	self.images.push(picture);
	foreach (&p : self.parts) if (p.key() == key) p.image = index;
}

<* What names the part's texture: the texture's path, or (Starfield) the material's. *>
fn String Part.key(&self) => self.texture.len ? self.texture : self.material;

<* A copy of the whole mesh (its parts and pictures too), allocated with `allocator`. *>
fn Mesh Mesh.copy(&self, Allocator allocator)
{
	Mesh m;
	m.init(allocator);
	m.pos.push_all(self.pos.array_view());
	m.uv.push_all(self.uv.array_view());
	m.col.push_all(self.col.array_view());
	m.tris.push_all(self.tris.array_view());
	foreach (p : self.parts)
	{
		Part q = p;
		q.texture = p.texture.len ? p.texture.copy(allocator) : "";
		q.material = p.material.len ? p.material.copy(allocator) : "";
		q.normal = p.normal.len ? p.normal.copy(allocator) : "";
		foreach (i, s : p.map_path) q.map_path[i] = s.len ? s.copy(allocator) : "";
		m.parts.push(q);
	}
	m.nrm.push_all(self.nrm.array_view());
	m.tan.push_all(self.tan.array_view());
	m.pbr = self.pbr;
	foreach (pic : self.images)
	{
		Picture q = pic;
		if (pic.rgba.len)
		{
			q.rgba = alloc::new_array(allocator, char, pic.rgba.len);
			q.rgba[..] = pic.rgba[..];
		}
		m.images.push(q);
	}
	m.shapes = self.shapes;
	m.partial = self.partial;
	m.missing_geometry = self.missing_geometry;
	return m;
}

<*
 Adds a copy of `other` to this mesh, where it stands (Preview All draws
 several models as one). Its vertices, triangles, parts and pictures follow
 this mesh's, their indices moved along. Vertex colours: white for the
 vertices of whichever mesh has none, when the other has some. Lighting
 data is not kept: compute_shading again afterwards.
*>
fn void Mesh.append(&self, Mesh* other)
{
	uint base = (uint)self.vertex_count();
	uint tri_base = (uint)self.triangle_count();
	int image_base = (int)self.images.len();
	sz other_vertices = other.vertex_count();
	if (other.col.len() && !self.col.len()) for (sz i = 0; i < (sz)base * 4; i++) self.col.push(255);
	if (self.col.len() && !other.col.len())
	{
		for (sz i = 0; i < other_vertices * 4; i++) self.col.push(255);
	}
	else
	{
		self.col.push_all(other.col.array_view());
	}
	self.pos.push_all(other.pos.array_view());
	self.uv.push_all(other.uv.array_view());
	foreach (t : other.tris) self.tris.push(t + base);
	Allocator allocator = self.allocator;
	foreach (p : other.parts)
	{
		Part q = p;
		q.first_tri = p.first_tri + tri_base;
		q.texture = p.texture.len ? p.texture.copy(allocator) : "";
		q.material = p.material.len ? p.material.copy(allocator) : "";
		q.normal = p.normal.len ? p.normal.copy(allocator) : "";
		foreach (i, path : p.map_path) q.map_path[i] = path.len ? path.copy(allocator) : "";
		if (q.image >= 0) q.image += image_base;
		if (q.normal_map > 0) q.normal_map += image_base;
		if (q.rough_map > 0) q.rough_map += image_base;
		if (q.metal_map > 0) q.metal_map += image_base;
		if (q.opacity_map > 0) q.opacity_map += image_base;
		foreach (&k : q.maps) if (*k > 0) *k += image_base;
		self.parts.push(q);
	}
	foreach (pic : other.images)
	{
		Picture q = pic;
		if (pic.rgba.len)
		{
			q.rgba = alloc::new_array(allocator, char, pic.rgba.len);
			q.rgba[..] = pic.rgba[..];
		}
		self.images.push(q);
	}
	self.nrm.clear();
	self.tan.clear();
	self.pbr = self.pbr || other.pbr;
	self.shapes += other.shapes;
	self.partial = self.partial || other.partial;
	self.missing_geometry += other.missing_geometry;
}

fn sz Mesh.vertex_count(&self) @inline => self.pos.len() / 3;
fn sz Mesh.triangle_count(&self) @inline => self.tris.len() / 3;

<* Why a file has no preview, in words. *>
fn String describe(fault err)
{
	switch (err)
	{
		case NOT_A_NIF: return "not a NIF file";
		case UNSUPPORTED_NIF: return "a NIF version the preview doesn't read (other games' files)";
		default: return "the file looks damaged";
	}
}

// ---------------------------------------------------------------- header

const uint V20_2_0_7 = 0x14020007;
const int MAX_DEPTH = 64;

struct Nif @private
{
	char[] data;
	uint version;
	uint bsver;
	int read_blocks;     // blocks whose start is known (old files: up to a block type not known)
	String[] types;      // block type names
	ushort[] type_of;    // block → index in types
	sz[] start;          // block → offset in data
	uint[] size;         // block → size in bytes
	String[] strings;    // the header's string table (20.2.0.7)
	GeometryReader geometry;   // Starfield: reads the .mesh files (null: shapes left out)
	void* geometry_ctx;
}

fn String Nif.type(&self, int block) => self.types[self.type_of[block]];

alias SkipHook = fn void(String what, String type);
<*
 A test aid: told of each block the reader passes over: "shape" (a block in
 the scene graph that isn't a node or a shape), "property" (a property not
 read) and "stop" (an old file's block type not known, where reading stopped).
*>
SkipHook skip_hook;

fn bin::Reader? Nif.block(&self, int block)
{
	if (block < 0 || block >= self.read_blocks) return BAD_NIF~;
	return bin::reader(self.data[self.start[block]:self.size[block]]);
}

<*
 Reads `data` (a whole .nif file); the mesh is allocated with `allocator`.
 `geometry` reads the .mesh files of a Starfield model (without it their
 shapes are left out, and the mesh is partial).
*>
fn Mesh? load(char[] data, Allocator allocator, GeometryReader geometry = null, void* ctx = null)
{
	Nif nif = { .geometry = geometry, .geometry_ctx = ctx };
	@pool()
	{
		read_header(&nif, data)!;
		Mesh mesh;
		mesh.init(allocator);
		mesh.pbr = nif.starfield();
		bool[] seen = alloc::new_array(tmem, bool, nif.start.len);
		if (skip_hook && nif.read_blocks < nif.start.len) skip_hook("stop", nif.type(nif.read_blocks));
		if (catch err = visit(&nif, 0, IDENTITY, &mesh, seen, 0))
		{
			mesh.free();
			return err~;
		}
		pad_colors(&mesh, mesh.vertex_count());
		return mesh;
	};
}

fn String header_line(char[] data) @private
{
	sz n = 0;
	while (n < data.len && n < 80 && data[n] != '\n') n++;
	return (String)data[:n];
}

<* Fills `nif` (in tmem) from the file header. *>
fn void? read_header(Nif* nif, char[] data) @private
{
	String line = header_line(data);
	if (line.len >= data.len || !(line.starts_with("Gamebryo File Format") || line.starts_with("NetImmerse File Format")))
	{
		return NOT_A_NIF~;
	}
	bin::Reader r = bin::reader(data);
	r.skip(line.len + 1)!;
	uint version = r.u32()!;
	nif.data = data;
	if (version != V20_2_0_7)
	{
		read_old_header(nif, &r, version)!;
		return;
	}
	nif.version = version;
	if (r.u8()! != 1) return UNSUPPORTED_NIF~;    // big-endian
	uint user_version = r.u32()!;
	uint num_blocks = r.u32()!;
	if (user_version < 10) return UNSUPPORTED_NIF~;   // not a Bethesda file
	nif.bsver = r.u32()!;
	if (nif.bsver > 155 && nif.bsver < 172) return UNSUPPORTED_NIF~;    // between Fallout 76 and Starfield
	r.bstring()!;                                    // author
	if (nif.bsver > 130) r.skip(4)!;
	if (nif.bsver < 131) r.bstring()!;              // process script
	r.bstring()!;                                    // export script
	if (nif.bsver >= 103) r.bstring()!;             // max file path

	if (num_blocks > r.remaining() / 6) return BAD_NIF~;    // a type index and a size each, at least
	ushort num_types = r.u16()!;
	nif.types = alloc::new_array(tmem, String, num_types);
	foreach (&t : nif.types) *t = sized_string(&r)!;
	nif.type_of = alloc::new_array(tmem, ushort, num_blocks);
	foreach (&t : nif.type_of)
	{
		*t = r.u16()! & 0x7FFF;
		if (*t >= num_types) return BAD_NIF~;
	}
	nif.size = alloc::new_array(tmem, uint, num_blocks);
	foreach (&s : nif.size) *s = r.u32()!;
	uint num_strings = r.u32()!;
	r.skip(4)!;                                      // longest string
	if (num_strings > r.remaining() / 4) return BAD_NIF~;
	nif.strings = alloc::new_array(tmem, String, num_strings);
	foreach (&s : nif.strings) *s = sized_string(&r)!;
	uint num_groups = r.u32()!;
	r.skip((sz)num_groups * 4)!;

	nif.start = alloc::new_array(tmem, sz, num_blocks);
	sz pos = r.pos;
	foreach (i, &s : nif.start)
	{
		*s = pos;
		pos += nif.size[i];
		if (pos > data.len) return BAD_NIF~;
	}
	nif.read_blocks = (int)num_blocks;
}

fn String? sized_string(bin::Reader* r) @private
{
	uint len = r.u32()!;
	return (String)r.bytes(len)!;
}

fn float? f32(bin::Reader* r) @private => bitcast(r.u32()!, float);

fn float half_to_float(ushort h) @private
{
	uint sign = (uint)(h >> 15) << 31;
	uint exp = (h >> 10) & 0x1F;
	uint man = h & 0x3FF;
	if (exp == 0)
	{
		if (man == 0) return bitcast(sign, float);
		float f = (float)man / 1024.0f / 16384.0f;   // subnormal: man × 2^-24
		return sign ? -f : f;
	}
	if (exp == 31) exp = 255 - 112;                   // inf / nan: keep them out of range
	return bitcast(sign | (exp + 112) << 23 | man << 13, float);
}

// ---------------------------------------------------------------- transforms

<* v' = rot × v × scale + t. rot is row-major, as the file stores it. *>
struct Transform @private
{
	float[9] rot;
	float[3] t;
	float s;
}

const Transform IDENTITY @private = { .rot = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }, .s = 1 };

fn float[3] Transform.apply(&self, float x, float y, float z)
{
	float[9] m = self.rot;
	return {
		(m[0] * x + m[1] * y + m[2] * z) * self.s + self.t[0],
		(m[3] * x + m[4] * y + m[5] * z) * self.s + self.t[1],
		(m[6] * x + m[7] * y + m[8] * z) * self.s + self.t[2],
	};
}

<* parent ∘ child: a point of the child's space in the parent's parent's space. *>
fn Transform Transform.then(&self, Transform* child)
{
	Transform out;
	float[9] p = self.rot;
	float[9] c = child.rot;
	for (int i = 0; i < 3; i++)
	{
		for (int j = 0; j < 3; j++)
		{
			out.rot[i * 3 + j] = p[i * 3] * c[j] + p[i * 3 + 1] * c[3 + j] + p[i * 3 + 2] * c[6 + j];
		}
	}
	out.t = self.apply(child.t[0], child.t[1], child.t[2]);
	out.s = self.s * child.s;
	return out;
}

<*
 NiObjectNET + NiAVObject: returns the local transform; `hidden` from the
 flags, `props` (tmem) the property list of Fallout 3 era and older files.
*>
fn Transform? read_av(Nif* nif, bin::Reader* r, bool* hidden, int[]* props = null, uint* flags_out = null) @private
{
	read_net(nif, r)!;
	uint flags = nif.bsver > 26 ? r.u32()! : r.u16()!;
	*hidden = flags & 1 != 0;
	if (flags_out) *flags_out = flags;
	Transform t;
	for (int i = 0; i < 3; i++) t.t[i] = f32(r)!;
	for (int i = 0; i < 9; i++) t.rot[i] = f32(r)!;
	t.s = f32(r)!;
	if (nif.version <= nifv(4, 2, 2, 0)) r.skip(12)!;   // velocity
	if (nif.old() || nif.bsver <= 34)
	{
		uint n = r.u32()!;
		if (n > r.remaining() / 4) return BAD_NIF~;
		int[] list = alloc::new_array(tmem, int, n);
		foreach (&p : list) *p = (int)r.u32()!;
		if (props) *props = list;
	}
	if (nif.version <= nifv(4, 2, 2, 0) && nif.boolean(r)!) skip_bounding(r)!;
	if (nif.version >= nifv(10, 0, 1, 0)) r.skip(4)!;   // collision object
	return t;
}

// ---------------------------------------------------------------- the scene graph

<* A NiNode or one of its subtypes (nif.xml), whose children are drawn. *>
fn bool is_node(String type) @private
{
	switch (type)
	{
		case "BSDamageStage":            // Fallout 3 to 76: a destruction stage
		case "BSMasterParticleSystem":
		case "NiBone":
		case "NiCollisionSwitch":
		case "NiRoomGroup":
		case "NiRoom":
			return true;
		case "BSFurnitureMarkerNode":    // extra data
		case "Ni3dsAnimationNode":
			return false;
		default:
			return type.ends_with("Node");
	}
}

fn bool is_tri_based(String type) @private
{
	switch (type)
	{
		case "NiTriShape":
		case "NiTriStrips":
		case "BSLODTriShape":
		case "BSSegmentedTriShape":
			return true;
		default:
			return false;
	}
}

fn bool is_bs_tri_shape(String type) @private
{
	switch (type)
	{
		case "BSTriShape":
		case "BSSubIndexTriShape":
		case "BSMeshLODTriShape":
		case "BSDynamicTriShape":
			return true;
		default:
			return false;
	}
}

fn void? visit(Nif* nif, int block, Transform parent, Mesh* mesh, bool[] seen, int depth) @private
{
	if (block < 0 || block >= seen.len || seen[block] || depth > MAX_DEPTH) return;
	seen[block] = true;
	if (block >= nif.read_blocks)
	{
		mesh.partial = true;
		return;
	}
	String type = nif.type(block);
	if (type == "RootCollisionNode") return;
	bool node = is_node(type);
	bool tri = is_tri_based(type);
	bool bs = is_bs_tri_shape(type);
	bool geometry = type == "BSGeometry" && nif.starfield();
	if (!node && !tri && !bs && !geometry)
	{
		if (skip_hook) skip_hook("shape", type);
		return;
	}

	bin::Reader r = nif.block(block)!;
	bool hidden;
	int[] props;
	uint flags;
	Transform local = read_av(nif, &r, &hidden, &props, &flags)!;
	if (hidden) return;
	Transform world = parent.then(&local);
	if (node)
	{
		uint children = r.u32()!;
		if (children > r.remaining() / 4) return BAD_NIF~;
		for (uint i = 0; i < children; i++)
		{
			int child = (int)r.u32()!;
			visit(nif, child, world, mesh, seen, depth + 1)!;
		}
	}
	else if (tri)
	{
		int data = (int)r.u32()!;
		r.skip(4)!;                                // skin
		Material mat;
		if (nif.old() && nif.version >= nifv(10, 0, 1, 0) && nif.boolean(&r)!)
		{
			sized_string(&r)!;                         // shader name
			r.skip(4)!;
		}
		if (!nif.old() && nif.bsver > 34)
		{
			uint materials = r.u32()!;
			r.skip((sz)materials * 8 + 4 + 1)!;    // names, extra data, active material, dirty flag
			int shader = (int)r.u32()!;
			int alpha = (int)r.u32()!;
			mat = read_material(nif, { shader, alpha });
		}
		else
		{
			mat = read_material(nif, props);
		}
		if (data >= nif.read_blocks && data < nif.start.len) mesh.partial = true;
		if (data >= 0 && data < nif.read_blocks) read_tri_data(nif, data, &world, mesh, &mat)!;
	}
	else if (geometry)
	{
		read_bs_geometry(nif, &r, flags, &world, mesh)!;
	}
	else
	{
		read_bs_tri_shape(nif, type, &r, &world, mesh)!;
	}
}

// ---------------------------------------------------------------- NiTriShapeData / NiTriStripsData

fn void? read_tri_data(Nif* nif, int block, Transform* world, Mesh* mesh, Material* mat) @private
{
	if (nif.old()) return read_old_tri_data(nif, block, world, mesh, mat);
	String type = nif.type(block);
	bool strips = type == "NiTriStripsData";
	if (!strips && type != "NiTriShapeData") return;
	bin::Reader r = nif.block(block)!;
	r.skip(4)!;                                    // group id
	uint nv = r.u16()!;
	r.skip(2)!;                                    // keep, compress flags
	if (!r.u8()!) return;                          // no vertices
	char[] verts = r.bytes((sz)nv * 12)!;
	ushort flags = r.u16()!;                       // BS data flags: bit 0 UVs, bit 12 tangents
	if (nif.bsver > 34) r.skip(4)!;                // material CRC (Skyrim; not in Fallout 3 era files)
	if (r.u8()!)                                   // normals
	{
		r.skip((sz)nv * 12)!;
		if (flags & 0x1000) r.skip((sz)nv * 24)!;  // tangents, bitangents
	}
	r.skip(16)!;                                   // bounding sphere
	char[] colors;
	if (r.u8()!) colors = r.bytes((sz)nv * 16)!;  // vertex colours (float RGBA)
	char[] uvs;
	if (flags & 1) uvs = r.bytes((sz)nv * 8)!;    // UVs (the first set)
	r.skip(2 + 4)!;                                // consistency flags, additional data
	uint nt = r.u16()!;

	uint base = add_vertices(mesh, verts, nv, world);
	for (uint i = 0; i < nv; i++)
	{
		if (uvs.len)
		{
			push_uv(mesh, mat, bitcast(bin::read_u32_at(uvs, (sz)i * 8), float), bitcast(bin::read_u32_at(uvs, (sz)i * 8 + 4), float));
		}
		else
		{
			push_uv(mesh, mat, 0, 0);
		}
	}
	add_float_colors(mesh, mat, colors, nv);
	begin_part(mesh, mat);
	if (!strips)
	{
		r.skip(4)!;                                // triangle points
		if (!r.u8()!) return;
		for (uint i = 0; i < nt; i++)
		{
			add_triangle(mesh, base, nv, r.u16()!, r.u16()!, r.u16()!);
		}
	}
	else
	{
		uint num_strips = r.u16()!;
		ushort[] lengths = alloc::new_array(tmem, ushort, num_strips);
		foreach (&l : lengths) *l = r.u16()!;
		if (!r.u8()!) return;
		foreach (len : lengths)
		{
			uint a, b;
			for (uint i = 0; i < len; i++)
			{
				uint c = r.u16()!;
				if (i >= 2)
				{
					if (i % 2 == 0) { add_triangle(mesh, base, nv, a, b, c); } else { add_triangle(mesh, base, nv, b, a, c); }
				}
				a = b;
				b = c;
			}
		}
	}
	end_part(mesh);
}

<* Adds `count` float3 positions; returns the index of the first. *>
fn uint add_vertices(Mesh* mesh, char[] raw, uint count, Transform* world) @private
{
	uint base = (uint)mesh.vertex_count();
	for (uint i = 0; i < count; i++)
	{
		float[3] p = world.apply(
			bitcast(bin::read_u32_at(raw, (sz)i * 12), float),
			bitcast(bin::read_u32_at(raw, (sz)i * 12 + 4), float),
			bitcast(bin::read_u32_at(raw, (sz)i * 12 + 8), float));
		mesh.pos.push(p[0]);
		mesh.pos.push(p[1]);
		mesh.pos.push(p[2]);
	}
	return base;
}

fn void add_triangle(Mesh* mesh, uint base, uint count, uint a, uint b, uint c) @private
{
	if (a >= count || b >= count || c >= count || a == b || b == c || a == c) return;
	mesh.tris.push(base + a);
	mesh.tris.push(base + b);
	mesh.tris.push(base + c);
}

// ---------------------------------------------------------------- BSTriShape

const ulong VF_VERTEX = 0x001;
const ulong VF_FULL_PRECISION = 0x400;

fn void? read_bs_tri_shape(Nif* nif, String type, bin::Reader* r, Transform* world, Mesh* mesh) @private
{
	r.skip(16)!;                                   // bounding sphere
	if (nif.bsver >= 155) r.skip(24)!;             // bounding box
	int skin = (int)r.u32()!;
	int shader = (int)r.u32()!;
	int alpha = (int)r.u32()!;
	Material mat = read_material(nif, { shader, alpha });
	ulong desc = r.u64()!;
	uint nt = nif.bsver >= 130 ? r.u32()! : r.u16()!;
	uint nv = r.u16()!;
	uint data_size = r.u32()!;
	uint stride = (uint)(desc & 0xF) * 4;
	ulong vflags = (desc >> 44) & 0xFFF;
	bool full = nif.bsver == 100 || vflags & VF_FULL_PRECISION;

	if (data_size == 0)
	{
		// Skyrim SE keeps a skinned shape's vertices in its skin partition
		if (nif.bsver == 100 && skin >= 0) read_skin_partition(nif, skin, world, mesh, &mat)!;
		return;
	}
	if (stride == 0 || !(vflags & VF_VERTEX)) return;
	char[] vdata = r.bytes((sz)nv * stride)!;
	char[] tdata = r.bytes((sz)nt * 6)!;
	char[] udata = vdata;
	uint ustride = stride;

	if (type == "BSDynamicTriShape" && nif.bsver == 100)
	{
		// facegen heads: the positions are in the dynamic data at the end (float4 each)
		uint particles = r.u32()!;
		if (particles) r.skip((sz)nv * 12 + (sz)nt * 6)!;
		uint dyn = r.u32()!;
		if (dyn >= nv * 16)
		{
			char[] d = r.bytes((sz)nv * 16)!;
			char[] packed = alloc::new_array(tmem, char, (sz)nv * 12);
			for (uint i = 0; i < nv; i++) packed[(sz)i * 12:12] = d[(sz)i * 16:12];
			vdata = packed;
			stride = 12;
			full = true;
		}
	}

	uint base = add_packed_vertices(mesh, vdata, nv, stride, full, world);
	add_packed_uvs(mesh, udata, nv, ustride, desc, &mat);
	add_packed_colors(mesh, udata, nv, ustride, desc, &mat);
	begin_part(mesh, &mat);
	for (uint i = 0; i < nt; i++)
	{
		sz o = (sz)i * 6;
		add_triangle(mesh, base, nv, read_u16_at(tdata, o), read_u16_at(tdata, o + 2), read_u16_at(tdata, o + 4));
	}
	end_part(mesh);
}

const ulong VF_UV = 0x002;

<* UVs of packed vertex data (half2 at the descriptor's UV offset); 0, 0 when there are none. *>
fn void add_packed_uvs(Mesh* mesh, char[] data, uint count, uint stride, ulong desc, Material* mat) @private
{
	ulong vflags = (desc >> 44) & 0xFFF;
	uint offset = (uint)((desc >> 8) & 0xF) * 4;
	bool has = vflags & VF_UV && offset + 4 <= stride;
	for (uint i = 0; i < count; i++)
	{
		if (has)
		{
			sz o = (sz)i * stride + offset;
			push_uv(mesh, mat, half_to_float(read_u16_at(data, o)), half_to_float(read_u16_at(data, o + 2)));
		}
		else
		{
			push_uv(mesh, mat, 0, 0);
		}
	}
}

fn ushort read_u16_at(char[] d, sz o) @private => (ushort)d[o] | (ushort)d[o + 1] << 8;

const ulong VF_COLORS = 0x020;

<* Vertex colours of packed vertex data (RGBA bytes at the descriptor's colour offset). *>
fn void add_packed_colors(Mesh* mesh, char[] data, uint count, uint stride, ulong desc, Material* mat) @private
{
	ulong vflags = (desc >> 44) & 0xFFF;
	uint offset = (uint)((desc >> 24) & 0xF) * 4;
	char[] rgba;
	if (vflags & VF_COLORS && offset + 4 <= stride && data.len >= (sz)count * stride)
	{
		rgba = alloc::new_array(tmem, char, (sz)count * 4);
		for (uint i = 0; i < count; i++) rgba[(sz)i * 4:4] = data[(sz)i * stride + offset:4];
	}
	add_colors(mesh, mat, rgba, count);
}

<* Vertex colours as NiGeometryData keeps them: float RGBA (`raw` empty: none). *>
fn void add_float_colors(Mesh* mesh, Material* mat, char[] raw, uint count) @private
{
	char[] rgba;
	if (raw.len >= (sz)count * 16)
	{
		rgba = alloc::new_array(tmem, char, (sz)count * 4);
		for (sz i = 0; i < (sz)count * 4; i++)
		{
			float f = bitcast(bin::read_u32_at(raw, i * 4), float);
			rgba[i] = (char)(math::clamp(f, 0.0f, 1.0f) * 255.0f + 0.5f);
		}
	}
	add_colors(mesh, mat, rgba, count);
}

<* White for the vertices up to `count` that have no colour yet (only once some vertex has one). *>
fn void pad_colors(Mesh* mesh, sz count) @private
{
	if (!mesh.col.len()) return;
	while (mesh.col.len() < count * 4) mesh.col.push(255);
}

<*
 The colours (RGBA, `rgba` empty: none) of the shape's `count` vertices,
 the last ones added, as its material uses them: left out, or their alpha,
 when its shader says so. Nothing is stored while every vertex is white.
*>
fn void add_colors(Mesh* mesh, Material* mat, char[] rgba, uint count) @private
{
	bool use = rgba.len >= (sz)count * 4 && !mat.no_vertex_colors;
	if (use && !mat.keep_white)
	{
		use = false;
		for (sz i = 0; i < (sz)count * 4; i++)
		{
			if (rgba[i] != 255 && (i % 4 != 3 || !mat.no_vertex_alpha))
			{
				use = true;
				break;
			}
		}
	}
	if (!use) return;
	sz first = mesh.vertex_count() - count;
	while (mesh.col.len() < first * 4) mesh.col.push(255);
	for (sz i = 0; i < (sz)count * 4; i++) mesh.col.push(i % 4 == 3 && mat.no_vertex_alpha ? 255 : rgba[i]);
}

<* Positions at the start of each `stride` bytes: float3, or half3 when not `full`. *>
fn uint add_packed_vertices(Mesh* mesh, char[] data, uint count, uint stride, bool full, Transform* world) @private
{
	uint base = (uint)mesh.vertex_count();
	for (uint i = 0; i < count; i++)
	{
		sz o = (sz)i * stride;
		float x, y, z;
		if (full)
		{
			x = bitcast(bin::read_u32_at(data, o), float);
			y = bitcast(bin::read_u32_at(data, o + 4), float);
			z = bitcast(bin::read_u32_at(data, o + 8), float);
		}
		else
		{
			x = half_to_float(read_u16_at(data, o));
			y = half_to_float(read_u16_at(data, o + 2));
			z = half_to_float(read_u16_at(data, o + 4));
		}
		float[3] p = world.apply(x, y, z);
		mesh.pos.push(p[0]);
		mesh.pos.push(p[1]);
		mesh.pos.push(p[2]);
	}
	return base;
}

<*
 Skyrim SE skinned shape: NiSkinInstance → NiSkinPartition, which holds the
 vertex data (same layout as BSTriShape's) and, per partition, triangles.
 These index the shared vertex data directly (its "global VB"), not the
 partition's vertex map.
*>
fn void? read_skin_partition(Nif* nif, int skin, Transform* world, Mesh* mesh, Material* mat) @private
{
	if (skin >= nif.read_blocks) return;
	String st = nif.type(skin);
	if (st != "NiSkinInstance" && st != "BSDismemberSkinInstance") return;
	bin::Reader si = nif.block(skin)!;
	si.skip(4)!;                                   // skin data
	int part = (int)si.u32()!;
	if (part < 0 || part >= nif.read_blocks || nif.type(part) != "NiSkinPartition") return;

	bin::Reader r = nif.block(part)!;
	uint num_parts = r.u32()!;
	uint data_size = r.u32()!;
	uint vsize = r.u32()!;
	ulong desc = r.u64()!;
	if (vsize == 0) return;
	uint nv = data_size / vsize;                   // the shape itself says 0 vertices
	char[] vdata = r.bytes(data_size)!;
	uint base = add_packed_vertices(mesh, vdata, nv, vsize, true, world);
	add_packed_uvs(mesh, vdata, nv, vsize, desc, mat);
	add_packed_colors(mesh, vdata, nv, vsize, desc, mat);
	begin_part(mesh, mat);

	for (uint p = 0; p < num_parts; p++)
	{
		uint n_verts = r.u16()!;
		uint n_tris = r.u16()!;
		uint n_bones = r.u16()!;
		uint n_strips = r.u16()!;
		uint n_weights = r.u16()!;
		r.skip((sz)n_bones * 2)!;
		if (r.u8()!) r.skip((sz)n_verts * 2)!;            // vertex map
		if (r.u8()!) r.skip((sz)n_verts * n_weights * 4)!;
		ushort[] strip_len = alloc::new_array(tmem, ushort, n_strips);
		foreach (&l : strip_len) *l = r.u16()!;
		if (r.u8()!)                               // has faces
		{
			if (n_strips)
			{
				foreach (l : strip_len) r.skip((sz)l * 2)!;   // strips: not used by Skyrim SE
			}
			else
			{
				for (uint i = 0; i < n_tris; i++)
				{
					add_triangle(mesh, base, nv, r.u16()!, r.u16()!, r.u16()!);
				}
			}
		}
		if (r.u8()!) r.skip((sz)n_verts * n_weights)!;    // bone indices
		r.skip(2)!;                                        // LOD level, global VB
		r.skip(8)!;                                        // vertex desc
		r.skip((sz)n_tris * 6)!;                           // triangles again
	}
	if (r.remaining() != 0) return BAD_NIF~;              // not the layout this expects
	end_part(mesh);
}

// ---------------------------------------------------------------- materials

struct Material @private
{
	String texture;      // in the file's data
	String material;     // Starfield: the .mat path (the shader property's name)
	String normal;       // the normal map (texture set slot 1), "" none
	bool alpha_test;
	char alpha_ref;
	bool alpha_blend;
	bool alpha_add;
	bool effect;
	float[4] effect_color;   // {0, 0, 0, 0}: not given (white)
	bool falloff;
	float[4] falloff_params;
	float transparency;  // 1 - the material's alpha
	bool no_vertex_colors;   // the shader (or NiVertexColorProperty) leaves the vertex colours out
	bool no_vertex_alpha;    // … or only their alpha
	VertexUse vertex_use;
	bool keep_white;         // vertex colours stored even when all white (Starfield: a Lerp tint makes white count)
	float[2] uv_offset;
	float[2] uv_scale;   // {0, 0}: not given (1, 1)
	String[LightMap::len] map_path;   // in the file's data ("" none)
	String[10] set;      // the texture set's slots (what they hold depends on the shader)
	Look look;
	bool old_texturing;  // Morrowind / Oblivion: an NiTexturingProperty
	bool specular_property;   // Morrowind / Oblivion: an NiSpecularProperty turned on
	bool pp_lighting;    // Fallout 3 / New Vegas: a BSShaderPPLightingProperty
}

fn void push_uv(Mesh* mesh, Material* mat, float u, float v) @private
{
	if (mat.uv_scale[0] != 0 || mat.uv_scale[1] != 0)
	{
		u = u * mat.uv_scale[0] + mat.uv_offset[0];
		v = v * mat.uv_scale[1] + mat.uv_offset[1];
	}
	mesh.uv.push(u);
	mesh.uv.push(v);
}

fn void begin_part(Mesh* mesh, Material* mat) @private
{
	Part p = { .first_tri = (uint)mesh.triangle_count(), .alpha_test = mat.alpha_test, .alpha_ref = mat.alpha_ref, .alpha_blend = mat.alpha_blend, .image = -1 };
	if (mat.texture.len) p.texture = mat.texture.copy(mesh.allocator);
	if (mat.material.len) p.material = mat.material.copy(mesh.allocator);
	if (mat.normal.len) p.normal = mat.normal.copy(mesh.allocator);
	foreach (i, s : mat.map_path) if (s.len) p.map_path[i] = s.copy(mesh.allocator);
	p.look = mat.look;
	p.alpha_add = mat.alpha_add;
	p.effect = mat.effect;
	p.effect_color = mat.effect_color == (float[4]){ 0, 0, 0, 0 } ? (float[4]){ 1, 1, 1, 1 } : mat.effect_color;
	p.falloff = mat.falloff;
	p.falloff_params = mat.falloff_params;
	p.transparency = mat.transparency;
	p.vertex_use = mat.vertex_use;
	mesh.parts.push(p);
}

fn void end_part(Mesh* mesh) @private
{
	Part* p = &mesh.parts[^1];
	p.tri_count = (uint)mesh.triangle_count() - p.first_tri;
	mesh.shapes++;
}

<*
 The shape's material from its shader and alpha properties (Skyrim and later:
 two references; Fallout 3 era and older: its property list). What isn't understood is
 left out: the shape is then drawn plain.
*>
fn Material read_material(Nif* nif, int[] props) @private
{
	Material mat = { .look = look_new() };
	foreach (block : props)
	{
		if (block < 0 || block >= nif.read_blocks) continue;
		Material m = mat;
		if (try read_property(nif, block, &m)) mat = m;
	}
	// Fallout 3 / New Vegas: the material's emissive colour only tints the glow map
	if (mat.pp_lighting) mat.look.emit = false;
	if (mat.old_texturing)
	{
		if (nif.version >= nifv(10, 0, 0, 0))
		{
			// Oblivion: a highlight masked by the _n normal map's alpha (none without one), the _g glow map
			mat.look.spec_from_normal = true;
			mat.look.spec_needs_alpha = true;
			mat.look.glow_guess = true;
		}
		else
		{
			// Morrowind: a highlight only with an NiSpecularProperty (the gloss map masks it)
			mat.look.spec = mat.specular_property;
		}
	}
	return mat;
}

fn void? read_property(Nif* nif, int block, Material* mat) @private
{
	bin::Reader r = nif.block(block)!;
	if (nif.starfield())
	{
		// the shader property's name is its material; its data is not read
		if (nif.type(block).ends_with("ShaderProperty"))
		{
			uint name = r.u32()!;
			if (name < nif.strings.len) mat.material = nif.strings[name];
			return;
		}
	}
	String type = nif.type(block);
	if (nif.bsver >= 130 && type.ends_with("ShaderProperty"))
	{
		// Fallout 4 and 76 name a material file (.bgsm / .bgem): where the
		// game takes the textures from (the preview, when the shape has no texture set)
		String name = shader_name(nif, block);
		String lower = name.to_lower_tcopy();
		if (lower.ends_with(".bgsm") || lower.ends_with(".bgem")) mat.material = name;
	}
	if (type == "BSEffectShaderProperty") mat.effect = true;   // also when its settings are in a .bgem
	if (nif.bsver >= 155 && (type == "BSLightingShaderProperty" || type == "BSEffectShaderProperty"))
	{
		// Fallout 76: a property that names a material file stops after its
		// name, extra data and controller; otherwise flag lists replace the flags
		r.skip(4)!;
		r.skip((sz)r.u32()! * 4 + 4)!;
		if (r.remaining() < 8) return;
		uint sf1 = r.u32()!;
		uint sf2 = r.u32()!;
		bool falloff;
		for (uint i = 0; i < sf1 + sf2; i++)
		{
			if (r.u32()! == F76_FALLOFF) falloff = true;
		}
		for (int i = 0; i < 2; i++) mat.uv_offset[i] = f32(&r)!;
		for (int i = 0; i < 2; i++) mat.uv_scale[i] = f32(&r)!;
		if (type == "BSLightingShaderProperty")
		{
			read_texture_set(nif, (int)r.u32()!, mat)!;
			// Fallout 76's slots: diffuse, normal, smooth-spec, greyscale, cube map, glow, …, reflectance, lighting
			mat.look.f76_pbr = true;
			mat.look.env = true;
			mat.map_path[LightMap.GLOW.ordinal] = mat.set[5];
			mat.map_path[LightMap.REFLECT.ordinal] = mat.set[8];
			mat.map_path[LightMap.LIGHTING.ordinal] = mat.set[9];
			mat.map_path[LightMap.CUBE.ordinal] = mat.set[4];
		}
		else
		{
			mat.texture = sized_string(&r)!;
			(void)read_effect(&r, mat, falloff, true);
		}
		return;
	}
	switch (type)
	{
		case "BSLightingShaderProperty":
			// shader type, name, extra data, controller, flags, UV offset and scale, texture set
			uint shader = r.u32()!;
			r.skip(4)!;
			r.skip((sz)r.u32()! * 4 + 4)!;
			uint sf1 = r.u32()!;
			uint sf2 = r.u32()!;
			if (nif.bsver < 130)
			{
				// Skyrim: vertex colours only when the shader asks; their alpha too, unless it animates trees
				mat.no_vertex_colors = sf2 & SF2_VERTEX_COLORS == 0;
				mat.no_vertex_alpha = sf1 & SF1_VERTEX_ALPHA == 0 || sf2 & SF2_TREE_ANIM != 0;
			}
			for (int i = 0; i < 2; i++) mat.uv_offset[i] = f32(&r)!;
			for (int i = 0; i < 2; i++) mat.uv_scale[i] = f32(&r)!;
			read_texture_set(nif, (int)r.u32()!, mat)!;
			// emissive colour and multiple, Fallout 4's root material, texture clamp mode, alpha
			float[3] emissive;
			for (int i = 0; i < 3; i++) emissive[i] = f32(&r)!;
			float emissive_mult = f32(&r)!;
			if (nif.bsver >= 130) r.skip(4)!;
			r.skip(4)!;
			if (r.remaining() >= 4) mat.transparency = 1.0f - math::clamp(f32(&r)!, 0.0f, 1.0f);
			Look* l = &mat.look;
			for (int i = 0; i < 3; i++) l.emissive[i] = math::clamp(emissive[i], 0.0f, 1.0f) * math::clamp(emissive_mult, 0.0f, 10.0f);
			(void)read_lighting_shader(nif, &r, mat, shader, sf1, sf2);
		case "BSEffectShaderProperty":
			// name, extra data, controller, flags, UV offset and scale, source texture, then the effect's own
			r.skip(4)!;
			r.skip((sz)r.u32()! * 4 + 4)!;
			uint sf1 = r.u32()!;
			uint sf2 = r.u32()!;
			if (nif.bsver < 130) mat.no_vertex_colors = sf2 & SF2_VERTEX_COLORS == 0;
			for (int i = 0; i < 2; i++) mat.uv_offset[i] = f32(&r)!;
			for (int i = 0; i < 2; i++) mat.uv_scale[i] = f32(&r)!;
			mat.texture = sized_string(&r)!;
			(void)read_effect(&r, mat, sf1 & SF1_USE_FALLOFF != 0, false);
		case "BSShaderPPLightingProperty":
			// Fallout 3 era: name, extra data, controller, flags, shader type and flags,
			// environment map scale, texture clamp mode, texture set
			r.skip(4)!;
			r.skip((sz)r.u32()! * 4 + 4 + 2 + 4)!;
			uint sf = r.u32()!;
			r.skip(4)!;
			float env_scale = f32(&r)!;
			r.skip(4)!;
			read_texture_set(nif, (int)r.u32()!, mat)!;
			// as NifSkope draws them: slots diffuse, normal, glow, height, cube map, environment mask
			Look* l = &mat.look;
			mat.pp_lighting = true;
			l.spec = sf & 1 != 0;
			l.spec_from_normal = true;
			l.spec_needs_alpha = true;
			l.env = sf & (1 << 7) != 0 && mat.set[4].len > 0;
			l.env_scale = math::is_finite(env_scale) ? math::clamp(env_scale, 0.0f, 10.0f) : 1;
			l.parallax = sf & (1 << 11 | 1 << 28) != 0 && mat.set[3].len > 0;
			mat.map_path[LightMap.GLOW.ordinal] = mat.set[2];
			if (l.parallax) mat.map_path[LightMap.HEIGHT.ordinal] = mat.set[3];
			if (l.env)
			{
				mat.map_path[LightMap.CUBE.ordinal] = mat.set[4];
				mat.map_path[LightMap.ENV_MASK.ordinal] = mat.set[5];
			}
		case "BSShaderNoLightingProperty":
			// Fallout 3 era effects (as NifSkope draws them): unlit, a glow texture, the falloff always on
			r.skip(4)!;
			r.skip((sz)r.u32()! * 4 + 4 + 2 + 12 + 4 + 4)!;
			mat.texture = sized_string(&r)!;
			mat.effect = true;
			if (nif.bsver > 26 && r.remaining() >= 16)
			{
				for (int i = 0; i < 4; i++) mat.falloff_params[i] = f32(&r)!;
				mat.falloff = true;
			}
		case "TileShaderProperty":
		case "TallGrassShaderProperty":
			// a texture (File Name) after the shader's fields; tall grass has no clamp mode
			r.skip(4)!;
			r.skip((sz)r.u32()! * 4 + 4 + 2 + 12 + 4)!;
			if (type == "TileShaderProperty") r.skip(4)!;
			mat.texture = sized_string(&r)!;
			if (type == "TallGrassShaderProperty") mat.no_vertex_alpha = true;   // its alpha animates the grass
		case "NiVertexColorProperty":
			// Morrowind, Oblivion: the colours shade the surface (ambient and diffuse, lit), else not drawn
			read_net(nif, &r)!;
			uint flags = r.u16()!;
			uint vertex_mode = (flags >> 4) & 3;
			uint lighting = (flags >> 3) & 1;
			if (nif.version <= nifv(20, 0, 0, 5))
			{
				vertex_mode = r.u32()!;
				lighting = r.u32()!;
			}
			mat.no_vertex_colors = vertex_mode != 2 || lighting != 1;
		case "NiMaterialProperty":
			// flags (up to 10.0.1.2), ambient and diffuse (before Fallout 3), specular, emissive, glossiness, alpha
			read_net(nif, &r)!;
			if (nif.version >= nifv(3, 0, 0, 0) && nif.version <= nifv(10, 0, 1, 2)) r.skip(2)!;
			if (nif.bsver < 26) r.skip(24)!;
			float[3] specular;
			float[3] emissive;
			for (int i = 0; i < 3; i++) specular[i] = f32(&r)!;
			for (int i = 0; i < 3; i++) emissive[i] = f32(&r)!;
			float gloss = f32(&r)!;
			mat.transparency = 1.0f - math::clamp(f32(&r)!, 0.0f, 1.0f);
			float emissive_mult = 1;
			if (nif.bsver > 21 && r.remaining() >= 4) emissive_mult = f32(&r)!;
			if (!math::is_finite(emissive_mult)) emissive_mult = 1;
			// the highlight's colour and power; light of its own (Morrowind to Fallout 3)
			Look* l = &mat.look;
			for (int i = 0; i < 3; i++)
			{
				l.spec_color[i] = math::is_finite(specular[i]) ? math::clamp(specular[i], 0.0f, 1.0f) : 1;
				l.emissive[i] = math::is_finite(emissive[i]) ? math::clamp(emissive[i], 0.0f, 1.0f) * math::clamp(emissive_mult, 0.0f, 10.0f) : 0;
			}
			if (math::is_finite(gloss) && gloss > 0) l.gloss = math::min(gloss, 999.0f);
			l.emit = l.emissive[0] + l.emissive[1] + l.emissive[2] > 0.004f;
		case "NiSpecularProperty":
			read_net(nif, &r)!;
			mat.specular_property = r.u16()! & 1 != 0;
		case "NiTexturingProperty":
			// Morrowind, Oblivion: base, dark, detail, gloss, glow and decal textures
			if (nif.old())
			{
				mat.texture = old_texturing(nif, &r, mat)!;
				mat.old_texturing = true;
			}
		case "NiAlphaProperty":
			read_net(nif, &r)!;
			ushort flags = r.u16()!;
			char threshold = r.u8()!;
			mat.alpha_blend = flags & 1 != 0;
			mat.alpha_add = mat.alpha_blend && (flags >> 5) & 0xF == 0;   // destination factor ONE
			mat.alpha_test = flags & 0x200 != 0;
			mat.alpha_ref = threshold;
		default:
			if (skip_hook) skip_hook("property", type);
			break;
	}
}

const uint SF1_USE_FALLOFF @private = 1 << 6;   // Skyrim, Fallout 4
const uint SF1_VERTEX_ALPHA @private = 1 << 3;  // Skyrim
const uint SF2_VERTEX_COLORS @private = 1 << 5;
const uint SF2_TREE_ANIM @private = 1 << 29;
const uint F76_FALLOFF @private = 3980660124;    // Fallout 76: the flag lists hold the flags' CRCs ("FALLOFF")

<*
 The rest of a BSEffectShaderProperty after its source texture: clamp mode,
 lighting influence, environment map LOD and a spare byte, the falloff
 (start and stop angle, start and stop opacity), Fallout 76's refraction
 power, then the base colour (RGBA) and its scale.
*>
fn void? read_effect(bin::Reader* r, Material* mat, bool falloff_on, bool f76) @private
{
	r.skip(4)!;
	float[4] falloff;
	for (int i = 0; i < 4; i++) falloff[i] = f32(r)!;
	if (f76) r.skip(4)!;
	float[4] color;
	for (int i = 0; i < 4; i++) color[i] = f32(r)!;
	float scale = f32(r)!;
	if (!math::is_finite(scale) || scale < 0 || scale > 1000) return;   // not the layout this expects
	for (int i = 0; i < 3; i++) color[i] = math::clamp(color[i], 0.0f, 1.0f) * scale;
	color[3] = math::clamp(color[3], 0.0f, 1.0f);
	mat.effect_color = color;
	mat.falloff = falloff_on;
	mat.falloff_params = falloff;
}

<*
 A shader property's name (from the header's strings; "" none). Before
 Fallout 76 a lighting shader starts with its shader type, then the name.
*>
fn String shader_name(Nif* nif, int block)
{
	if (block < 0 || block >= nif.read_blocks) return "";
	char[] b = nif.data[nif.start[block]:nif.size[block]];
	sz at = nif.type(block) == "BSLightingShaderProperty" && nif.bsver < 155 ? 4 : 0;
	if (b.len < at + 4) return "";
	uint s = bin::read_u32_at(b, at);
	return s < nif.strings.len ? nif.strings[s] : "";
}

<* The first path of a BSShaderTextureSet (the diffuse texture), or "". *>
fn String? texture_set_first(Nif* nif, int block) @private => texture_set_slot(nif, block, 0);

<* The path in slot `n` of a BSShaderTextureSet (0 diffuse, 1 normal), or "". *>
fn String? texture_set_slot(Nif* nif, int block, uint n) @private
{
	if (block < 0 || block >= nif.read_blocks || nif.type(block) != "BSShaderTextureSet") return "";
	bin::Reader r = nif.block(block)!;
	uint count = r.u32()!;
	if (n >= count) return "";
	for (uint i = 0; i < n; i++) r.skip(r.u32()!)!;
	return sized_string(&r)!;
}

<* The slots of a BSShaderTextureSet into `mat.set`: the diffuse texture and normal map, the rest as the shader takes them. *>
fn void? read_texture_set(Nif* nif, int block, Material* mat) @private
{
	mat.set = {};
	if (block < 0 || block >= nif.read_blocks || nif.type(block) != "BSShaderTextureSet") return;
	bin::Reader r = nif.block(block)!;
	uint count = r.u32()!;
	for (uint i = 0; i < count && i < mat.set.len; i++) mat.set[i] = sized_string(&r)!;
	mat.texture = mat.set[0];
	mat.normal = mat.set[1];
}

const uint SF1_SPECULAR @private = 1 << 0;
const uint SF1_GREYSCALE_COLOR @private = 1 << 4;
const uint SF1_ENVIRONMENT @private = 1 << 7;
const uint SF1_PARALLAX @private = 1 << 11;
const uint SF1_MODEL_SPACE_NORMALS @private = 1 << 12;
const uint SF1_EYE_ENVIRONMENT @private = 1 << 17;
const uint SF1_OWN_EMIT @private = 1 << 22;
const uint SF2_GLOW_MAP @private = 1 << 6;
const uint SF2_MULTI_LAYER_PARALLAX @private = 1 << 24;
const uint SF2_SOFT_LIGHTING @private = 1 << 25;
const uint SF2_RIM_LIGHTING @private = 1 << 26;
const uint SF2_BACK_LIGHTING @private = 1 << 27;

<*
 The rest of a Skyrim or Fallout 4 BSLightingShaderProperty after its alpha,
 and which slots of its texture set it uses, as NifSkope reads them:
 refraction, glossiness (Fallout 4: smoothness), specular colour and
 strength; Skyrim's two lighting effects (soft light's wrap, rim light's
 power); Fallout 4's subsurface rolloff, rim and back light powers,
 palette scale, fresnel and wetness; then by shader type: the environment
 map's scale (1, eyes 16), the skin (5) or hair (6) tint.
 Skyrim's slots: 0 diffuse, 1 normal (model space with that flag), 2 glow
 (glow shader) or the rim / soft light mask, 3 height (parallax shader) or
 the face's detail map, 4 cube map, 5 environment mask, 6 the face's tint
 mask, 7 back light map. Fallout 4's: 0 diffuse, 1 normal, 2 smooth-spec,
 3 greyscale palette, 4 cube map, 5 glow or environment mask.
*>
fn void? read_lighting_shader(Nif* nif, bin::Reader* r, Material* mat, uint shader, uint sf1, uint sf2) @private
{
	Look* l = &mat.look;
	String[10]* set = &mat.set;
	bool fo4 = nif.bsver >= 130;
	l.spec = sf1 & SF1_SPECULAR != 0;
	l.emit = sf1 & SF1_OWN_EMIT != 0;
	l.model_space = sf1 & SF1_MODEL_SPACE_NORMALS != 0;
	if (fo4)
	{
		l.smooth_spec = true;
		l.glow_add = true;
		l.palette = sf1 & SF1_GREYSCALE_COLOR != 0 && (*set)[3].len > 0;
		if (l.spec) mat.map_path[LightMap.SPECULAR.ordinal] = (*set)[2];
		if (l.palette) mat.map_path[LightMap.PALETTE.ordinal] = (*set)[3];
		if (l.emit) mat.map_path[LightMap.GLOW.ordinal] = (*set)[5];
	}
	else
	{
		// Skyrim: the normal map's alpha masks the highlight
		l.spec_from_normal = true;
		l.rim = sf2 & SF2_RIM_LIGHTING != 0;
		l.soft = sf2 & SF2_SOFT_LIGHTING != 0;
		l.backlight = sf2 & SF2_BACK_LIGHTING != 0;
		l.facegen = shader == 4;
		l.parallax = shader == 3 && sf1 & SF1_PARALLAX != 0 && (*set)[3].len > 0;
		if (shader == 2 && sf2 & SF2_GLOW_MAP != 0 && l.emit) mat.map_path[LightMap.GLOW.ordinal] = (*set)[2];
		if (l.rim || l.soft) mat.map_path[LightMap.LIGHT_MASK.ordinal] = (*set)[2];
		if (l.parallax) mat.map_path[LightMap.HEIGHT.ordinal] = (*set)[3];
		if (l.facegen)
		{
			mat.map_path[LightMap.DETAIL.ordinal] = (*set)[3];
			mat.map_path[LightMap.TINT_MASK.ordinal] = (*set)[6];
		}
		if (l.backlight) mat.map_path[LightMap.BACKLIGHT.ordinal] = (*set)[7];
		// a model space normal map keeps its highlight mask in slot 7 (when it isn't the back light's)
		if (l.model_space && l.spec && !l.backlight && (*set)[7].len > 0) mat.map_path[LightMap.SPECULAR.ordinal] = (*set)[7];
	}
	l.env = (shader == 1 && sf1 & SF1_ENVIRONMENT != 0) || (shader == 16 && sf1 & SF1_EYE_ENVIRONMENT != 0)
		|| (nif.bsver == 100 && sf2 & SF2_MULTI_LAYER_PARALLAX != 0);
	if (l.env)
	{
		mat.map_path[LightMap.CUBE.ordinal] = (*set)[4];
		if (!fo4 || !l.emit) mat.map_path[LightMap.ENV_MASK.ordinal] = (*set)[5];
	}
	r.skip(4)!;   // refraction
	float gloss = f32(r)!;
	float[3] spec_color;
	for (int i = 0; i < 3; i++) spec_color[i] = f32(r)!;
	float strength = f32(r)!;
	foreach (i, c : spec_color) l.spec_color[i] = math::is_finite(c) ? math::clamp(c, 0.0f, 1.0f) : 1;
	l.spec_strength = math::is_finite(strength) ? math::clamp(strength, 0.0f, 10.0f) : 1;
	if (fo4)
	{
		l.gloss = math::is_finite(gloss) ? math::clamp(gloss, 0.0f, 1.0f) : 1;
		float rolloff = f32(r)!;
		float rim_power = f32(r)!;
		l.effect1 = math::is_finite(rolloff) ? math::clamp(rolloff, 0.0f, 10.0f) : 0;
		if (math::is_finite(rim_power) && rim_power >= float::max)
		{
			float backlight = f32(r)!;
			l.backlight_power = math::is_finite(backlight) ? math::clamp(backlight, 0.0f, 1.0f) : 0;
		}
		float palette_scale = f32(r)!;
		l.palette_scale = math::is_finite(palette_scale) ? math::clamp(palette_scale, 0.0f, 1.0f) : 1;
		r.skip((sz)(4 + (nif.bsver == 130 ? 6 * 4 : 7 * 4)))!;   // fresnel power, wetness
	}
	else
	{
		l.gloss = math::is_finite(gloss) && gloss > 0 ? math::min(gloss, 999.0f) : 80;
		float e1 = f32(r)!;
		float e2 = f32(r)!;
		l.effect1 = math::is_finite(e1) ? math::clamp(e1, 0.0f, 10.0f) : 0.3f;
		l.effect2 = math::is_finite(e2) ? math::clamp(e2, 0.0f, 1000.0f) : 2;
	}
	switch (shader)
	{
		case 1:
			float scale = f32(r)!;
			l.env_scale = math::is_finite(scale) ? math::clamp(scale, 0.0f, 10.0f) : 1;
		case 5:
		case 6:
			// skin and hair tints (the game sets its own per actor; the model's stands in)
			if (fo4) break;   // Fallout 4: the game's own, not drawn by NifSkope either
			for (int i = 0; i < 3; i++)
			{
				float c = f32(r)!;
				l.tint_color[i] = math::is_finite(c) ? math::clamp(c, 0.0f, 1.0f) : 1;
			}
			l.tint = true;
		case 16:
			float scale = f32(r)!;
			l.env_scale = math::is_finite(scale) ? math::clamp(scale, 0.0f, 10.0f) : 1.3f;
	}
}
