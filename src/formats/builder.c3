<*
 Archive creation.

 The build is split so the thread pool can do the heavy part:
   1. add()     — collect files (UI thread)
   2. layout()  — sort into the order the format requires, plan texture chunks
   3. begin()   — open the output and reserve room for the header
   4. pack(i)   — read + compress one file. Thread safe, called from workers.
   5. commit(i) — append a packed file to the output, in order (one thread)
   6. finish()  — write the name table and the header
*>
module bam::formats;
import std::io, std::io::file, std::collections::list, std::math;
import std::core::mem::allocators;
import bam::formats::codec, bam::formats::bin, bam::formats::dds, bam::formats::bsa, bam::formats::ba2;

const char MAX_CHUNKS = 8;

excuse ARCHIVE_TOO_LARGE, NOTHING_TO_BUILD, WRONG_FILE_TYPE;

enum Target : char
{
	MORROWIND,
	OBLIVION,
	FALLOUT3_SKYRIM_LE,
	SKYRIM_SE,
	FO4_GENERAL,
	FO4_TEXTURES,
	FO4NG_GENERAL,
	FO4NG_TEXTURES,
	STARFIELD_GENERAL,
	STARFIELD_TEXTURES,
}

fn String Target.label(self)
{
	switch (self)
	{
		case MORROWIND: return "BSA (Morrowind)";
		case OBLIVION: return "BSA v103 (Oblivion)";
		case FALLOUT3_SKYRIM_LE: return "BSA v104 (FO3 / FNV / Skyrim LE)";
		case SKYRIM_SE: return "BSA v105 (Skyrim SE / AE)";
		case FO4_GENERAL: return "BA2 General (Fallout 4 / 76)";
		case FO4_TEXTURES: return "BA2 Textures (Fallout 4 / 76)";
		case FO4NG_GENERAL: return "BA2 General (Fallout 4 Next-Gen)";
		case FO4NG_TEXTURES: return "BA2 Textures (Fallout 4 Next-Gen)";
		case STARFIELD_GENERAL: return "BA2 General (Starfield)";
		case STARFIELD_TEXTURES: return "BA2 Textures (Starfield)";
	}
}

fn uint Target.version(self)
{
	switch (self)
	{
		case MORROWIND: return 0x100;
		case OBLIVION: return 103;
		case FALLOUT3_SKYRIM_LE: return 104;
		case SKYRIM_SE: return 105;
		case FO4_GENERAL:
		case FO4_TEXTURES: return 1;
		case FO4NG_GENERAL:
		case FO4NG_TEXTURES: return 8;
		case STARFIELD_GENERAL: return 2;
		case STARFIELD_TEXTURES: return 3;
	}
}

fn bool Target.is_ba2(self) => self >= FO4_GENERAL;
fn bool Target.is_texture(self) => self == FO4_TEXTURES || self == FO4NG_TEXTURES || self == STARFIELD_TEXTURES;
fn bool Target.can_compress(self) => self != MORROWIND;
fn String Target.extension(self) => self.is_ba2() ? "ba2" : "bsa";

fn Codec Target.codec(self)
{
	switch (self)
	{
		case MORROWIND: return NONE;
		case SKYRIM_SE: return LZ4_FRAME;
		case STARFIELD_TEXTURES: return LZ4_BLOCK;
		default: return ZLIB;
	}
}

fn String Target.codec_label(self)
{
	switch (self.codec())
	{
		case NONE: return "None";
		case ZLIB: return "zlib";
		case LZ4_FRAME: return "LZ4 (frame)";
		case LZ4_BLOCK: return "LZ4 (block)";
	}
}

struct BuildOptions
{
	Target target;
	bool compress;
	int level;           // zlib 1..9
	bool retain_strings; // TES4: keep names in memory at startup
	bool embed_names;    // TES4 v104+: full path stored before each file's data
	bool align_blocks;   // pad file data to 16 byte boundaries
	bool split_textures; // a set of archives as CAO makes it: textures in their own (split.c3)
	bool auto_flags;     // TES4: retain strings / embed names / retain file names from what the archive holds, as CAO
	bool retain_names;   // TES4: "retain file names" (0x10); set by auto_flags for sounds
}

