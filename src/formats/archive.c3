<*
 Format-neutral archive model. Every parser (bsa.c3, ba2.c3) fills an Archive,
 and every consumer (GUI, extraction jobs, CLI) works with it only.
*>
module bam::formats;
import std::io, std::io::file, std::io::file::mmap, std::io::path, std::collections::list;
import std::core::mem::allocators, std::atomic;
import bam::formats::codec, bam::formats::bin, bam::formats::dds, bam::formats::bsa, bam::formats::ba2;

excuse NOT_AN_ARCHIVE, UNSUPPORTED_VERSION, CORRUPT_ARCHIVE, ENTRY_OUT_OF_RANGE, NAME_TOO_LONG, EMPTY_ARCHIVE;

enum ArchiveKind : char
{
	TES3_BSA,
	TES4_BSA,
	BA2_GNRL,
	BA2_DX10,
}

fn String ArchiveKind.label(self)
{
	switch (self)
	{
		case TES3_BSA: return "BSA (Morrowind)";
		case TES4_BSA: return "BSA";
		case BA2_GNRL: return "BA2 General";
		case BA2_DX10: return "BA2 Textures";
	}
}

<* One file inside an archive. *>
struct Entry
{
	String path;        // normalized: lowercase, backslash separated ("textures\armor\iron.dds")
	ulong offset;       // start of the stored payload in the archive file
	uint packed_size;   // bytes stored at offset (== size when not compressed)
	uint size;          // uncompressed size (for DX10: including the rebuilt DDS header)
	bool compressed;
	// BA2 DX10 only
	uint first_chunk;
	char chunk_count;
	DdsInfo tex;
}

<* A BA2 texture chunk: a contiguous range of mip levels. *>
struct Chunk
{
	ulong offset;
	uint packed_size;   // 0: stored uncompressed
	uint size;
	ushort start_mip;
	ushort end_mip;
}

struct Archive
{
	String file_path;
	ArchiveKind kind;
	uint version;
	uint archive_flags;    // TES4 BSA flags
	uint file_flags;       // TES4 BSA content flags
	Codec codec;
	List{Entry} entries;
	List{Chunk} chunks;
	ulong total_size;      // sum of uncompressed sizes
	FileMmap map;
	char[] data;
	DynamicArenaAllocator names;
}

<*
 Opens and parses an archive. The file stays memory mapped until close();
 reading entries is thread safe.
*>
fn Archive*? open(String file_path)
{
	Archive* a = mem::new(Archive);
	defer catch mem::free(a);
	a.names.init(mem, 64 * 1024);
	defer catch a.names.free();
	a.entries.init(mem);
	defer catch a.entries.free();
	a.chunks.init(mem);
	defer catch a.chunks.free();
	a.file_path = file_path.copy(&a.names);

	long? size = file::get_size(file_path);
	if (catch err = size) return err~;
	if (size < 12) return NOT_AN_ARCHIVE~;

	// the length is passed explicitly: the std File.size() overflows past 2 GB on Windows
	a.map = file::mmap_open(file_path, "rb", 0, (sz)size)!;
	defer catch (void)a.map.destroy();
	a.data = a.map.bytes();

	uint magic = bin::read_u32_at(a.data, 0);
	switch (magic)
	{
		case 0x00000100:
			bsa::parse_tes3(a)!;
		case 0x00415342: // "BSA\0"
			bsa::parse_tes4(a)!;
		case 0x58445442: // "BTDX"
			ba2::parse(a)!;
		default:
			return NOT_AN_ARCHIVE~;
	}
	foreach (&e : a.entries) a.total_size += e.size;
	return a;
}

fn void Archive.close(&self)
{
	(void)self.map.destroy();
	self.entries.free();
	self.chunks.free();
	self.names.free();
	mem::free(self);
}

fn sz Archive.len(&self) @inline => self.entries.len();

fn String Archive.version_label(&self)
{
	switch (self.kind)
	{
		case TES3_BSA: return "TES3";
		case TES4_BSA:
			switch (self.version)
			{
				case 103: return "v103 (Oblivion)";
				case 104: return "v104 (FO3/FNV/Skyrim LE)";
				case 105: return "v105 (Skyrim SE)";
				default: return "BSA";
			}
		case BA2_GNRL:
		case BA2_DX10:
			switch (self.version)
			{
				case 1: return "v1 (Fallout 4)";
				case 2: return "v2 (Starfield)";
				case 3: return "v3 (Starfield)";
				case 7:
				case 8: return "v8 (Fallout 4 NG)";
				default: return "BA2";
			}
	}
}

