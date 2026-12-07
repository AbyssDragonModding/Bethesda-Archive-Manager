<*
 The files a model needs besides itself, for "Extract Selected": the
 textures it names, its material files and the textures those name, and
 (Starfield) its .mesh files. All as archive paths ("textures\…",
 "materials\…", "geometries\…"), so extracting them next to the model keeps
 the layout the game reads.

 What a .nif names:
 - BSShaderTextureSet: every texture (diffuse, normal, glow, …);
 - shader properties (BSLightingShaderProperty, BSEffectShaderProperty, the
   Fallout 3 era ones): the textures written in them; from Fallout 4 on, the
   property's name when it is a material (.bgsm / .bgem, Starfield .mat);
 - NiSourceTexture: its file (Morrowind and Oblivion through the parts, as
   the preview reads them);
 - BSGeometry (Starfield): the .mesh file of each level of detail.
 A material file is read in turn for its textures: .bgsm / .bgem (binary),
 .mat (JSON). The game's own Starfield materials are no files: their
 textures come from the material databases of the Data folder, and the
 .mat is then neither extracted nor counted as missing.
*>
module bam::meshes;
import std::io, std::io::file, std::io::path, std::collections::list, std::math;
import bam::formats, bam::formats::bin;

<* Whether a file (archive path) can be extracted. *>
alias FileExists = fn bool(void* ctx, String path);

<* Where a model's files are looked for. *>
struct RelatedSource
{
	void* ctx;
	FileExists exists;
	GeometryReader read;   // the bytes of a material file (tmem)
	String data_dir;       // for Starfield's material databases ("" none)
}

<* The paths (normalized, allocated with `allocator`) a .nif names directly. *>
fn void? model_references(char[] data, List{String}* out, Allocator allocator)
{
	Nif nif;
	@pool()
	{
		read_header(&nif, data)!;
		if (nif.old())
		{
			// Morrowind, Oblivion: the textures of the shapes the preview reads
			Mesh m = load(data, tmem)!;
			foreach (&p : m.parts) if (p.texture.len) add_unique_string(out, normalize_texture_path(p.texture), allocator);
			return;
		}
		for (int b = 0; b < nif.read_blocks; b++)
		{
			String type = nif.type(b);
			bin::Reader r = nif.block(b)!;
			if (type == "BSShaderTextureSet")
			{
				uint n = r.u32()!;
				for (uint i = 0; i < n && r.remaining() >= 4; i++)
				{
					String t = sized_string(&r)!;
					if (t.len) add_unique_string(out, normalize_texture_path(t), allocator);
				}
				continue;
			}
			if (type == "BSGeometry" && nif.starfield())
			{
				geometry_references(&nif, &r, out, allocator)!;
				continue;
			}
			if (type == "NiSourceTexture")
			{
				// NiObjectNET, then "use external" and the file name's index in the string table
				read_net(&nif, &r)!;
				if (r.u8()! == 0) continue;
				uint s = r.u32()!;
				if (s < nif.strings.len && nif.strings[s].len) add_unique_string(out, normalize_texture_path(nif.strings[s]), allocator);
				continue;
			}
			if (!type.ends_with("ShaderProperty")) continue;
			if (nif.bsver >= 130)
			{
				// the name: a material file from Fallout 4 on
				String name = shader_name(&nif, (int)b);
				String lower = name.to_lower_tcopy();
				if (lower.ends_with(".bgsm") || lower.ends_with(".bgem") || lower.ends_with(".mat"))
				{
					add_unique_string(out, normalize_material_path(name), allocator);
				}
			}
			if (nif.starfield()) continue;
			// textures written in the property itself (effect shaders, Fallout 3 era shaders)
			List{String} found;
			found.init(tmem);
			bgsm_textures(nif.data[nif.start[b]:nif.size[b]], &found, tmem);
			foreach (t : found) add_unique_string(out, normalize_texture_path(t), allocator);
		}
	};
}

fn void? geometry_references(Nif* nif, bin::Reader* r, List{String}* out, Allocator allocator) @private
{
	bool hidden;
	uint flags;
	read_av(nif, r, &hidden, null, &flags)!;
	if (flags & GEOMETRY_INLINE) return;
	r.skip(16 + 24 + 12)!;                       // bounds, skin, shader, alpha
	for (int lod = 0; lod < 4; lod++)
	{
		if (!r.u8()!) continue;
		r.skip(12)!;
		String path = sized_string(r)!;
		if (path.len) add_unique_string(out, mesh_file_path(path), allocator);
	}
}