struct ChunkPlan
{
	ushort start_mip;
	ushort end_mip;
	uint size;
	uint packed;
	bool compressed;
	ulong offset;
}

struct BuildItem
{
	String path;      // normalized archive path
	String source;    // file on disk
	ulong source_size;
	// results of commit
	ulong offset;
	uint packed;
	uint size;
	bool compressed;
	// textures
	DdsInfo tex;
	char chunk_count;
	ChunkPlan[MAX_CHUNKS] chunks;
}

struct Packed
{
	char[] data;
	uint size;
	bool compressed;
	uint[MAX_CHUNKS] chunk_packed;
	bool[MAX_CHUNKS] chunk_compressed;
}

struct Builder
{
	BuildOptions opt;
	List{BuildItem} items;
	DynamicArenaAllocator strings;
	File out;
	bool is_open;
	ulong cursor;
	ulong data_start;
	ulong bytes_in;
	ulong bytes_out;
}

fn void Builder.init(&self, BuildOptions opt)
{
	*self = { .opt = opt };
	self.items.init(mem);
	self.strings.init(mem, 64 * 1024);
}

fn void Builder.free(&self)
{
	if (self.is_open) (void)self.out.close();
	self.is_open = false;
	self.items.free();
	self.strings.free();
}

<* Adds a file. `archive_path` is relative to the archive root ("meshes\a.nif"). *>
fn void? Builder.add(&self, String archive_path, String source)
{
	long size = file::get_size(source)!;
	if (size > (long)uint::max) return ARCHIVE_TOO_LARGE~;
	String p = normalize_path(&self.strings, archive_path);
	if (p.len > 255 && !self.opt.target.is_ba2()) return NAME_TOO_LONG~;
	self.items.push({ .path = p, .source = source.copy(&self.strings), .source_size = (ulong)size });
}

fn void? Builder.layout(&self)
{
	if (!self.items.len()) return NOTHING_TO_BUILD~;
	Target t = self.opt.target;
	if (t.is_texture())
	{
		foreach (&item : self.items)
		{
			if (!item.path.ends_with(".dds")) return WRONG_FILE_TYPE~;
		}
		ba2::plan_textures(self)!;
	}
	switch
	{
		case t == MORROWIND:
			bsa::tes3_sort(self);
			self.data_start = bsa::tes3_header_size(self);
		case !t.is_ba2():
			if (self.opt.auto_flags) self.auto_flags();
			bsa::tes4_sort(self);
			self.data_start = bsa::tes4_header_size(self);
		default:
			self.data_start = ba2::header_size(t.version()) + ba2::records_size(self);
	}
}

