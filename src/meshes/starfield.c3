<*
 Starfield models (NIF 20.2.0.7, BS version 172 / 173).

 The scene graph is the .nif's, but a shape (BSGeometry) holds no vertices:
 for each of up to four levels of detail it names a .mesh file by a hash
 path ("27db1231ca978ae51064\5a0996288661b0b67887" =
 geometries\27db1231ca978ae51064\5a0996288661b0b67887.mesh, in the Meshes
 archives). The first level (the most detailed) is read. A shape whose
 flags have bit 0x200 carries that mesh data inline instead.

 BSGeometry, after NiAVObject: bounding sphere (16 bytes), bounding box
 (24), skin, shader property and alpha property references, then four
 times: u8 has mesh; u32 index count, u32 vertex count, u32 flags, sized
 string path.

 A .mesh file (version 1 or 2):
   u32 version; u32 index count; u16 indices (triangles)
   f32 scale; u32 weights per vertex; u32 vertex count;
   i16 × 3 positions (× scale / 32767)
   u32 count; half × 2 UVs; u32 count; half × 2 second UVs (not used);
   u32 count; BGRA bytes vertex colours;
   then normals, tangents, weights, LODs, meshlets: not used here.
 Vertex colours are kept for every shape; whether they tint it is the
 material's (Mesh.set_vertex_use, once the material is read).

 The material is the shader property's name, a .mat path; its textures are
 found later (materials.c3, textures.c3).
*>
module bam::meshes;
import std::io, std::collections::list;
import bam::formats::bin;

<* Gives the bytes (tmem) of a .mesh file, by its path in the archives ("geometries\…\….mesh"). *>
alias GeometryReader = fn char[]?(void* ctx, String path);

const uint GEOMETRY_INLINE @private = 0x200;

<* "27db…\5a09…" → "geometries\27db…\5a09….mesh" (tmem). *>
fn String mesh_file_path(String hash_path)
{
	String p = hash_path.to_lower_tcopy();
	char[] c = (char[])p;
	foreach (&ch : c) if (*ch == '/') *ch = '\\';
	while (p.len && p[0] == '\\') p = p[1..];
	if (p.starts_with("data\\")) p = p[5..];
	if (!p.starts_with("geometries\\")) p = string::tformat("geometries\\%s", p);
	if (!p.ends_with(".mesh")) p = string::tformat("%s.mesh", p);
	return p;
}

fn bool Nif.starfield(&self) @inline => !self.old() && self.bsver >= 172;

<* A Starfield shape. `flags`: its NiAVObject flags. *>
fn void? read_bs_geometry(Nif* nif, bin::Reader* r, uint flags, Transform* world, Mesh* mesh) @private
{
	r.skip(16 + 24)!;                              // bounding sphere, bounding box
	r.skip(4)!;                                    // skin
	int shader = (int)r.u32()!;
	int alpha = (int)r.u32()!;
	Material mat = read_material(nif, { shader, alpha });
	mat.vertex_use = NONE;
	mat.keep_white = true;
	for (int lod = 0; lod < 4; lod++)
	{
		if (!r.u8()!) continue;
		if (flags & GEOMETRY_INLINE)
		{
			// the mesh data itself, as in a .mesh file (only the first level is read)
			read_mesh_data(r, world, mesh, &mat)!;
			return;
		}
		r.skip(12)!;                               // index count, vertex count, flags
		String path = sized_string(r)!;
		if (!nif.geometry)
		{
			mesh.partial = true;
			return;
		}
		char[]? data = nif.geometry(nif.geometry_ctx, mesh_file_path(path));
		if (catch data)
		{
			mesh.missing_geometry++;
			mesh.partial = true;
			return;
		}
		bin::Reader mr = bin::reader(data);
		if (catch read_mesh_data(&mr, world, mesh, &mat))
		{
			mesh.partial = true;
		}
		return;
	}
}

<* The geometry of a .mesh file (or of a shape's inline data), up to its UVs. *>
fn void? read_mesh_data(bin::Reader* r, Transform* world, Mesh* mesh, Material* mat) @private
{
	uint version = r.u32()!;
	if (version == 0 || version > 2) return UNSUPPORTED_NIF~;
	uint ni = r.u32()!;
	char[] idx = r.bytes((sz)ni * 2)!;
	float scale = f32(r)!;
	r.skip(4)!;                                    // weights per vertex
	uint nv = r.u32()!;
	char[] pos = r.bytes((sz)nv * 6)!;
	uint nuv = r.u32()!;
	char[] uvs = r.bytes((sz)nuv * 4)!;
	if (nv > 0xFFFF + 1 || (nuv && nuv != nv)) return BAD_NIF~;
	char[] colors;
	if (try nuv2 = r.u32())
	{
		if (try r.skip((sz)nuv2 * 4))
		{
			if (try ncol = r.u32())
			{
				if (ncol == nv)
				{
					if (try bgra = r.bytes((sz)ncol * 4))
					{
						colors = alloc::new_array(tmem, char, (sz)nv * 4);
						for (sz i = 0; i < (sz)nv; i++)
						{
							colors[i * 4] = bgra[i * 4 + 2];
							colors[i * 4 + 1] = bgra[i * 4 + 1];
							colors[i * 4 + 2] = bgra[i * 4];
							colors[i * 4 + 3] = bgra[i * 4 + 3];
						}
					}
				}
			}
		}
	}

	uint base = (uint)mesh.vertex_count();
	float k = scale / 32767.0f;
	for (uint i = 0; i < nv; i++)
	{
		sz o = (sz)i * 6;
		float[3] p = world.apply(
			(float)(short)read_u16_at(pos, o) * k,
			(float)(short)read_u16_at(pos, o + 2) * k,
			(float)(short)read_u16_at(pos, o + 4) * k);
		mesh.pos.push(p[0]);
		mesh.pos.push(p[1]);
		mesh.pos.push(p[2]);
		if (nuv)
		{
			push_uv(mesh, mat, half_to_float(read_u16_at(uvs, (sz)i * 4)), half_to_float(read_u16_at(uvs, (sz)i * 4 + 2)));
		}
		else
		{
			push_uv(mesh, mat, 0, 0);
		}
	}
	add_colors(mesh, mat, colors, nv);
	begin_part(mesh, mat);
	for (uint t = 0; t + 2 < ni; t += 3)
	{
		sz o = (sz)t * 2;
		add_triangle(mesh, base, nv, read_u16_at(idx, o), read_u16_at(idx, o + 2), read_u16_at(idx, o + 4));
	}
	end_part(mesh);
}
