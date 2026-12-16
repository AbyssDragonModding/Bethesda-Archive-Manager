<*
 Legacy BSA archives.
   TES3      : Morrowind (version 0x100, uncompressed)
   TES4 v103 : Oblivion (zlib)
   TES4 v104 : Fallout 3, Fallout: New Vegas, Skyrim LE (zlib)
   TES4 v105 : Skyrim SE / AE (LZ4 frame)
*>
module bam::formats::bsa;
import std::io, std::collections::list, std::sort, std::math;
import bam::formats, bam::formats::bin, bam::formats::codec;

const uint TES4_INCLUDE_DIR_NAMES = 0x1;
const uint TES4_INCLUDE_FILE_NAMES = 0x2;
const uint TES4_COMPRESSED = 0x4;
const uint TES4_RETAIN_FILE_NAMES = 0x10;
const uint TES4_RETAIN_STRINGS = 0x80;
const uint TES4_EMBED_NAMES = 0x100;
const uint TES4_SIZE_TOGGLE = 0x40000000;
const uint TES4_SIZE_MASK = 0x3FFFFFFF;
const uint TES4_OFFSET_MASK = 0x7FFFFFFF; // bit 31 of a file offset: "secondary archive" flag

// ---------------------------------------------------------------- hashes

<* Morrowind hash: two 32 bit halves (low, high). *>
fn ulong tes3_hash(String name)
{
	sz len = name.len;
	sz half = len >> 1;
	uint sum = 0;
	uint off = 0;
	sz i = 0;
	for (; i < half; i++)
	{
		sum ^= (uint)name[i] << (off & 0x1F);
		off += 8;
	}
	uint low = sum;
	sum = 0;
	off = 0;
	for (; i < len; i++)
	{
		uint temp = (uint)name[i] << (off & 0x1F);
		sum ^= temp;
		uint n = temp & 0x1F;
		if (n) sum = (sum << (32 - n)) | (sum >> n);
		off += 8;
	}
	return (ulong)low | (ulong)sum << 32;
}

<* Oblivion .. Skyrim SE hash of a file name (no directory) or a folder path. *>
fn ulong tes4_hash(String name, bool is_folder)
{
	String root = name;
	String ext = "";
	if (!is_folder)
	{
		String[2] parts = formats::split_ext(name);
		root = parts[0];
		ext = parts[1];
	}
	sz len = root.len;
	uint h1 = 0;
	if (len > 0)
	{
		// the length byte is truncated to 8 bits, as the game does
		h1 = (uint)root[len - 1] | (len > 2 ? (uint)root[len - 2] << 8 : 0) | ((uint)len & 0xFF) << 16 | (uint)root[0] << 24;
	}
	switch (ext)
	{
		case ".kf":  h1 |= 0x80;
		case ".nif": h1 |= 0x8000;
		case ".dds": h1 |= 0x8080;
		case ".wav": h1 |= 0x80000000;
		case ".adp": h1 |= 0x80008000; // Xbox audio (BSAOpt / ba2 crate)
	}
	uint h2 = 0;
	for (sz i = 1; i < len - 2; i++) h2 = h2 * 0x1003F + root[i];
	uint h3 = 0;
	foreach (c : ext) h3 = h3 * 0x1003F + c;
	h2 += h3;
	return (ulong)h2 << 32 | h1;
}

<* Content flags of the TES4 header, from the file extensions. *>
fn uint tes4_file_flag(String path)
{
	String ext = formats::split_ext(formats::split_dir(path)[1])[1];
	switch (ext)
	{
		case ".nif":
		case ".kf":
		case ".egm":
		case ".tri":
		case ".hkx":
		case ".btr":
		case ".bto": return 0x1;
		case ".dds":
		case ".png":
		case ".tga": return 0x2;
		case ".xml":
		case ".swf": return 0x4;
		case ".wav":
		case ".xwm":
		case ".mp3":
		case ".ogg": return path.starts_with("sound\\voice") ? 0x10 : 0x8;
		case ".lip":
		case ".fuz": return 0x10;
		case ".fx":
		case ".hlsl":
		case ".sdp": return 0x20;
		case ".spt": return 0x40;
		case ".fnt":
		case ".tex": return 0x80;
		default: return 0x100;
	}
}

// ---------------------------------------------------------------- reading