<*
 The flags CAO (btu) gives a BSA, from what it holds: retain strings with
 meshes, embedded names with textures (as Bethesda's texture archives),
 retain file names with sounds.
*>
fn void Builder.auto_flags(&self) @private
{
	uint content = 0;
	foreach (&item : self.items) content |= bsa::tes4_file_flag(item.path);
	self.opt.retain_strings = (content & 0x1) != 0;
	self.opt.embed_names = (content & 0x2) != 0 && self.opt.target.version() >= 104;
	self.opt.retain_names = (content & (0x8 | 0x10)) != 0;
}

<* Sounds, scripts, strings … are stored: the game streams or reads them whole (split.c3). *>
fn bool compressible(String path) => !is_incompressible(path) && split_ext(split_dir(path)[1])[1] != ".mp3";

<* Reads and compresses one item. Thread safe. *>
fn Packed? Builder.pack(&self, sz index, Allocator allocator)
{
	BuildItem* item = self.items.get_ref(index);
	Target t = self.opt.target;
	Packed p;
	@pool()
	{
		char[] raw = file::load(tmem, item.source)!;
		p.size = (uint)raw.len;
		if (t.is_texture())
		{
			char[] body = raw[item.tex.header_size..];
			List{char} out;
			out.init(allocator, body.len);
			defer catch out.free();
			sz pos = 0;
			for (char c = 0; c < item.chunk_count; c++)
			{
				ChunkPlan* ch = &item.chunks[c];
				char[] part = body[pos:ch.size];
				pos += ch.size;
				char[]? z = self.opt.compress ? codec::compress(tmem, t.codec(), part, self.opt.level) : NOTHING_TO_BUILD~;
				if (try z && z.len < part.len)
				{
					out.push_all(z);
					p.chunk_packed[c] = (uint)z.len;
					p.chunk_compressed[c] = true;
				}
				else
				{
					out.push_all(part);
					p.chunk_packed[c] = (uint)part.len;
				}
			}
			p.data = out.array_view();
			p.compressed = self.opt.compress;
			return p;
		}
		bool want = self.opt.compress && t.can_compress() && compressible(item.path);
		char[]? z = want ? codec::compress(tmem, t.codec(), raw, self.opt.level) : NOTHING_TO_BUILD~;
		bool use = false;
		if (try z) use = z.len + 4 < raw.len;
		char[] payload = use ? z!! : raw;
		bool embed = !t.is_ba2() && t != MORROWIND && self.opt.embed_names && t.version() >= 104;
		sz extra = (embed ? item.path.len + 1 : 0) + (use && !t.is_ba2() ? 4 : 0);
		char[] blob = alloc::alloc_array(allocator, char, payload.len + extra);
		sz o = 0;
		if (embed)
		{
			blob[0] = (char)item.path.len;
			blob[1:item.path.len] = item.path[..];
			o = item.path.len + 1;
		}
		if (use && !t.is_ba2())
		{
			bin::put_u32(blob, o, (uint)raw.len);
			o += 4;
		}
		blob[o:payload.len] = payload[..];
		p.data = blob;
		p.compressed = use;
		return p;
	};
}

fn void? Builder.begin(&self, String out_path)
{
	self.out = file::open(out_path, "wb")!;
	self.is_open = true;
	// reserve the header, written by finish()
	@pool()
	{
		char[] zeros = mem::talloc_array(char, (sz)self.data_start);
		zeros[..] = 0;
		self.out.write(zeros)!;
	};
	self.cursor = self.data_start;
}

<* Appends a packed item. Must be called in index order, from one thread. *>
fn void? Builder.commit(&self, sz index, Packed* p)
{
	BuildItem* item = self.items.get_ref(index);
	if (self.opt.align_blocks)
	{
		ulong pad = (16 - (self.cursor & 15)) & 15;
		if (pad)
		{
			char[16] zeros;
			self.out.write(zeros[:pad])!;
			self.cursor += pad;
		}
	}
	item.offset = self.cursor;
	item.packed = (uint)p.data.len;
	item.size = p.size;
	item.compressed = p.compressed;
	if (self.opt.target.is_texture())
	{
		ulong off = self.cursor;
		for (char c = 0; c < item.chunk_count; c++)
		{
			item.chunks[c].offset = off;
			item.chunks[c].packed = p.chunk_packed[c];
			item.chunks[c].compressed = p.chunk_compressed[c];
			off += p.chunk_packed[c];
		}
	}
	if (!self.opt.target.is_ba2() && self.cursor + p.data.len > (ulong)uint::max) return ARCHIVE_TOO_LARGE~;
	disk_writes.add(1);
	defer disk_writes.sub(1);
	self.out.write(p.data)!;
	self.cursor += p.data.len;
	self.bytes_in += p.size;
	self.bytes_out += p.data.len;
}

fn void? Builder.finish(&self)
{
	Writer w;
	w.init(mem, (sz)self.data_start + 1024);
	defer w.free();
	Target t = self.opt.target;
	switch
	{
		case t == MORROWIND:
			bsa::tes3_write_header(self, &w);
		case !t.is_ba2():
			bsa::tes4_write_header(self, &w)!;
		default:
			Writer names;
			names.init(mem);
			defer names.free();
			ba2::write_names(self, &names);
			self.out.write(names.view())!;
			ba2::write_header(self, &w, self.cursor);
	}
	assert(w.len() == (sz)self.data_start, "header size %d != planned %d", w.len(), self.data_start);
	self.out.seek(0)!;
	self.out.write(w.view())!;
	self.out.close()!;
	self.is_open = false;
}
