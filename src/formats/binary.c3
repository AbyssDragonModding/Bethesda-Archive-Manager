<*
 Little-endian binary reading and writing helpers shared by every archive format.
*>
module bam::formats::bin;
import std::io, std::collections::list;

excuse TRUNCATED;

<* A bounds-checked little-endian cursor over a byte slice. *>
struct Reader
{
	char[] data;
	sz pos;
}

fn Reader reader(char[] data) => { .data = data, .pos = 0 };

fn sz Reader.remaining(&self) @inline => self.data.len - self.pos;

fn void? Reader.seek(&self, sz pos)
{
	if (pos < 0 || pos > self.data.len) return TRUNCATED~;
	self.pos = pos;
}

fn void? Reader.skip(&self, sz count)
{
	if (count < 0 || self.pos + count > self.data.len) return TRUNCATED~;
	self.pos += count;
}

fn char[]? Reader.bytes(&self, sz count)
{
	if (count < 0 || self.pos + count > self.data.len) return TRUNCATED~;
	char[] result = self.data[self.pos:count];
	self.pos += count;
	return result;
}

fn char? Reader.u8(&self)
{
	if (self.pos + 1 > self.data.len) return TRUNCATED~;
	return self.data[self.pos++];
}

fn ushort? Reader.u16(&self)
{
	char[] b = self.bytes(2)!;
	return (ushort)b[0] | (ushort)b[1] << 8;
}

fn uint? Reader.u32(&self)
{
	char[] b = self.bytes(4)!;
	return (uint)b[0] | (uint)b[1] << 8 | (uint)b[2] << 16 | (uint)b[3] << 24;
}

fn ulong? Reader.u64(&self)
{
	ulong lo = self.u32()!;
	ulong hi = self.u32()!;
	return lo | hi << 32;
}

<* A string prefixed with a one byte length (BSA bstring / bzstring). Trailing NUL removed. *>
fn String? Reader.bstring(&self)
{
	char len = self.u8()!;
	char[] b = self.bytes(len)!;
	String s = (String)b;
	if (s.len > 0 && s[^1] == 0) s = s[:s.len - 1];
	return s;
}

<* A string prefixed with a two byte length (BA2 name table). *>
fn String? Reader.wstring(&self)
{
	ushort len = self.u16()!;
	return (String)self.bytes(len)!;
}

<* A NUL terminated string. *>
fn String? Reader.zstring(&self)
{
	sz start = self.pos;
	while (self.pos < self.data.len)
	{
		if (self.data[self.pos] == 0)
		{
			String s = (String)self.data[start:self.pos - start];
			self.pos++;
			return s;
		}
		self.pos++;
	}
	return TRUNCATED~;
}

macro uint read_u32_at(char[] data, sz pos)
{
	return (uint)data[pos] | (uint)data[pos + 1] << 8 | (uint)data[pos + 2] << 16 | (uint)data[pos + 3] << 24;
}

<* Growable little-endian byte buffer. *>
struct Writer
{
	List{char} buf;
}

fn void Writer.init(&self, Allocator allocator, sz capacity = 4096)
{
	self.buf.init(allocator, capacity);
}

fn void Writer.free(&self) => self.buf.free();
fn sz Writer.len(&self) @inline => self.buf.len();
fn char[] Writer.view(&self) => self.buf.array_view();

fn void Writer.u8(&self, char v) => self.buf.push(v);

fn void Writer.u16(&self, ushort v)
{
	self.buf.push((char)v);
	self.buf.push((char)(v >> 8));
}

fn void Writer.u32(&self, uint v)
{
	for (int i = 0; i < 4; i++) self.buf.push((char)(v >> (i * 8)));
}

fn void Writer.u64(&self, ulong v)
{
	for (int i = 0; i < 8; i++) self.buf.push((char)(v >> (i * 8)));
}

fn void Writer.bytes(&self, char[] data) => self.buf.push_all(data);

fn void Writer.zeros(&self, sz count)
{
	for (sz i = 0; i < count; i++) self.buf.push(0);
}

fn void Writer.patch_u32(&self, sz pos, uint v)
{
	for (int i = 0; i < 4; i++) self.buf[pos + i] = (char)(v >> (i * 8));
}

fn void Writer.patch_u64(&self, sz pos, ulong v)
{
	for (int i = 0; i < 8; i++) self.buf[pos + i] = (char)(v >> (i * 8));
}

<* Writes little-endian values into a fixed byte slice. *>
fn void put_u32(char[] out, sz pos, uint v)
{
	for (int i = 0; i < 4; i++) out[pos + i] = (char)(v >> (i * 8));
}

fn void put_u64(char[] out, sz pos, ulong v)
{
	for (int i = 0; i < 8; i++) out[pos + i] = (char)(v >> (i * 8));
}

fn void put_u16(char[] out, sz pos, ushort v)
{
	out[pos] = (char)v;
	out[pos + 1] = (char)(v >> 8);
}
