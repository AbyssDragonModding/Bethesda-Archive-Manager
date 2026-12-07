<*
 The older .nif files: Morrowind (4.0.0.2) and Oblivion (20.0.0.4 / 20.0.0.5,
 and some 10.x files).

 These give no block sizes, so finding where a block starts means reading
 every block before it:
 - Morrowind files name each block's type in front of it ("NiNode", …). The
   blocks this file reads are read to their end, where the next name must
   be; past any other block, the next name is looked for. The count found
   must be the header's.
 - Oblivion files list the block types in the header, but nothing marks where
   a block ends: every block is read in turn (skip_block knows the layouts
   Oblivion's models use, checked against all of Oblivion's own). At a block
   it doesn't know the walk stops; the blocks before it are still shown, and
   the mesh is marked partial.

 Shapes are NiTriShape / NiTriStrips with NiTriShapeData / NiTriStripsData;
 the diffuse texture is the base texture of a NiTexturingProperty, whose
 NiSourceTexture names the file.
*>
module bam::meshes;
import std::collections::list;
import bam::formats::bin;

macro uint nifv(uint a, uint b, uint c, uint d) => a << 24 | b << 16 | c << 8 | d;

fn bool Nif.old(&self) @inline => self.version != V20_2_0_7;

<* Old files store a bool in 4 bytes (any non-zero value is true), later ones in 1. *>
fn bool? Nif.boolean(&self, bin::Reader* r)
{
	if (self.version >= nifv(4, 1, 0, 1)) return r.u8()! != 0;
	return r.u32()! != 0;
}

fn uint? nif_count(bin::Reader* r, sz each) @private
{
	uint n = r.u32()!;
	if (each && n > r.remaining() / each) return BAD_NIF~;
	return n;
}

fn void? skip_refs(bin::Reader* r) @private
{
	uint n = nif_count(r, 4)!;
	r.skip((sz)n * 4)!;
}

fn void? skip_sized(bin::Reader* r) @private
{
	uint n = nif_count(r, 1)!;
	r.skip(n)!;
}

<* NiObjectNET: returns the name (old files; "" in 20.2.0.7 files, which keep names in the header). *>
fn String? read_net(Nif* nif, bin::Reader* r) @private
{
	String name;
	if (nif.old())
	{
		name = sized_string(r)!;
	}
	else
	{
		r.skip(4)!;
	}
	if (nif.version >= nifv(10, 0, 1, 0))
	{
		skip_refs(r)!;
	}
	else
	{
		r.skip(4)!;
	}
	r.skip(4)!;                                       // controller
	return name;
}

fn void? skip_bounding(bin::Reader* r) @private
{
	switch (r.u32()!)
	{
		case 0: r.skip(16)!;                          // sphere
		case 1: r.skip(60)!;                          // box
		case 2: r.skip(32)!;                          // capsule
		case 5: r.skip(16)!;                          // half space
		default: return BAD_NIF~;
	}
}

// ---------------------------------------------------------------- headers

<* The header of a file older than 20.2.0.7, after its first line; fills `nif` (tmem). *>
fn void? read_old_header(Nif* nif, bin::Reader* r, uint version) @private
{
	nif.version = version;
	if (version >= nifv(4, 0, 0, 0) && version < nifv(5, 0, 0, 1))
	{
		uint num_blocks = r.u32()!;
		if (num_blocks > r.remaining() / 8) return BAD_NIF~;
		read_inline_blocks(nif, r.pos, num_blocks)!;
		return;
	}
	if (version < nifv(10, 0, 1, 0) || version > nifv(20, 0, 0, 5)) return UNSUPPORTED_NIF~;
	if (version >= nifv(20, 0, 0, 3) && r.u8()! != 1) return UNSUPPORTED_NIF~;   // big-endian
	uint user_version;
	if (version >= nifv(10, 0, 1, 8)) user_version = r.u32()!;
	uint num_blocks = r.u32()!;
	if (num_blocks > r.remaining() / 2) return BAD_NIF~;
	if (version == nifv(10, 0, 1, 2) || (user_version >= 3 && (version == nifv(20, 0, 0, 5)
		|| (version >= nifv(10, 1, 0, 0) && version <= nifv(20, 0, 0, 4) && user_version <= 11))))
	{
		nif.bsver = r.u32()!;
		for (int i = 0; i < 3; i++) r.bstring()!;     // author, process script, export script
	}
	ushort num_types = r.u16()!;
	nif.types = alloc::new_array(tmem, String, num_types);
	foreach (&t : nif.types) *t = sized_string(r)!;
	nif.type_of = alloc::new_array(tmem, ushort, num_blocks);
	foreach (&t : nif.type_of)
	{
		*t = r.u16()! & 0x7FFF;
		if (*t >= num_types) return BAD_NIF~;
	}
	uint num_groups = r.u32()!;
	r.skip((sz)num_groups * 4)!;

	nif.start = alloc::new_array(tmem, sz, num_blocks);
	nif.size = alloc::new_array(tmem, uint, num_blocks);
	bool separators = version <= nifv(10, 1, 0, 106);
	for (uint i = 0; i < num_blocks; i++)
	{
		if (separators)
		{
			uint? separator = r.u32();
			if (catch separator) break;
			if (separator != 0) break;
		}
		sz at = r.pos;
		bin::Reader br = bin::reader(r.data[at..]);
		bool? known = skip_block(nif, nif.type((int)i), &br);
		if (catch known) break;
		if (!known) break;
		nif.start[i] = at;
		nif.size[i] = (uint)br.pos;
		nif.read_blocks = (int)i + 1;
		r.skip(br.pos)!;
	}
}