fn void? parse_tes3(Archive* a)
{
	Reader r = bin::reader(a.data);
	r.u32()!;
	uint hash_offset = r.u32()!;
	uint count = r.u32()!;
	if ((ulong)count * 20 > a.data.len) return formats::CORRUPT_ARCHIVE~;
	a.kind = TES3_BSA;
	a.version = 0x100;
	a.codec = NONE;
	sz records = 12;
	sz name_offsets = records + (sz)count * 8;
	sz names = name_offsets + (sz)count * 4;
	sz data_start = 12 + (sz)hash_offset + (sz)count * 8;
	a.entries.reserve(count);
	for (sz i = 0; i < count; i++)
	{
		uint size = bin::read_u32_at(a.data, records + i * 8);
		uint offset = bin::read_u32_at(a.data, records + i * 8 + 4);
		uint name_off = bin::read_u32_at(a.data, name_offsets + i * 4);
		Reader nr = bin::reader(a.data);
		nr.seek(names + name_off)!;
		String name = nr.zstring()!;
		Entry e = {
			.path = formats::normalize_path(&a.names, name),
			.offset = (ulong)data_start + offset,
			.packed_size = size,
			.size = size,
		};
		if (e.offset + size > a.data.len) return formats::CORRUPT_ARCHIVE~;
		a.entries.push(e);
	}
}

fn void? parse_tes4(Archive* a)
{
	Reader r = bin::reader(a.data);
	r.skip(4)!;
	uint version = r.u32()!;
	if (version != 103 && version != 104 && version != 105) return formats::UNSUPPORTED_VERSION~;
	uint header_size = r.u32()!;
	uint flags = r.u32()!;
	uint folder_count = r.u32()!;
	uint file_count = r.u32()!;
	r.u32()!; // total folder name length
	uint total_file_names = r.u32()!;
	uint file_flags = r.u16()!;
	a.kind = TES4_BSA;
	a.version = version;
	a.archive_flags = flags;
	a.file_flags = file_flags;
	a.codec = version == 105 ? LZ4_FRAME : ZLIB;
	bool default_compressed = (flags & TES4_COMPRESSED) != 0;
	bool embedded = version >= 104 && (flags & TES4_EMBED_NAMES) != 0;
	// Without a file name block the names come from the embedded paths, or are made up.
	bool has_names = (flags & TES4_INCLUDE_FILE_NAMES) != 0;

	r.seek(header_size)!;
	sz folder_record = version == 105 ? 24 : 16;
	uint[] counts = mem::new_array(uint, folder_count);
	defer free(counts);
	for (uint f = 0; f < folder_count; f++)
	{
		r.u64()!;
		counts[f] = r.u32()!;
		r.skip(folder_record - 12)!;
	}
	// file record blocks come first, then the names, in the same order
	sz records_start = r.pos;
	sz names_pos = records_start;
	@pool()
	{
		// The loop below reads the start of every compressed (or name-embedding)
		// file: ask for all those pages at once rather than fault them in one by one.
		List{ulong} touched;
		touched.init(tmem, math::min((sz)file_count, a.data.len / 16));
		Reader scan = r;
		for (uint f = 0; f < folder_count; f++)
		{
			if (flags & TES4_INCLUDE_DIR_NAMES) scan.bstring()!;
			for (uint i = 0; i < counts[f]; i++)
			{
				scan.u64()!;
				uint raw_size = scan.u32()!;
				uint offset = scan.u32()! & TES4_OFFSET_MASK;
				bool compressed = default_compressed != ((raw_size & TES4_SIZE_TOGGLE) != 0);
				if (compressed || embedded) touched.push(offset);
			}
		}
		names_pos = scan.pos;
		// an embedded name is a length byte and up to 255 bytes, then the size
		formats::readahead(a.data, touched.array_view(), embedded ? 260 : 4);
	};
	Reader names = bin::reader(a.data);
	if (has_names)
	{
		names.seek(names_pos)!;
		if (names_pos + total_file_names > a.data.len) return formats::CORRUPT_ARCHIVE~;
	}
	uint index = 0;
	a.entries.reserve(file_count);
	for (uint f = 0; f < folder_count; f++)
	{
		String folder = "";
		if (flags & TES4_INCLUDE_DIR_NAMES) folder = r.bstring()!;
		if (folder == ".") folder = "";
		for (uint i = 0; i < counts[f]; i++)
		{
			r.u64()!;
			uint raw_size = r.u32()!;
			uint offset = r.u32()! & TES4_OFFSET_MASK;
			String file = has_names ? names.zstring()! : string::tformat("file_%06d", index);
			index++;
			bool compressed = default_compressed != ((raw_size & TES4_SIZE_TOGGLE) != 0);
			ulong block = raw_size & TES4_SIZE_MASK;
			ulong pos = offset;
			if (pos + block > a.data.len) return formats::CORRUPT_ARCHIVE~;
			String embedded_path = "";
			if (embedded)
			{
				if (block < 1) return formats::CORRUPT_ARCHIVE~;
				ulong name_len = (ulong)a.data[pos] + 1;
				if (name_len > block) return formats::CORRUPT_ARCHIVE~;
				embedded_path = (String)a.data[(sz)pos + 1:(sz)name_len - 1];
				pos += name_len;
				block -= name_len;
			}
			if (compressed && block < 4) return formats::CORRUPT_ARCHIVE~;
			uint size = (uint)block;
			if (compressed)
			{
				size = bin::read_u32_at(a.data, (sz)pos);
				pos += 4;
				block -= 4;
			}
			String full = folder.len ? string::tformat("%s\\%s", folder, file) : file;
			if (!has_names && embedded_path.len) full = embedded_path;
			a.entries.push({
				.path = formats::normalize_path(&a.names, full),
				.offset = pos,
				.packed_size = (uint)block,
				.size = size,
				.compressed = compressed,
			});
		}
	}
}

