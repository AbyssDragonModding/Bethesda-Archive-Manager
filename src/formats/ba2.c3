<*
 BA2 (BTDX) archives.
   v1      : Fallout 4, Fallout 76, Skyrim (Creation Club) — zlib
   v7 / v8 : Fallout 4 next-gen update — zlib
   v2      : Starfield general — zlib
   v3      : Starfield textures — zlib or LZ4 block (compression method 3)
 Types: GNRL (general files) and DX10 (textures split into mip chunks).
*>
module bam::formats::ba2;
import std::io, std::collections::list;
import bam::formats, bam::formats::bin, bam::formats::codec, bam::formats::dds;

const uint MAGIC = 0x58445442;   // "BTDX"
const uint TYPE_GNRL = 0x4C524E47;
const uint TYPE_DX10 = 0x30315844;
const uint ALIGN_MARKER = 0xBAADF00D;

// ---------------------------------------------------------------- hashes

uint[256] crc_table @private;
bool crc_ready @private;

fn void crc_init() @private
{
	if (crc_ready) return;
	for (uint i = 0; i < 256; i++)
	{
		uint c = i;
		for (int k = 0; k < 8; k++) c = (c & 1) ? 0xEDB88320 ^ (c >> 1) : c >> 1;
		crc_table[i] = c;
	}
	crc_ready = true;
}

<* The CRC32 variant used for BA2 names: no initial or final inversion. *>
fn uint name_hash(String s)
{
	crc_init();
	uint h = 0;
	foreach (c : s) h = (h >> 8) ^ crc_table[(h ^ c) & 0xFF];
	return h;
}

fn uint ext_code(String path)
{
	String ext = formats::split_ext(formats::split_dir(path)[1])[1];
	uint code = 0;
	for (sz i = 1; i < ext.len && i <= 4; i++) code |= (uint)ext[i] << ((i - 1) * 8);
	return code;
}

// ---------------------------------------------------------------- reading

fn void? parse(Archive* a)
{
	Reader r = bin::reader(a.data);
	r.u32()!;
	uint version = r.u32()!;
	uint type = r.u32()!;
	uint count = r.u32()!;
	ulong names_offset = r.u64()!;
	switch (version)
	{
		case 1:
		case 7:
		case 8:
			a.codec = ZLIB;
		case 2:
			r.skip(8)!;
			a.codec = ZLIB;
		case 3:
			r.skip(8)!;
			uint method = r.u32()!;
			a.codec = method == 3 ? LZ4_BLOCK : ZLIB;
		default:
			return formats::UNSUPPORTED_VERSION~;
	}
	a.version = version;
	switch (type)
	{
		case TYPE_GNRL: a.kind = BA2_GNRL;
		case TYPE_DX10: a.kind = BA2_DX10;
		default: return formats::UNSUPPORTED_VERSION~;
	}
	if (names_offset > a.data.len) return formats::CORRUPT_ARCHIVE~;
	Reader names = bin::reader(a.data);
	bool has_names = names_offset != 0;
	if (has_names) names.seek((sz)names_offset)!;
	a.entries.reserve(count);
	for (uint i = 0; i < count; i++)
	{
		Entry e;
		r.u32()!; // name hash
		r.u32()!; // extension
		r.u32()!; // dir hash
		r.u8()!;
		char chunks = r.u8()!;
		ushort record_size = r.u16()!; // 0x10 for GNRL, 0x18 for DX10
		if (a.kind == BA2_GNRL)
		{
			// every game writes exactly one chunk per general file
			if (chunks != 1 || record_size != 0x10) return formats::UNSUPPORTED_VERSION~;
			e.offset = r.u64()!;
			uint packed = r.u32()!;
			e.size = r.u32()!;
			if (r.u32()! != ALIGN_MARKER) return formats::CORRUPT_ARCHIVE~;
			e.compressed = packed != 0;
			e.packed_size = packed ? packed : e.size;
			if (e.offset + e.packed_size > a.data.len) return formats::CORRUPT_ARCHIVE~;
		}
		else
		{
			if (record_size != 0x18) return formats::CORRUPT_ARCHIVE~;
			e.tex.height = r.u16()!;
			e.tex.width = r.u16()!;
			e.tex.mips = r.u8()!;
			e.tex.dxgi = r.u8()!;
			e.tex.cubemap = (r.u8()! & 1) != 0;
			r.u8()!; // tile mode
			e.first_chunk = (uint)a.chunks.len();
			e.chunk_count = chunks;
			ulong total = 0;
			ulong stored = 0;
			for (char c = 0; c < chunks; c++)
			{
				Chunk ch;
				ch.offset = r.u64()!;
				ch.packed_size = r.u32()!;
				ch.size = r.u32()!;
				ch.start_mip = r.u16()!;
				ch.end_mip = r.u16()!;
				if (r.u32()! != ALIGN_MARKER) return formats::CORRUPT_ARCHIVE~;
				if (ch.offset + (ch.packed_size ? ch.packed_size : ch.size) > a.data.len) return formats::CORRUPT_ARCHIVE~;
				total += ch.size;
				stored += ch.packed_size ? ch.packed_size : ch.size;
				if (ch.packed_size) e.compressed = true;
				a.chunks.push(ch);
			}
			e.tex.header_size = dds::header_size_for(e.tex.dxgi);
			e.size = (uint)(total + e.tex.header_size);
			e.packed_size = (uint)stored;
		}
		String name;
		if (has_names)
		{
			name = names.wstring()!;
		}
		else
		{
			name = string::tformat("file_%06d", i);
		}
		e.path = formats::normalize_path(&a.names, name);
		a.entries.push(e);
	}
}