<*
 Morrowind: a block's type name is written in front of it. Blocks this file
 knows are read to their end, where the next name must be; past others, the
 next name is looked for. Fills the block tables of `nif` (tmem).
*>
fn void? read_inline_blocks(Nif* nif, sz pos, uint num_blocks) @private
{
	char[] d = nif.data;
	List{String} types;
	types.init(tmem);
	nif.type_of = alloc::new_array(tmem, ushort, num_blocks);
	nif.start = alloc::new_array(tmem, sz, num_blocks);
	nif.size = alloc::new_array(tmem, uint, num_blocks);
	sz q = pos;
	for (uint i = 0; i < num_blocks; i++)
	{
		sz len = type_name_at(d, q);
		if (!len) return BAD_NIF~;
		String name = (String)d[q + 4:len];
		ushort index = (ushort)types.len();
		foreach (j, t : types)
		{
			if (t == name) index = (ushort)j;
		}
		if (index == types.len()) types.push(name);
		sz at = q + 4 + len;
		nif.type_of[i] = index;
		nif.start[i] = at;
		nif.types = types.array_view();

		sz next = d.len;
		if (i + 1 < num_blocks)
		{
			next = 0;
			bin::Reader br = bin::reader(d[at..]);
			bool? known = skip_block(nif, name, &br);
			if (try known && known && type_name_at(d, at + br.pos)) next = at + br.pos;
			for (sz s = at; !next && s + 8 <= d.len; s++)
			{
				if (type_name_at(d, s)) next = s;
			}
			if (!next) return BAD_NIF~;
		}
		nif.size[i] = (uint)(next - at);
		q = next;
	}
	nif.read_blocks = (int)num_blocks;
}

<* The length of the block type name at `q` (a 4 byte length, then "Ni…", "BS…", …), or 0. *>
fn sz type_name_at(char[] d, sz q) @private
{
	if (q + 8 > d.len) return 0;
	uint len = bin::read_u32_at(d, q);
	if (len < 4 || len > 40 || q + 4 + len > d.len) return 0;
	String s = (String)d[q + 4:len];
	if (!(s.starts_with("Ni") || s.starts_with("BS") || s.starts_with("Root") || s.starts_with("Avoid") || s.starts_with("bhk")))
	{
		return 0;
	}
	foreach (c : s)
	{
		if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))) return 0;
	}
	return len;
}

// ---------------------------------------------------------------- shapes

struct OldGeom @private
{
	uint nv;
	char[] verts;   // float3 each
	char[] uvs;     // float2 each (the first set)
	char[] colors;  // float RGBA each, empty: none
}