// ---------------------------------------------------------------- writing

struct Tes3Order
{
	ulong hash;
	sz index;
}

fn int cmp_tes3(Tes3Order* a, Tes3Order* b)
{
	uint al = (uint)a.hash;
	uint bl = (uint)b.hash;
	if (al != bl) return al < bl ? -1 : 1;
	uint ah = (uint)(a.hash >> 32);
	uint bh = (uint)(b.hash >> 32);
	if (ah != bh) return ah < bh ? -1 : 1;
	return 0;
}

<* Orders the items the way Morrowind expects (by hash). *>
fn void tes3_sort(Builder* b)
{
	@pool()
	{
		sz n = b.items.len();
		Tes3Order[] order = mem::talloc_array(Tes3Order, n);
		foreach (i, &item : b.items) order[i] = { tes3_hash(item.path), i };
		quicksort(order, &cmp_tes3);
		BuildItem[] copy = mem::talloc_array(BuildItem, n);
		foreach (i, o : order) copy[i] = b.items[o.index];
		foreach (i, item : copy) b.items[i] = item;
	};
}

fn ulong tes3_header_size(Builder* b)
{
	ulong names = 0;
	foreach (&item : b.items) names += item.path.len + 1;
	return 12 + (ulong)b.items.len() * 20 + names;
}

fn void tes3_write_header(Builder* b, Writer* w)
{
	sz n = b.items.len();
	ulong names = 0;
	foreach (&item : b.items) names += item.path.len + 1;
	ulong data_start = tes3_header_size(b);
	w.u32(0x100);
	w.u32((uint)((ulong)n * 12 + names));
	w.u32((uint)n);
	foreach (&item : b.items)
	{
		w.u32(item.packed);
		w.u32((uint)(item.offset - data_start));
	}
	uint name_off = 0;
	foreach (&item : b.items)
	{
		w.u32(name_off);
		name_off += (uint)item.path.len + 1;
	}
	foreach (&item : b.items)
	{
		w.bytes(item.path);
		w.u8(0);
	}
	foreach (&item : b.items)
	{
		ulong h = tes3_hash(item.path);
		w.u32((uint)h);
		w.u32((uint)(h >> 32));
	}
}

struct Tes4Order
{
	ulong folder_hash;
	ulong file_hash;
	sz index;
}

fn int cmp_tes4(Tes4Order* a, Tes4Order* b)
{
	if (a.folder_hash != b.folder_hash) return a.folder_hash < b.folder_hash ? -1 : 1;
	if (a.file_hash != b.file_hash) return a.file_hash < b.file_hash ? -1 : 1;
	return 0;
}

macro String folder_of(String path)
{
	String f = formats::split_dir(path)[0];
	return f.len ? f : ".";
}