<* Rebuilds a .dds file from the header fields and the mip chunks. *>
fn char[]? read_texture(Archive* a, Allocator allocator, Entry* e)
{
	char[] out = alloc::alloc_array(allocator, char, e.size);
	defer catch alloc::free(allocator, out.ptr);
	sz pos = dds::build(&e.tex, out);
	for (uint c = 0; c < e.chunk_count; c++)
	{
		Chunk* ch = a.chunks.get_ref((sz)(e.first_chunk + c));
		if (pos + ch.size > out.len) return formats::CORRUPT_ARCHIVE~;
		char[] dest = out[pos:ch.size];
		if (ch.packed_size)
		{
			char[] src = a.data[ch.offset:ch.packed_size];
			if (a.codec == LZ4_BLOCK)
			{
				sz n = codec::lz4_block_decompress(src, dest)!;
				if (n != ch.size) return codec::SIZE_MISMATCH~;
			}
			else
			{
				@pool()
				{
					char[] raw = codec::decompress(tmem, ZLIB, src, ch.size)!;
					dest[..] = raw[..];
				};
			}
		}
		else
		{
			dest[..] = a.data[ch.offset:ch.size];
		}
		pos += ch.size;
	}
	return out;
}

// ---------------------------------------------------------------- writing

fn uint header_size(uint version)
{
	switch (version)
	{
		case 2: return 32;
		case 3: return 36;
		default: return 24;
	}
}

<* Reads the DDS header of each texture and splits its mips into chunks. *>
fn void? plan_textures(Builder* b)
{
	foreach (&item : b.items)
	{
		char[dds::DX10_HEADER] head;
		File f = file::open(item.source, "rb")!;
		defer (void)f.close();
		sz n = f.read(&head)!;
		DdsInfo info = dds::parse(head[:n])!;
		item.tex = info;
		ulong body = item.source_size - info.header_size;
		item.chunk_count = 0;
		if (info.cubemap || info.mips <= 1)
		{
			item.chunks[0] = { .start_mip = 0, .end_mip = (ushort)(info.mips - 1), .size = (uint)body };
			item.chunk_count = 1;
			continue;
		}
		// Large mips get their own chunk; the small tail shares the last one.
		ulong consumed = 0;
		bool tail = false;
		for (uint m = 0; m < info.mips; m++)
		{
			ulong size = dds::mip_size(info.dxgi, info.width, info.height, m);
			if (item.chunk_count == 0 || (!tail && item.chunk_count < formats::MAX_CHUNKS))
			{
				item.chunks[item.chunk_count] = { .start_mip = (ushort)m, .end_mip = (ushort)m, .size = (uint)size };
				item.chunk_count++;
				if (size < 0x40000) tail = true;
			}
			else
			{
				item.chunks[item.chunk_count - 1].end_mip = (ushort)m;
				item.chunks[item.chunk_count - 1].size += (uint)size;
			}
			consumed += size;
		}
		// any trailing bytes (odd files) go to the last chunk
		if (consumed < body) item.chunks[item.chunk_count - 1].size += (uint)(body - consumed);
		if (consumed > body) return dds::UNSUPPORTED_DDS~;
	}
}

fn ulong records_size(Builder* b)
{
	if (!b.opt.target.is_texture()) return (ulong)b.items.len() * 36;
	ulong total = 0;
	foreach (&item : b.items) total += 24 + (ulong)item.chunk_count * 24;
	return total;
}

fn void write_header(Builder* b, Writer* w, ulong names_offset)
{
	uint version = b.opt.target.version();
	bool tex = b.opt.target.is_texture();
	w.u32(MAGIC);
	w.u32(version);
	w.u32(tex ? TYPE_DX10 : TYPE_GNRL);
	w.u32((uint)b.items.len());
	w.u64(names_offset);
	if (version == 2 || version == 3)
	{
		w.u32(1);
		w.u32(0);
	}
	if (version == 3) w.u32(b.opt.target.codec() == LZ4_BLOCK ? 3 : 0);
	foreach (&item : b.items)
	{
		String[2] dir_file = formats::split_dir(item.path);
		String stem = formats::split_ext(dir_file[1])[0];
		w.u32(name_hash(stem));
		w.u32(ext_code(item.path));
		w.u32(name_hash(dir_file[0]));
		if (!tex)
		{
			w.u32(0x00100100);
			w.u64(item.offset);
			w.u32(item.compressed ? item.packed : 0);
			w.u32(item.size);
			w.u32(ALIGN_MARKER);
			continue;
		}
		w.u8(0);
		w.u8(item.chunk_count);
		w.u16(24);
		w.u16((ushort)item.tex.height);
		w.u16((ushort)item.tex.width);
		w.u8((char)item.tex.mips);
		w.u8(item.tex.dxgi);
		w.u8(item.tex.cubemap ? 1 : 0);
		w.u8(8);
		for (char c = 0; c < item.chunk_count; c++)
		{
			ChunkPlan* ch = &item.chunks[c];
			w.u64(ch.offset);
			w.u32(ch.compressed ? ch.packed : 0);
			w.u32(ch.size);
			w.u16(ch.start_mip);
			w.u16(ch.end_mip);
			w.u32(ALIGN_MARKER);
		}
	}
}

fn void write_names(Builder* b, Writer* w)
{
	foreach (&item : b.items)
	{
		w.u16((ushort)item.path.len);
		w.bytes(item.path);
	}
}