<* NiGeometryData of an old file. *>
fn void? old_geom_data(Nif* nif, bin::Reader* r, OldGeom* g) @private
{
	uint ver = nif.version;
	if (ver >= nifv(10, 1, 0, 114)) r.skip(4)!;      // group id
	uint nv = r.u16()!;
	g.nv = nv;
	if (ver >= nifv(10, 1, 0, 0)) r.skip(2)!;        // keep, compress flags
	if (nif.boolean(r)!) g.verts = r.bytes((sz)nv * 12)!;
	uint nuv;
	bool tangents;
	if (ver >= nifv(10, 0, 1, 0))
	{
		uint flags = r.u16()!;
		nuv = flags & 63;
		tangents = flags & 0x1000 != 0;
	}
	if (nif.boolean(r)!)                              // normals
	{
		r.skip((sz)nv * 12)!;
		if (tangents) r.skip((sz)nv * 24)!;
	}
	r.skip(16)!;                                      // bounding sphere
	if (nif.boolean(r)!) g.colors = r.bytes((sz)nv * 16)!;   // vertex colours
	if (ver < nifv(10, 0, 1, 0)) nuv = r.u16()!;
	if (ver <= nifv(4, 2, 2, 0) && !nif.boolean(r)!) nuv = 0;
	if (nuv)
	{
		g.uvs = r.bytes((sz)nv * 8)!;
		r.skip((sz)nv * 8 * (sz)(nuv - 1))!;
	}
	if (ver >= nifv(10, 0, 1, 0)) r.skip(2)!;        // consistency flags
	if (ver >= nifv(20, 0, 0, 4)) r.skip(4)!;        // additional data
}

<* NiTriShapeData after its NiGeometryData: the triangles (3 × u16 each). *>
fn char[]? old_triangles(Nif* nif, bin::Reader* r) @private
{
	uint nt = r.u16()!;
	r.skip(4)!;                                       // triangle points
	char[] tris;
	if (nif.version < nifv(10, 0, 1, 3) || nif.boolean(r)!) tris = r.bytes((sz)nt * 6)!;
	uint groups = r.u16()!;
	for (uint i = 0; i < groups; i++) r.skip((sz)r.u16()! * 2)!;
	return tris;
}

<* NiTriStripsData after its NiGeometryData: the strip lengths (tmem) and points. *>
fn char[]? old_strips(Nif* nif, bin::Reader* r, ushort[]* lengths) @private
{
	r.skip(2)!;                                       // triangle count
	uint n = r.u16()!;
	ushort[] lens = alloc::new_array(tmem, ushort, n);
	sz total;
	foreach (&l : lens)
	{
		*l = r.u16()!;
		total += *l;
	}
	*lengths = lens;
	char[] points;
	if (nif.version < nifv(10, 0, 1, 3) || nif.boolean(r)!) points = r.bytes(total * 2)!;
	return points;
}

