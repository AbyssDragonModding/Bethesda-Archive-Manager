<*
 Network weight files (.tuw), as TextureUp's scripts/convert_pth.py writes
 them from the official Real-ESRGAN .pth releases, and as
 scripts/convert_tuw.py shrinks them for BAM:

   TUW1: 'TUW1', u32 count, then per tensor:
         u16 name length, name, u32 ndim, u32 dims[ndim], f32 data
   TUW2: the same with a u8 type after the name (0 f32, 1 f16): the conv
         weights are f16, which the GPU uses anyway (half the download),
         biases and PReLU slopes stay f32.

 Little endian. Nothing here trusts the file: every length is checked.
*>
module bam::upscale::gpu;
import std::core::mem, std::collections::list, std::io, std::io::file;

faultdef BAD_WEIGHTS, MISSING_TENSOR;

enum TensorType : char
{
	F32,
	F16,
}

struct Tensor
{
	String name;     // slice of the file bytes
	uint[4] dims;
	uint ndim;
	TensorType type;
	sz offset;       // byte offset of the data
	sz count;
}

struct WeightFile
{
	char[] bytes;
	bool owned;
	List{Tensor} tensors;
}

fn uint read_u32(char[] b, sz pos) @private
{
	uint v;
	mem::copy(&v, &b[pos], 4);
	return v;
}

<* Reads the tensor table of `bytes` (kept, not copied). *>
fn void? WeightFile.parse(&self, char[] bytes)
{
	*self = { .bytes = bytes };
	self.tensors.init(mem);
	char[] b = bytes;
	if (b.len < 8) return BAD_WEIGHTS~;
	String magic = (String)b[:4];
	bool typed;
	switch (magic)
	{
		case "TUW1": typed = false;
		case "TUW2": typed = true;
		default: return BAD_WEIGHTS~;
	}
	uint n = read_u32(b, 4);
	if (n > 100000) return BAD_WEIGHTS~;
	sz pos = 8;
	for (uint i = 0; i < n; i++)
	{
		if (pos + 2 > b.len) return BAD_WEIGHTS~;
		ushort name_len;
		mem::copy(&name_len, &b[pos], 2);
		pos += 2;
		if (pos + name_len + (typed ? 5 : 4) > b.len) return BAD_WEIGHTS~;
		Tensor t = { .name = (String)b[pos:name_len] };
		pos += name_len;
		if (typed)
		{
			char ty = b[pos++];
			if (ty > 1) return BAD_WEIGHTS~;
			t.type = ty ? TensorType.F16 : TensorType.F32;
		}
		t.ndim = read_u32(b, pos);
		pos += 4;
		if (t.ndim > 4 || pos + (sz)t.ndim * 4 > b.len) return BAD_WEIGHTS~;
		t.count = 1;
		for (uint d = 0; d < t.ndim; d++)
		{
			t.dims[d] = read_u32(b, pos);
			pos += 4;
			if (t.dims[d] > 1 << 20) return BAD_WEIGHTS~;
			t.count *= t.dims[d];
		}
		t.offset = pos;
		sz size = t.count * (t.type == F16 ? 2 : 4);
		if (t.count > b.len || size > b.len - pos) return BAD_WEIGHTS~;
		pos += size;
		self.tensors.push(t);
	}
}

fn void? WeightFile.load(&self, String path)
{
	char[] bytes = file::load(mem, path)!;
	if (catch err = self.parse(bytes))
	{
		self.free();
		mem::free(bytes.ptr);
		return err~;
	}
	self.owned = true;
}

fn void WeightFile.free(&self)
{
	if (self.owned && self.bytes.ptr) mem::free(self.bytes.ptr);
	self.tensors.free();
	*self = {};
}

fn Tensor*? WeightFile.get(&self, String name)
{
	foreach (&t : self.tensors)
	{
		if (t.name == name) return t;
	}
	return MISSING_TENSOR~;
}

fn float WeightFile.value(&self, Tensor* t, sz i)
{
	if (t.type == F16)
	{
		ushort h;
		mem::copy(&h, &self.bytes[t.offset + i * 2], 2);
		return f16_to_f32(h);
	}
	float v;
	mem::copy(&v, &self.bytes[t.offset + i * 4], 4);
	return v;
}

<* Element `i` as fp16: stored f16 as it is, f32 rounded to nearest even (the same bits either way). *>
fn ushort WeightFile.half(&self, Tensor* t, sz i)
{
	if (t.type == F16)
	{
		ushort h;
		mem::copy(&h, &self.bytes[t.offset + i * 2], 2);
		return h;
	}
	return f32_to_f16(self.value(t, i));
}