<*
 Every file `nif` needs that can be found (`found`), and those that can't
 (`missing`); both normalized archive paths allocated with `allocator`,
 without repeats. Material files are followed to their textures.
*>
fn void? related_files(char[] nif, RelatedSource* src, List{String}* found, List{String}* missing, Allocator allocator)
{
	@pool()
	{
		List{String} queue;
		queue.init(tmem);
		model_references(nif, &queue, tmem)!;
		for (sz i = 0; i < queue.len(); i++)
		{
			String path = queue[i];
			if (contains(found, path) || contains(missing, path)) continue;
			bool is_mat = path.ends_with(".mat");
			bool is_bgsm = path.ends_with(".bgsm") || path.ends_with(".bgem");
			if (!src.exists(src.ctx, path))
			{
				if (is_mat && src.data_dir.len)
				{
					// a material of the game's databases: its textures, not the file
					List{String} textures;
					textures.init(tmem);
					if (material_textures(path, src.data_dir, null, &textures, tmem))
					{
						foreach (t : textures) add_unique_string(&queue, normalize_texture_path(t), tmem);
						continue;
					}
				}
				missing.push(path.copy(allocator));
				continue;
			}
			found.push(path.copy(allocator));
			if (!is_mat && !is_bgsm) continue;
			char[]? bytes = src.read(src.ctx, path);
			if (catch bytes) continue;
			List{String} textures;
			textures.init(tmem);
			if (is_bgsm)
			{
				bgsm_textures(bytes, &textures, tmem);
			}
			else
			{
				(void)mat_file_textures((String)bytes, &textures, tmem);
			}
			foreach (t : textures) add_unique_string(&queue, normalize_texture_path(t), tmem);
		}
	};
}

fn bool contains(List{String}* list, String s) @private
{
	foreach (x : *list) if (x == s) return true;
	return false;
}

<*
 A Starfield .nif holds no shapes: it names .mesh files (geometries\…).
 NifSkope looks for them in the folder of the .nif it opens, unless that
 folder is under meshes\ (then only in the game folder set in NifSkope).
 So the .nif goes into a folder of its own (bam_preview\<name>\) with its
 .mesh files in geometries\ beside it, found where the preview finds them
 (its archive, the Data folder, the folder's other archives). Returns the
 .nif's path (tmem), or NOT_STARFIELD for any other file.
*>
faultdef NOT_STARFIELD;

fn String? extract_for_nifskope(Archive* archive, sz index, String preview_dir)
{
	String file = archive.entries[index].path;
	if (!file.to_lower_tcopy().ends_with(".nif")) return NOT_STARFIELD~;
	char[] data = archive.read(tmem, index)!;
	List{String} refs;
	refs.init(tmem);
	if (catch meshes::model_references(data, &refs, tmem)) return NOT_STARFIELD~;
	List{String} geometry;
	geometry.init(tmem);
	foreach (p : refs) if (p.to_lower_tcopy().starts_with("geometries\\")) geometry.push(p);
	if (!geometry.len()) return NOT_STARFIELD~;

	String name = file[(file.rindex_of_char('\\') ?? -1) + 1..];
	String stem = name[:name.rindex_of_char('.') ?? name.len];
	String dir = formats::path_join(tmem, preview_dir, stem);
	(void)path::mkdir(dir, true);
	String target = formats::path_join(tmem, dir, name);
	file::save(target, data)!;
	// the archive's Data folder: where the other archives and loose files are
	String apath = archive.file_path;
	sz slash = math::max(apath.rindex_of_char('\\') ?? -1, apath.rindex_of_char('/') ?? -1);
	String data_dir = slash > 0 ? apath[:slash] : "";
	foreach (g : geometry)
	{
		char[]? bytes = meshes::find_file(g, data_dir, archive);
		if (catch bytes) continue;
		String out = formats::path_join(tmem, dir, g);
		sz end = out.rindex_of_char('\\') ?? 0;
		(void)path::mkdir(out[:end], true);
		(void)file::save(out, bytes);
	}
	return target;
}