fn void? read_old_tri_data(Nif* nif, int block, Transform* world, Mesh* mesh, Material* mat) @private
{
	String type = nif.type(block);
	bool strips = type == "NiTriStripsData";
	if (!strips && type != "NiTriShapeData") return;
	bin::Reader r = nif.block(block)!;
	OldGeom g;
	old_geom_data(nif, &r, &g)!;
	if (!g.verts.len) return;
	uint nv = g.nv;
	char[] tris;
	ushort[] lengths;
	if (strips)
	{
		tris = old_strips(nif, &r, &lengths)!;
	}
	else
	{
		tris = old_triangles(nif, &r)!;
	}

	uint base = add_vertices(mesh, g.verts, nv, world);
	for (uint i = 0; i < nv; i++)
	{
		if (g.uvs.len)
		{
			push_uv(mesh, mat, bitcast(bin::read_u32_at(g.uvs, (sz)i * 8), float), bitcast(bin::read_u32_at(g.uvs, (sz)i * 8 + 4), float));
		}
		else
		{
			push_uv(mesh, mat, 0, 0);
		}
	}
	add_float_colors(mesh, mat, g.colors, nv);
	begin_part(mesh, mat);
	if (!strips)
	{
		for (sz o = 0; o + 6 <= tris.len; o += 6)
		{
			add_triangle(mesh, base, nv, read_u16_at(tris, o), read_u16_at(tris, o + 2), read_u16_at(tris, o + 4));
		}
	}
	else
	{
		sz o;
		foreach (len : lengths)
		{
			uint a, b;
			for (uint i = 0; i < len && o + 2 <= tris.len; i++, o += 2)
			{
				uint c = read_u16_at(tris, o);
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

<*
 An NiTexturingProperty's textures: returns the base texture's file ("" none)
 and puts the dark, detail, gloss (a highlight mask), glow and first decal
 textures in `mat.map_path`. The bump map (Morrowind's environment bump) is
 left out. Every texture is read with the model's first UV set.
*>
fn String? old_texturing(Nif* nif, bin::Reader* r, Material* mat) @private
{
	read_net(nif, r)!;
	if (nif.version <= nifv(10, 0, 1, 2)) r.skip(2)!;   // flags
	r.skip(4)!;                                          // apply mode
	uint count = r.u32()!;
	String base;
	LightMap[7] kinds = { NORMAL, DARK, DETAIL, SPECULAR, GLOW, NORMAL, DECAL };   // NORMAL: not kept
	for (uint slot = 0; slot < 7 && (slot < 6 || slot < count); slot++)
	{
		if (!nif.boolean(r)!) continue;
		int source = (int)r.u32()!;
		r.seek(r.pos - 4)!;                              // the description starts with it
		skip_tex_desc(nif, r)!;
		if (slot == 5) r.skip(24)!;                      // bump map luma and matrix
		String name = source_file(nif, source) ?? "";
		if (slot == 0)
		{
			base = name;
		}
		else if (kinds[slot] != NORMAL)
		{
			mat.map_path[kinds[slot].ordinal] = name;
		}
	}
	return base;
}

<* The file an NiSourceTexture names ("" one kept inside the model, or no such block). *>
fn String? source_file(Nif* nif, int source) @private
{
	if (source < 0 || source >= nif.read_blocks || nif.type(source) != "NiSourceTexture") return "";
	bin::Reader s = nif.block(source)!;
	read_net(nif, &s)!;
	if (!s.u8()!) return "";                             // kept inside the file
	return sized_string(&s)!;
}

// ---------------------------------------------------------------- reading past blocks

<*
 Reads past one block of an old file (the layouts Oblivion's and Morrowind's
 models use). Returns false for a block type it doesn't know.
*>
fn bool? skip_block(Nif* nif, String type, bin::Reader* r) @private
{
	uint ver = nif.version;
	bool dummy;
	switch (type)
	{
		case "NiNode":
		case "RootCollisionNode":
		case "AvoidNode":
		case "NiBSAnimationNode":
		case "NiBSParticleNode":
		case "NiBillboardNode":
			read_av(nif, r, &dummy)!;
			skip_refs(r)!;                                   // children
			skip_refs(r)!;                                   // effects
			if (type == "NiBillboardNode" && ver >= nifv(10, 1, 0, 0)) r.skip(2)!;
		case "NiTriShape":
		case "NiTriStrips":
			read_av(nif, r, &dummy)!;
			r.skip(8)!;                                      // data, skin
			if (ver >= nifv(10, 0, 1, 0) && nif.boolean(r)!)
			{
				skip_sized(r)!;
				r.skip(4)!;
			}
		case "NiTriShapeData":
			OldGeom g;
			old_geom_data(nif, r, &g)!;
			old_triangles(nif, r)!;
		case "NiTriStripsData":
			OldGeom g;
			ushort[] lengths;
			old_geom_data(nif, r, &g)!;
			old_strips(nif, r, &lengths)!;
		case "NiTexturingProperty":
			skip_texturing(nif, r)!;
		case "NiSourceTexture":
			read_net(nif, r)!;
			if (r.u8()!)
			{
				skip_sized(r)!;
				if (ver >= nifv(10, 1, 0, 0)) r.skip(4)!;
			}
			else
			{
				if (ver <= nifv(10, 0, 1, 0)) r.skip(1)!;
				if (ver >= nifv(10, 1, 0, 0)) skip_sized(r)!;
				r.skip(4)!;
			}
			r.skip(13)!;                                     // pixel layout, mipmaps, alpha format, static
			if (ver >= nifv(10, 1, 0, 103)) r.skip(1)!;
		case "NiAlphaProperty":
			read_net(nif, r)!;
			r.skip(3)!;
		case "NiSpecularProperty":
		case "NiWireframeProperty":
		case "NiDitherProperty":
		case "NiShadeProperty":
			read_net(nif, r)!;
			r.skip(2)!;
		case "NiMaterialProperty":
			read_net(nif, r)!;
			if (ver <= nifv(10, 0, 1, 2)) r.skip(2)!;
			r.skip(56)!;
		case "NiVertexColorProperty":
			read_net(nif, r)!;
			r.skip(2)!;
			if (ver <= nifv(20, 0, 0, 5)) r.skip(8)!;
		case "NiStencilProperty":
			read_net(nif, r)!;
			if (ver <= nifv(10, 0, 1, 2)) r.skip(2)!;
			r.skip(29)!;
		case "NiZBufferProperty":
			read_net(nif, r)!;
			r.skip(2)!;
			if (ver >= nifv(4, 1, 0, 12) && ver <= nifv(20, 0, 0, 5)) r.skip(4)!;
		case "NiFogProperty":
			read_net(nif, r)!;
			r.skip(18)!;
		case "NiStringExtraData":
			skip_extra(nif, r)!;
			if (ver <= nifv(4, 2, 2, 0)) r.skip(4)!;
			skip_sized(r)!;
		case "BSXFlags":
		case "NiIntegerExtraData":
			skip_extra(nif, r)!;
			r.skip(4)!;
		case "NiBooleanExtraData":
			skip_extra(nif, r)!;
			r.skip(1)!;
		case "NiBinaryExtraData":
			skip_extra(nif, r)!;
			skip_sized(r)!;
		case "NiTextKeyExtraData":
			skip_extra(nif, r)!;
			if (ver <= nifv(4, 2, 2, 0)) r.skip(4)!;
			uint n = nif_count(r, 8)!;
			for (uint i = 0; i < n; i++)
			{
				r.skip(4)!;
				skip_sized(r)!;
			}
		case "BSFurnitureMarker":
			skip_extra(nif, r)!;
			r.skip((sz)nif_count(r, 16)! * 16)!;
		case "BSBound":
			skip_extra(nif, r)!;
			r.skip(24)!;
		case "NiDirectionalLight":
		case "NiAmbientLight":
			read_av(nif, r, &dummy)!;
			if (ver >= nifv(10, 1, 0, 106)) r.skip(1)!;
			skip_refs(r)!;
			r.skip(40)!;
		case "NiSkinInstance":
			r.skip(4)!;
			if (ver >= nifv(10, 1, 0, 101)) r.skip(4)!;
			r.skip(4)!;
			skip_refs(r)!;
		case "NiSkinData":
			skip_skin_data(nif, r)!;
		case "NiSkinPartition":
			skip_skin_partition(r)!;
		default:
			return skip_havok_or_animation(nif, type, r);
	}
	return true;
}

fn void? skip_extra(Nif* nif, bin::Reader* r) @private
{
	if (nif.version >= nifv(10, 0, 1, 0)) skip_sized(r)!;   // name
	if (nif.version <= nifv(4, 2, 2, 0)) r.skip(4)!;        // next extra data
}

fn void? skip_tex_desc(Nif* nif, bin::Reader* r) @private
{
	uint ver = nif.version;
	r.skip(4)!;                                             // source
	if (ver <= nifv(20, 0, 0, 5)) r.skip(12)!;             // clamp, filter, UV set
	if (ver <= nifv(10, 4, 0, 1)) r.skip(4)!;              // PS2 L, K
	if (ver <= nifv(4, 1, 0, 12)) r.skip(2)!;
	if (ver >= nifv(10, 1, 0, 0) && nif.boolean(r)!) r.skip(32)!;   // texture transform
}

fn void? skip_texturing(Nif* nif, bin::Reader* r) @private
{
	read_net(nif, r)!;
	if (nif.version <= nifv(10, 0, 1, 2)) r.skip(2)!;
	r.skip(4)!;                                             // apply mode
	uint count = r.u32()!;
	for (uint slot = 0; slot < 6 || slot < count; slot++)   // base, dark, detail, gloss, glow, bump, decals
	{
		if (slot >= 6 && slot >= count) break;
		if (!nif.boolean(r)!) continue;
		skip_tex_desc(nif, r)!;
		if (slot == 5) r.skip(24)!;                         // bump map luma and matrix
	}
	if (nif.version >= nifv(10, 0, 1, 0))
	{
		uint n = nif_count(r, 1)!;
		for (uint i = 0; i < n; i++)
		{
			if (!nif.boolean(r)!) continue;
			skip_tex_desc(nif, r)!;
			r.skip(4)!;                                     // map id
		}
	}
}

fn void? skip_skin_data(Nif* nif, bin::Reader* r) @private
{
	r.skip(52)!;                                            // skin transform
	uint bones = nif_count(r, 70)!;
	if (nif.version <= nifv(10, 1, 0, 0)) r.skip(4)!;
	bool weights = true;
	if (nif.version >= nifv(4, 2, 1, 0)) weights = r.u8()! != 0;
	for (uint i = 0; i < bones; i++)
	{
		r.skip(68)!;                                        // transform, bounding sphere
		uint n = r.u16()!;
		if (weights) r.skip((sz)n * 6)!;
	}
}

fn void? skip_skin_partition(bin::Reader* r) @private
{
	uint parts = nif_count(r, 10)!;
	for (uint p = 0; p < parts; p++)
	{
		sz nv = r.u16()!;
		sz nt = r.u16()!;
		sz nb = r.u16()!;
		sz ns = r.u16()!;
		sz nw = r.u16()!;
		r.skip(nb * 2)!;
		if (r.u8()!) r.skip(nv * 2)!;                      // vertex map
		if (r.u8()!) r.skip(nv * nw * 4)!;                 // weights
		sz points;
		for (sz i = 0; i < ns; i++) points += r.u16()!;
		if (r.u8()!) r.skip(ns ? points * 2 : nt * 6)!;    // faces
		if (r.u8()!) r.skip(nv * nw)!;                     // bone indices
	}
}

// ---------------------------------------------------------------- Havok and animation blocks

const sz[9] CONSTRAINT_SIZE @private = { 32, 80, 124, 0, 0, 0, 140, 120, 36 };   // by malleable type

fn bool? skip_havok_or_animation(Nif* nif, String type, bin::Reader* r) @private
{
	uint ver = nif.version;
	switch (type)
	{
		case "bhkCollisionObject":
		case "bhkSPCollisionObject":
			r.skip(10)!;                                    // target, flags, body
		case "bhkRigidBody":
		case "bhkRigidBodyT":
			r.skip(28 + 4 + 196)!;                          // shape, filter, world object, entity, rigid body info
			skip_refs(r)!;                                  // constraints
			r.skip(4)!;                                     // body flags
		case "bhkMoppBvTreeShape":
			r.skip(20)!;
			uint n = nif_count(r, 1)!;
			if (ver >= nifv(10, 0, 1, 0)) r.skip(16)!;
			r.skip(n)!;
		case "bhkNiTriStripsShape":
			r.skip(48)!;
			skip_refs(r)!;
			r.skip((sz)nif_count(r, 4)! * 4)!;
		case "bhkConvexVerticesShape":
			r.skip(32)!;
			r.skip((sz)nif_count(r, 16)! * 16)!;
			r.skip((sz)nif_count(r, 16)! * 16)!;
		case "bhkBoxShape":
			r.skip(32)!;
		case "bhkSphereShape":
			r.skip(8)!;
		case "bhkCapsuleShape":
			r.skip(48)!;
		case "bhkMultiSphereShape":
			r.skip(20)!;
			r.skip((sz)nif_count(r, 16)! * 16)!;
		case "bhkListShape":
			skip_refs(r)!;
			r.skip(28)!;
			r.skip((sz)nif_count(r, 4)! * 4)!;
		case "bhkTransformShape":
		case "bhkConvexTransformShape":
			r.skip(84)!;
		case "bhkConvexSweepShape":
			r.skip(24)!;
		case "bhkSimpleShapePhantom":
			r.skip(100)!;
		case "bhkPackedNiTriStripsShape":
			if (ver <= nifv(20, 0, 0, 5)) r.skip((sz)r.u16()! * 12)!;
			r.skip(56)!;
		case "hkPackedNiTriStripsData":
			uint nt = nif_count(r, 8)!;
			r.skip((sz)nt * (ver <= nifv(20, 0, 0, 5) ? 20 : 8))!;
			r.skip((sz)nif_count(r, 12)! * 12)!;
		case "bhkLimitedHingeConstraint":
			skip_constraint(r, 124)!;
		case "bhkRagdollConstraint":
			skip_constraint(r, 120)!;
		case "bhkHingeConstraint":
			skip_constraint(r, 80)!;
		case "bhkPrismaticConstraint":
			skip_constraint(r, 140)!;
		case "bhkStiffSpringConstraint":
			skip_constraint(r, 36)!;
		case "bhkBallAndSocketConstraint":
			skip_constraint(r, 32)!;
		case "bhkMalleableConstraint":
			skip_constraint(r, 0)!;
			uint t = r.u32()!;
			if (t >= CONSTRAINT_SIZE.len || !CONSTRAINT_SIZE[t]) return BAD_NIF~;
			r.skip(16 + CONSTRAINT_SIZE[t] + 8)!;
		case "bhkBlendController":
			skip_time_controller(r)!;
			r.skip(4)!;
		default:
			return skip_animation(nif, type, r);
	}
	return true;
}

fn void? skip_constraint(bin::Reader* r, sz descriptor) @private
{
	skip_refs(r)!;                                          // entities
	r.skip(4 + descriptor)!;                                // priority
}

fn void? skip_time_controller(bin::Reader* r) @private => r.skip(26);

fn void? skip_interp_controller(Nif* nif, bin::Reader* r) @private
{
	skip_time_controller(r)!;
	if (nif.version >= nifv(10, 1, 0, 104) && nif.version <= nifv(10, 1, 0, 108)) r.skip(1)!;
}

fn void? skip_single_interp(Nif* nif, bin::Reader* r) @private
{
	skip_interp_controller(nif, r)!;
	if (nif.version >= nifv(10, 1, 0, 104)) r.skip(4)!;
}

<* Animation keys: a count, an interpolation type, the keys (`size` bytes of value each). *>
fn void? skip_keys(bin::Reader* r, sz size) @private
{
	uint n = nif_count(r, 4)!;
	if (!n) return;
	sz each = 4 + size;
	switch (r.u32()!)
	{
		case 1:
		case 5: break;
		case 2: each += 2 * size;
		case 3: each += 12;
		default: return BAD_NIF~;
	}
	r.skip((sz)n * each)!;
}

fn bool? skip_animation(Nif* nif, String type, bin::Reader* r) @private
{
	uint ver = nif.version;
	bool old_data = ver <= nifv(10, 1, 0, 103);
	switch (type)
	{
		case "NiTransformController":
		case "NiKeyframeController":
		case "NiVisController":
		case "NiAlphaController":
			skip_single_interp(nif, r)!;
			if (old_data) r.skip(4)!;
		case "NiMaterialColorController":
			skip_single_interp(nif, r)!;
			if (ver >= nifv(10, 1, 0, 0)) r.skip(2)!;
			if (old_data) r.skip(4)!;
		case "NiTextureTransformController":
			skip_single_interp(nif, r)!;
			r.skip(9)!;
			if (old_data) r.skip(4)!;
		case "NiFlipController":
			skip_single_interp(nif, r)!;
			r.skip(4)!;
			if (old_data) r.skip(8)!;
			skip_refs(r)!;
		case "NiMultiTargetTransformController":
			skip_interp_controller(nif, r)!;
			r.skip((sz)r.u16()! * 4)!;
		case "NiGeomMorpherController":
			skip_interp_controller(nif, r)!;
			if (ver >= nifv(10, 0, 1, 2)) r.skip(2)!;
			r.skip(5)!;                                     // data, always update
			if (ver >= nifv(10, 1, 0, 106)) skip_refs(r)!;
			if (ver >= nifv(20, 0, 0, 4) && ver <= nifv(20, 1, 0, 3)) skip_refs(r)!;
		case "NiControllerManager":
			skip_time_controller(r)!;
			r.skip(1)!;
			skip_refs(r)!;
			r.skip(4)!;
		case "NiControllerSequence":
			skip_sequence(nif, r)!;
		case "NiPSysUpdateCtlr":
			skip_time_controller(r)!;
		case "NiPSysEmitterCtlr":
			skip_single_interp(nif, r)!;
			skip_sized(r)!;
			r.skip(4)!;
		case "NiPSysEmitterSpeedCtlr":
		case "NiPSysModifierActiveCtlr":
		case "NiPSysGravityStrengthCtlr":
		case "NiPSysEmitterLifeSpanCtlr":
		case "NiPSysEmitterInitialRadiusCtlr":
			skip_single_interp(nif, r)!;
			skip_sized(r)!;
			if (old_data) r.skip(4)!;
		case "NiTransformData":
		case "NiKeyframeData":
			uint n = nif_count(r, 4)!;
			if (n)
			{
				uint t = r.u32()!;
				if (t == 4)
				{
					if (ver <= nifv(10, 1, 0, 0)) r.skip(4)!;
					for (int i = 0; i < 3; i++) skip_keys(r, 4)!;
				}
				else
				{
					r.skip((sz)n * (t == 3 ? 32 : 20))!;
				}
			}
			skip_keys(r, 12)!;
			skip_keys(r, 4)!;
		case "NiFloatData":
			skip_keys(r, 4)!;
		case "NiPosData":
			skip_keys(r, 12)!;
		case "NiBoolData":
			skip_keys(r, 1)!;
		case "NiColorData":
			skip_keys(r, 16)!;
		case "NiUVData":
			for (int i = 0; i < 4; i++) skip_keys(r, 4)!;
		case "NiVisData":
			r.skip((sz)nif_count(r, 5)! * 5)!;
		case "NiMorphData":
			uint morphs = nif_count(r, 1)!;
			sz nv = r.u32()!;
			r.skip(1)!;
			for (uint i = 0; i < morphs; i++)
			{
				if (ver >= nifv(10, 1, 0, 106)) skip_sized(r)!;
				if (ver <= nifv(10, 1, 0, 0)) skip_keys(r, 4)!;
				if (ver >= nifv(10, 1, 0, 104) && ver < nifv(20, 0, 0, 4)) r.skip(4)!;
				r.skip(nv * 12)!;
			}
		case "NiTransformInterpolator":
			r.skip(32)!;
			if (ver >= nifv(10, 1, 0, 104) && ver <= nifv(10, 1, 0, 108)) r.skip(3)!;
			r.skip(4)!;
		case "NiFloatInterpolator":
			r.skip(8)!;
		case "NiPoint3Interpolator":
			r.skip(16)!;
		case "NiBoolInterpolator":
		case "NiBoolTimelineInterpolator":
			r.skip(5)!;
		case "NiPathInterpolator":
			r.skip(24)!;
		case "NiBlendTransformInterpolator":
			skip_blend(nif, r)!;
		case "NiBlendPoint3Interpolator":
			skip_blend(nif, r)!;
			r.skip(12)!;
		case "NiBlendFloatInterpolator":
			skip_blend(nif, r)!;
			r.skip(4)!;
		case "NiBlendBoolInterpolator":
			skip_blend(nif, r)!;
			r.skip(1)!;
		case "NiDefaultAVObjectPalette":
			r.skip(4)!;
			uint n = nif_count(r, 8)!;
			for (uint i = 0; i < n; i++)
			{
				skip_sized(r)!;
				r.skip(4)!;
			}
		case "NiStringPalette":
			skip_sized(r)!;
			r.skip(4)!;
		default:
			return false;
	}
	return true;
}

fn void? skip_blend(Nif* nif, bin::Reader* r) @private
{
	if (nif.version < nifv(10, 1, 0, 112)) return UNSUPPORTED_NIF~;
	char flags = r.u8()!;
	sz n = r.u8()!;
	r.skip(4)!;                                             // weight threshold
	if (!(flags & 1)) r.skip(20 + n * 17)!;
}

fn void? skip_sequence(Nif* nif, bin::Reader* r) @private
{
	uint ver = nif.version;
	skip_sized(r)!;                                         // name
	if (ver <= nifv(10, 1, 0, 103)) r.skip(8)!;
	uint n = nif_count(r, 8)!;
	if (ver >= nifv(10, 1, 0, 106)) r.skip(4)!;
	for (uint i = 0; i < n; i++)
	{
		// controlled block
		if (ver <= nifv(10, 1, 0, 103)) skip_sized(r)!;
		if (ver >= nifv(10, 1, 0, 104)) r.skip(4)!;
		r.skip(4)!;
		if (ver >= nifv(10, 1, 0, 104) && ver <= nifv(10, 1, 0, 110)) r.skip(6)!;
		if (ver >= nifv(10, 1, 0, 106) && nif.bsver) r.skip(1)!;   // priority (user version ≥ 10)
		if (ver >= nifv(10, 1, 0, 104) && ver <= nifv(10, 1, 0, 113))
		{
			for (int j = 0; j < 5; j++) skip_sized(r)!;
		}
		if (ver >= nifv(10, 2, 0, 0) && ver <= nifv(20, 1, 0, 0)) r.skip(24)!;
	}
	if (ver >= nifv(10, 1, 0, 104))
	{
		r.skip(12)!;                                        // weight, text keys, cycle type
		if (ver == nifv(10, 1, 0, 106)) r.skip(4)!;
		r.skip(8)!;                                         // frequency, start time
		if ((ver >= nifv(10, 1, 0, 104) && ver <= nifv(10, 1, 0, 108)) || (ver >= nifv(10, 2, 0, 0) && ver <= nifv(10, 4, 0, 1))) r.skip(4)!;
		r.skip(4)!;                                         // stop time
		if (ver == nifv(10, 1, 0, 106)) r.skip(1)!;
		r.skip(4)!;                                         // manager
		skip_sized(r)!;                                     // target name
		if (ver >= nifv(10, 1, 0, 113) && ver <= nifv(20, 1, 0, 0)) r.skip(4)!;
	}
}