<*
 Reads and decompresses one entry. Thread safe.
*>
fn char[]? Archive.read(&self, Allocator allocator, sz index)
{
	if (index < 0 || index >= self.entries.len()) return ENTRY_OUT_OF_RANGE~;
	Entry* e = self.entries.get_ref(index);
	if (self.kind == BA2_DX10) return ba2::read_texture(self, allocator, e);
	if (e.offset + e.packed_size > self.data.len) return CORRUPT_ARCHIVE~;
	char[] stored = self.data[e.offset:e.packed_size];
	if (!e.compressed) return codec::decompress(allocator, NONE, stored, e.size);
	return codec::decompress(allocator, self.codec, stored, e.size);
}

<*
 Extracts one entry below `out_dir`, creating directories as needed.
*>
fn void? Archive.extract(&self, sz index, String out_dir)
{
	@pool()
	{
		self.extract_as(index, path_join(tmem, out_dir, self.entries[index].path))!;
	};
}

<* Extracts one entry to the file `target`, creating its folders. *>
fn void? Archive.extract_as(&self, sz index, String target)
{
	@pool()
	{
		char[] bytes = self.read(tmem, index)!;
		disk_writes.add(1);   // from here on the time goes to the disk
		defer disk_writes.sub(1);
		String? dir = target.path_tdirname();
		if (try dir)
		{
			// Several workers may create the same folders at once: retry until it exists.
			for (int attempt = 0; attempt < 4 && !file::is_dir(dir); attempt++) (void)path::mkdir(dir, true);
		}
		file::save(target, bytes)!;
	};
}

<*
 How many threads are creating or writing an output file right now. The UI
 reads it to tell a disk that cannot keep up from slow work.
*>
Atomic{int} disk_writes;

<*
 Joins a directory and an archive path, using the separator of the OS.
 The result is one plain, zero-terminated allocation of `allocator`
 (free() takes its .ptr).
*>
fn String path_join(Allocator allocator, String dir, String rel)
{
	bool sep = dir.len > 0 && dir[^1] != '/' && dir[^1] != '\\';
	sz len = dir.len + (sep ? 1 : 0) + rel.len;
	char[] out = alloc::alloc_array(allocator, char, len + 1);
	out[:dir.len] = dir[..];
	sz o = dir.len;
	if (sep) out[o++] = path::PREFERRED_SEPARATOR;
	foreach (c : rel) out[o++] = c == '\\' || c == '/' ? (char)path::PREFERRED_SEPARATOR : c;
	out[len] = 0;
	return (String)out[:len];
}

<* Lowercase, backslash separated, no leading separator. Result allocated with `allocator`. *>
fn String normalize_path(Allocator allocator, String p)
{
	while (p.len > 0 && (p[0] == '\\' || p[0] == '/')) p = p[1..];
	char[] out = alloc::alloc_array(allocator, char, p.len);
	foreach (i, c : p)
	{
		if (c == '/') c = '\\';
		if (c >= 'A' && c <= 'Z') c += 32;
		out[i] = c;
	}
	return (String)out;
}

<* Splits "a\b\c.dds" into ("a\b", "c.dds"). *>
fn String[2] split_dir(String p)
{
	for (sz i = p.len - 1; i >= 0; i--)
	{
		if (p[i] == '\\') return { p[:i], p[i + 1..] };
	}
	return { "", p };
}

<* Splits "c.dds" into ("c", ".dds"). *>
fn String[2] split_ext(String name)
{
	for (sz i = name.len - 1; i >= 0; i--)
	{
		if (name[i] == '.') return { name[:i], name[i..] };
		if (name[i] == '\\') break;
	}
	return { name, "" };
}

<* File type shown in the grid: the extension in upper case. *>
fn String type_of(String p)
{
	String ext = split_ext(split_dir(p)[1])[1];
	if (ext.len <= 1) return "FILE";
	return ext[1..];
}