<* Orders the items by folder hash, then file hash. *>
fn void tes4_sort(Builder* b)
{
	@pool()
	{
		sz n = b.items.len();
		Tes4Order[] order = mem::talloc_array(Tes4Order, n);
		foreach (i, &item : b.items)
		{
			order[i] = { tes4_hash(folder_of(item.path), true), tes4_hash(formats::split_dir(item.path)[1], false), i };
		}
		quicksort(order, &cmp_tes4);
		BuildItem[] copy = mem::talloc_array(BuildItem, n);
		foreach (i, o : order) copy[i] = b.items[o.index];
		foreach (i, item : copy) b.items[i] = item;
	};
}

fn uint tes4_folder_count(Builder* b)
{
	uint count = 0;
	String last = "";
	foreach (i, &item : b.items)
	{
		String f = folder_of(item.path);
		if (i == 0 || f != last) count++;
		last = f;
	}
	return count;
}

fn ulong tes4_header_size(Builder* b)
{
	uint version = b.opt.target.version();
	ulong folders = tes4_folder_count(b);
	ulong folder_names = 0;
	ulong file_names = 0;
	String last = "";
	foreach (i, &item : b.items)
	{
		String f = folder_of(item.path);
		if (i == 0 || f != last) folder_names += f.len + 2;
		last = f;
		file_names += formats::split_dir(item.path)[1].len + 1;
	}
	return 36 + folders * (ulong)(version == 105 ? 24 : 16) + folder_names + (ulong)b.items.len() * 16 + file_names;
}

fn uint tes4_archive_flags(Builder* b)
{
	uint flags = TES4_INCLUDE_DIR_NAMES | TES4_INCLUDE_FILE_NAMES;
	if (b.opt.compress) flags |= TES4_COMPRESSED;
	if (b.opt.retain_strings) flags |= TES4_RETAIN_STRINGS;
	if (b.opt.retain_names) flags |= TES4_RETAIN_FILE_NAMES;
	if (b.opt.embed_names && b.opt.target.version() >= 104) flags |= TES4_EMBED_NAMES;
	return flags;
}

fn void? tes4_write_header(Builder* b, Writer* w)
{
	uint version = b.opt.target.version();
	uint flags = tes4_archive_flags(b);
	uint folders = tes4_folder_count(b);
	uint folder_names = 0;
	uint file_names = 0;
	uint content = 0;
	String last = "";
	foreach (i, &item : b.items)
	{
		String f = folder_of(item.path);
		if (f.len > 254) return formats::NAME_TOO_LONG~;
		if (i == 0 || f != last) folder_names += (uint)f.len + 1;
		last = f;
		file_names += (uint)formats::split_dir(item.path)[1].len + 1;
		content |= tes4_file_flag(item.path);
	}
	w.u32(0x00415342);
	w.u32(version);
	w.u32(36);
	w.u32(flags);
	w.u32(folders);
	w.u32((uint)b.items.len());
	w.u32(folder_names);
	w.u32(file_names);
	w.u16((ushort)content);
	w.u16(0);

	sz record = version == 105 ? 24 : 16;
	ulong blocks_start = 36 + (ulong)folders * (ulong)record;
	// folder records
	ulong block_pos = blocks_start;
	sz i = 0;
	sz n = b.items.len();
	while (i < n)
	{
		String f = folder_of(b.items[i].path);
		sz j = i;
		while (j < n && folder_of(b.items[j].path) == f) j++;
		w.u64(tes4_hash(f, true));
		w.u32((uint)(j - i));
		if (version == 105)
		{
			w.u32(0);
			w.u64(block_pos + file_names);
		}
		else
		{
			w.u32((uint)(block_pos + file_names));
		}
		block_pos += (ulong)f.len + 2 + (ulong)(j - i) * 16;
		i = j;
	}
	// file record blocks
	i = 0;
	while (i < n)
	{
		String f = folder_of(b.items[i].path);
		w.u8((char)(f.len + 1));
		w.bytes(f);
		w.u8(0);
		while (i < n && folder_of(b.items[i].path) == f)
		{
			BuildItem* item = b.items.get_ref(i);
			w.u64(tes4_hash(formats::split_dir(item.path)[1], false));
			uint size = item.packed;
			if (item.compressed != b.opt.compress) size |= TES4_SIZE_TOGGLE;
			w.u32(size);
			w.u32((uint)item.offset);
			i++;
		}
	}
	// file names
	foreach (&item : b.items)
	{
		w.bytes(formats::split_dir(item.path)[1]);
		w.u8(0);
	}
}
