<*
 BC7: decoding of all eight modes, encoding with modes 6, 5 and 4.

 Mode 6 is one subset of RGBA end points with 7 bits + a p-bit per end
 point and 16 interpolation steps: the encoder fits the block's principal
 axis (colour and alpha together), tries the four p-bit pairs and refines
 the end points by least squares. Modes 5 and 4 give one channel (alpha,
 or another one by rotation) its own end points and indices: they win when
 alpha does not follow the colour (normal maps with specular in alpha,
 cut-outs). Each block keeps the candidate with the smallest error. Single
 subset only: no exhaustive partition search, fast enough for whole mods.
*>
module bam::textures;
import std::math;

struct Bc7Mode
{
	char subsets;
	char partition_bits;
	char rotation_bits;
	char index_select_bits;
	char color_bits;
	char alpha_bits;
	char endpoint_pbits;
	char shared_pbits;
	char index_bits;
	char index2_bits;
}

const Bc7Mode[8] BC7_MODES = {
	{ 3, 4, 0, 0, 4, 0, 1, 0, 3, 0 },
	{ 2, 6, 0, 0, 6, 0, 0, 1, 3, 0 },
	{ 3, 6, 0, 0, 5, 0, 0, 0, 2, 0 },
	{ 2, 6, 0, 0, 7, 0, 1, 0, 2, 0 },
	{ 1, 0, 2, 1, 5, 6, 0, 0, 2, 3 },
	{ 1, 0, 2, 0, 7, 8, 0, 0, 2, 2 },
	{ 1, 0, 0, 0, 7, 7, 1, 0, 4, 0 },
	{ 2, 6, 0, 0, 5, 5, 1, 0, 2, 0 },
};

const int[4] BC7_W2 = { 0, 21, 43, 64 };
const int[8] BC7_W3 = { 0, 9, 18, 27, 37, 46, 55, 64 };
const int[16] BC7_W4 = { 0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64 };

<* 2-subset partitions: bit i set = pixel i is in subset 1. *>
const ushort[64] BC7_PARTITION2 = {
	0xCCCC, 0x8888, 0xEEEE, 0xECC8, 0xC880, 0xFEEC, 0xFEC8, 0xEC80,
	0xC800, 0xFFEC, 0xFE80, 0xE800, 0xFFE8, 0xFF00, 0xFFF0, 0xF000,
	0xF710, 0x008E, 0x7100, 0x08CE, 0x008C, 0x7310, 0x3100, 0x8CCE,
	0x088C, 0x3110, 0x6666, 0x366C, 0x17E8, 0x0FF0, 0x718E, 0x399C,
	0xAAAA, 0xF0F0, 0x5A5A, 0x33CC, 0x3C3C, 0x55AA, 0x9696, 0xA55A,
	0x73CE, 0x13C8, 0x324C, 0x3BDC, 0x6996, 0xC33C, 0x9966, 0x0660,
	0x0272, 0x04E4, 0x4E40, 0x2720, 0xC936, 0x936C, 0x39C6, 0x639C,
	0x9336, 0x9CC6, 0x817E, 0xE718, 0xCCF0, 0x0FCC, 0x7744, 0xEE22,
};

<* 3-subset partitions: the subset of each pixel. *>
const char[16][64] BC7_PARTITION3 = {
	{ 0,0,1,1,0,0,1,1,0,2,2,1,2,2,2,2 }, { 0,0,0,1,0,0,1,1,2,2,1,1,2,2,2,1 },
	{ 0,0,0,0,2,0,0,1,2,2,1,1,2,2,1,1 }, { 0,2,2,2,0,0,2,2,0,0,1,1,0,1,1,1 },
	{ 0,0,0,0,0,0,0,0,1,1,2,2,1,1,2,2 }, { 0,0,1,1,0,0,1,1,0,0,2,2,0,0,2,2 },
	{ 0,0,2,2,0,0,2,2,1,1,1,1,1,1,1,1 }, { 0,0,1,1,0,0,1,1,2,2,1,1,2,2,1,1 },
	{ 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2 }, { 0,0,0,0,1,1,1,1,1,1,1,1,2,2,2,2 },
	{ 0,0,0,0,1,1,1,1,2,2,2,2,2,2,2,2 }, { 0,0,1,2,0,0,1,2,0,0,1,2,0,0,1,2 },
	{ 0,1,1,2,0,1,1,2,0,1,1,2,0,1,1,2 }, { 0,1,2,2,0,1,2,2,0,1,2,2,0,1,2,2 },
	{ 0,0,1,1,0,1,1,2,1,1,2,2,1,2,2,2 }, { 0,0,1,1,2,0,0,1,2,2,0,0,2,2,2,0 },
	{ 0,0,0,1,0,0,1,1,0,1,1,2,1,1,2,2 }, { 0,1,1,1,0,0,1,1,2,0,0,1,2,2,0,0 },
	{ 0,0,0,0,1,1,2,2,1,1,2,2,1,1,2,2 }, { 0,0,2,2,0,0,2,2,0,0,2,2,1,1,1,1 },
	{ 0,1,1,1,0,1,1,1,0,2,2,2,0,2,2,2 }, { 0,0,0,1,0,0,0,1,2,2,2,1,2,2,2,1 },
	{ 0,0,0,0,0,0,1,1,0,1,2,2,0,1,2,2 }, { 0,0,0,0,1,1,0,0,2,2,1,0,2,2,1,0 },
	{ 0,1,2,2,0,1,2,2,0,0,1,1,0,0,0,0 }, { 0,0,1,2,0,0,1,2,1,1,2,2,2,2,2,2 },
	{ 0,1,1,0,1,2,2,1,1,2,2,1,0,1,1,0 }, { 0,0,0,0,0,1,1,0,1,2,2,1,1,2,2,1 },
	{ 0,0,2,2,1,1,0,2,1,1,0,2,0,0,2,2 }, { 0,1,1,0,0,1,1,0,2,0,0,2,2,2,2,2 },
	{ 0,0,1,1,0,1,2,2,0,1,2,2,0,0,1,1 }, { 0,0,0,0,2,0,0,0,2,2,1,1,2,2,2,1 },
	{ 0,0,0,0,0,0,0,2,1,1,2,2,1,2,2,2 }, { 0,2,2,2,0,0,2,2,0,0,1,2,0,0,1,1 },
	{ 0,0,1,1,0,0,1,2,0,0,2,2,0,2,2,2 }, { 0,1,2,0,0,1,2,0,0,1,2,0,0,1,2,0 },
	{ 0,0,0,0,1,1,1,1,2,2,2,2,0,0,0,0 }, { 0,1,2,0,1,2,0,1,2,0,1,2,0,1,2,0 },
	{ 0,1,2,0,2,0,1,2,1,2,0,1,0,1,2,0 }, { 0,0,1,1,2,2,0,0,1,1,2,2,0,0,1,1 },
	{ 0,0,1,1,1,1,2,2,2,2,0,0,0,0,1,1 }, { 0,1,0,1,0,1,0,1,2,2,2,2,2,2,2,2 },
	{ 0,0,0,0,0,0,0,0,2,1,2,1,2,1,2,1 }, { 0,0,2,2,1,1,2,2,0,0,2,2,1,1,2,2 },
	{ 0,0,2,2,0,0,1,1,0,0,2,2,0,0,1,1 }, { 0,2,2,0,1,2,2,1,0,2,2,0,1,2,2,1 },
	{ 0,1,0,1,2,2,2,2,2,2,2,2,0,1,0,1 }, { 0,0,0,0,2,1,2,1,2,1,2,1,2,1,2,1 },
	{ 0,1,0,1,0,1,0,1,0,1,0,1,2,2,2,2 }, { 0,2,2,2,0,1,1,1,0,2,2,2,0,1,1,1 },
	{ 0,0,0,2,1,1,1,2,0,0,0,2,1,1,1,2 }, { 0,0,0,0,2,1,1,2,2,1,1,2,2,1,1,2 },
	{ 0,2,2,2,0,1,1,1,0,1,1,1,0,2,2,2 }, { 0,0,0,2,1,1,1,2,1,1,1,2,0,0,0,2 },
	{ 0,1,1,0,0,1,1,0,0,1,1,0,2,2,2,2 }, { 0,0,0,0,0,0,0,0,2,1,1,2,2,1,1,2 },
	{ 0,1,1,0,0,1,1,0,2,2,2,2,2,2,2,2 }, { 0,0,2,2,0,0,1,1,0,0,1,1,0,0,2,2 },
	{ 0,0,2,2,1,1,2,2,1,1,2,2,0,0,2,2 }, { 0,0,0,0,0,0,0,0,0,0,0,0,2,1,1,2 },
	{ 0,0,0,2,0,0,0,1,0,0,0,2,0,0,0,1 }, { 0,2,2,2,1,2,2,2,0,2,2,2,1,2,2,2 },
	{ 0,1,0,1,2,2,2,2,2,2,2,2,2,2,2,2 }, { 0,1,1,1,2,0,1,1,2,2,0,1,2,2,2,0 },
};

<* Anchor pixel of subset 1 in the 2-subset partitions. *>
const char[64] BC7_ANCHOR2 = {
	15,15,15,15,15,15,15,15, 15,15,15,15,15,15,15,15,
	15, 2, 8, 2, 2, 8, 8,15,  2, 8, 2, 2, 8, 8, 2, 2,
	15,15, 6, 8, 2, 8,15,15,  2, 8, 2, 2, 2,15,15, 6,
	 6, 2, 6, 8,15,15, 2, 2, 15,15,15,15,15, 2, 2,15,
};

<* Anchor pixels of subsets 1 and 2 in the 3-subset partitions. *>
const char[64] BC7_ANCHOR3_1 = {
	 3, 3,15,15, 8, 3,15,15,  8, 8, 6, 6, 6, 5, 3, 3,
	 3, 3, 8,15, 3, 3, 6,10,  5, 8, 8, 6, 8, 5,15,15,
	 8,15, 3, 5, 6,10, 8,15, 15, 3,15, 5,15,15,15,15,
	 3,15, 5, 5, 5, 8, 5,10,  5,10, 8,13,15,12, 3, 3,
};
const char[64] BC7_ANCHOR3_2 = {
	15, 8, 8, 3,15,15, 3, 8, 15,15,15,15,15,15,15, 8,
	15, 8,15, 3,15, 8,15, 8,  3,15, 6,10,15,15,10, 8,
	15, 3,15,10,10, 8, 9,10,  6,15, 8,15, 3, 6, 6, 8,
	15, 3,15,15,15,15,15,15, 15,15,15,15, 3,15,15, 8,
};

fn int bc7_subset(int subsets, int partition, int i)
{
	switch (subsets)
	{
		case 2: return (BC7_PARTITION2[partition] >> i) & 1;
		case 3: return BC7_PARTITION3[partition][i];
		default: return 0;
	}
}

fn bool bc7_is_anchor(int subsets, int partition, int i)
{
	if (i == 0) return true;
	switch (subsets)
	{
		case 2: return i == BC7_ANCHOR2[partition];
		case 3: return i == BC7_ANCHOR3_1[partition] || i == BC7_ANCHOR3_2[partition];
		default: return false;
	}
}

struct BitStream
{
	uint128 bits;
	uint pos;
}

fn uint BitStream.read(&self, uint n)
{
	if (n == 0) return 0;
	uint v = (uint)(self.bits >> self.pos) & ((1u << n) - 1);
	self.pos += n;
	return v;
}

fn void BitStream.write(&self, uint n, uint value)
{
	self.bits |= (uint128)(value & ((1u << n) - 1)) << self.pos;
	self.pos += n;
}

fn int bc7_expand(int v, int bits)
{
	v <<= 8 - bits;
	return v | v >> bits;
}

fn int bc7_weight(int bits, int index)
{
	switch (bits)
	{
		case 2: return BC7_W2[index];
		case 3: return BC7_W3[index];
		default: return BC7_W4[index];
	}
}

fn void decode_bc7(char* src, char[64]* out)
{
	BitStream s;
	for (int i = 15; i >= 0; i--) s.bits = s.bits << 8 | (uint128)src[i];
	int mode = 0;
	while (mode < 8 && !((s.bits >> mode) & 1)) mode++;
	if (mode == 8)
	{
		(*out)[..] = 0;
		return;
	}
	Bc7Mode m = BC7_MODES[mode];
	s.pos = (uint)mode + 1;
	int partition = (int)s.read(m.partition_bits);
	int rotation = (int)s.read(m.rotation_bits);
	int index_select = (int)s.read(m.index_select_bits);
	int ends = m.subsets * 2;
	int[4][6] ep;
	for (int c = 0; c < 3; c++)
	{
		for (int e = 0; e < ends; e++) ep[e][c] = (int)s.read(m.color_bits);
	}
	for (int e = 0; e < ends; e++) ep[e][3] = (int)s.read(m.alpha_bits);
	int cbits = m.color_bits;
	int abits = m.alpha_bits;
	if (m.endpoint_pbits)
	{
		for (int e = 0; e < ends; e++)
		{
			int p = (int)s.read(1);
			for (int c = 0; c < 3; c++) ep[e][c] = ep[e][c] << 1 | p;
			if (abits) ep[e][3] = ep[e][3] << 1 | p;
		}
		cbits++;
		if (abits) abits++;
	}
	else if (m.shared_pbits)
	{
		for (int sub = 0; sub < m.subsets; sub++)
		{
			int p = (int)s.read(1);
			for (int k = 0; k < 2; k++)
			{
				for (int c = 0; c < 3; c++) ep[sub * 2 + k][c] = ep[sub * 2 + k][c] << 1 | p;
			}
		}
		cbits++;
	}
	for (int e = 0; e < ends; e++)
	{
		for (int c = 0; c < 3; c++) ep[e][c] = bc7_expand(ep[e][c], cbits);
		ep[e][3] = abits ? bc7_expand(ep[e][3], abits) : 255;
	}
	int[16] idx;
	int[16] idx2;
	for (int i = 0; i < 16; i++)
	{
		int n = m.index_bits - (bc7_is_anchor(m.subsets, partition, i) ? 1 : 0);
		idx[i] = (int)s.read((uint)n);
	}
	if (m.index2_bits)
	{
		for (int i = 0; i < 16; i++) idx2[i] = (int)s.read(m.index2_bits - (i == 0 ? 1 : 0));
	}
	for (int i = 0; i < 16; i++)
	{
		int sub = bc7_subset(m.subsets, partition, i);
		int[4]* e0 = &ep[sub * 2];
		int[4]* e1 = &ep[sub * 2 + 1];
		int wc;
		int wa;
		if (m.index2_bits)
		{
			if (index_select)
			{
				wc = bc7_weight(m.index2_bits, idx2[i]);
				wa = bc7_weight(m.index_bits, idx[i]);
			}
			else
			{
				wc = bc7_weight(m.index_bits, idx[i]);
				wa = bc7_weight(m.index2_bits, idx2[i]);
			}
		}
		else
		{
			wc = bc7_weight(m.index_bits, idx[i]);
			wa = wc;
		}
		int[4] px;
		for (int c = 0; c < 3; c++) px[c] = ((64 - wc) * (*e0)[c] + wc * (*e1)[c] + 32) >> 6;
		px[3] = ((64 - wa) * (*e0)[3] + wa * (*e1)[3] + 32) >> 6;
		switch (rotation)
		{
			case 1: @swap(px[0], px[3]);
			case 2: @swap(px[1], px[3]);
			case 3: @swap(px[2], px[3]);
			default: break;
		}
		for (int c = 0; c < 4; c++) (*out)[i * 4 + c] = (char)px[c];
	}
}

// ---------------------------------------------------------------- mode 6 encoding

<* Nearest 8-bit value whose lowest bit is `p` (7 bits + p-bit). *>
fn int bc7_quant_p(float v, int p)
{
	int q = (int)math::floor((v - p) / 2 + 0.5f);
	return math::clamp(q, 0, 127) * 2 + p;
}

<* Indices of the block for end points q0 / q1 (8 bits per channel); returns the error. *>
fn int bc7_fit6(char[64]* px, int[4]* q0, int[4]* q1, int[16]* idx)
{
	int[4][16] pal;
	for (int k = 0; k < 16; k++)
	{
		int w = BC7_W4[k];
		for (int c = 0; c < 4; c++) pal[k][c] = ((64 - w) * (*q0)[c] + w * (*q1)[c] + 32) >> 6;
	}
	float[4] d;
	float dd = 0;
	for (int c = 0; c < 4; c++)
	{
		d[c] = (float)((*q1)[c] - (*q0)[c]);
		dd += d[c] * d[c];
	}
	int total = 0;
	for (int i = 0; i < 16; i++)
	{
		// projection onto the end point line, then the neighbours
		int guess = 0;
		if (dd > 0)
		{
			float t = 0;
			for (int c = 0; c < 4; c++) t += (float)((*px)[i * 4 + c] - (*q0)[c]) * d[c];
			guess = math::clamp((int)(t / dd * 15 + 0.5f), 0, 15);
		}
		int best = int::max;
		int sel = guess;
		for (int k = math::max(0, guess - 1); k <= math::min(15, guess + 1); k++)
		{
			int e = 0;
			for (int c = 0; c < 4; c++)
			{
				int diff = pal[k][c] - (*px)[i * 4 + c];
				e += diff * diff;
			}
			if (e < best)
			{
				best = e;
				sel = k;
			}
		}
		(*idx)[i] = sel;
		total += best;
	}
	return total;
}

<* A block this close (squared error over 16 pixels × 4 channels, RMS ≈ 1.4) is not searched further. *>
const int BC7_GOOD_ENOUGH = 128;

<* Encodes 16 RGBA pixels as a BC7 block (16 bytes): the best of modes 6, 5 and 4. *>
fn void encode_bc7(char[64]* px, char* dst)
{
	char[16] candidate;
	int best = bc7_mode6(px, dst);
	// alpha (rotation 0) on its own first, the colour channels after
	for (int rotation = 0; rotation < 4 && best > BC7_GOOD_ENOUGH; rotation++)
	{
		int err = bc7_mode45(px, 5, rotation, 0, &candidate);
		if (err < best)
		{
			best = err;
			dst[:16] = candidate[..];
		}
		for (int isb = 0; isb < 2; isb++)
		{
			err = bc7_mode45(px, 4, rotation, isb, &candidate);
			if (err < best)
			{
				best = err;
				dst[:16] = candidate[..];
			}
		}
	}
}

<* Mode 6; returns the squared error. *>
fn int bc7_mode6(char[64]* px, char* dst)
{
	float[4][16] pts;
	for (int i = 0; i < 16; i++)
	{
		for (int c = 0; c < 4; c++) pts[i][c] = (*px)[i * 4 + c];
	}
	float[4] mean;
	float[4] axis;
	principal_axis(&pts, 16, 4, &mean, &axis);
	float tmin = 1e9f;
	float tmax = -1e9f;
	for (int i = 0; i < 16; i++)
	{
		float t = 0;
		for (int c = 0; c < 4; c++) t += (pts[i][c] - mean[c]) * axis[c];
		tmin = math::min(tmin, t);
		tmax = math::max(tmax, t);
	}
	float[4] e0;
	float[4] e1;
	for (int c = 0; c < 4; c++)
	{
		e0[c] = math::clamp(mean[c] + axis[c] * tmin, 0.0f, 255.0f);
		e1[c] = math::clamp(mean[c] + axis[c] * tmax, 0.0f, 255.0f);
	}
	int best = int::max;
	int[4] b0;
	int[4] b1;
	int[16] bidx;
	for (int iter = 0; iter < 3; iter++)
	{
		bool improved = false;
		for (int p = 0; p < 4; p++)
		{
			int[4] q0;
			int[4] q1;
			for (int c = 0; c < 4; c++)
			{
				q0[c] = bc7_quant_p(e0[c], p & 1);
				q1[c] = bc7_quant_p(e1[c], p >> 1);
			}
			int[16] idx;
			int err = bc7_fit6(px, &q0, &q1, &idx);
			if (err < best)
			{
				best = err;
				b0 = q0;
				b1 = q1;
				bidx = idx;
				improved = true;
			}
		}
		if (!improved || best == 0) break;
		// least squares end points from the indices
		float a2 = 0;
		float bb = 0;
		float ab = 0;
		float[4] ax;
		float[4] bx;
		for (int i = 0; i < 16; i++)
		{
			float t = BC7_W4[bidx[i]] / 64.0f;
			float s = 1 - t;
			a2 += s * s;
			bb += t * t;
			ab += s * t;
			for (int c = 0; c < 4; c++)
			{
				ax[c] += s * pts[i][c];
				bx[c] += t * pts[i][c];
			}
		}
		float det = a2 * bb - ab * ab;
		if (math::abs(det) < 1e-6f) break;
		for (int c = 0; c < 4; c++)
		{
			e0[c] = math::clamp((ax[c] * bb - bx[c] * ab) / det, 0.0f, 255.0f);
			e1[c] = math::clamp((bx[c] * a2 - ax[c] * ab) / det, 0.0f, 255.0f);
		}
	}
	// pixel 0 is the anchor: its index must fit in 3 bits
	if (bidx[0] >= 8)
	{
		@swap(b0, b1);
		for (int i = 0; i < 16; i++) bidx[i] = 15 - bidx[i];
	}
	BitStream s;
	s.write(7, 1 << 6);
	for (int c = 0; c < 4; c++)
	{
		s.write(7, (uint)b0[c] >> 1);
		s.write(7, (uint)b1[c] >> 1);
	}
	s.write(1, (uint)b0[0] & 1);
	s.write(1, (uint)b1[0] & 1);
	for (int i = 0; i < 16; i++) s.write(i == 0 ? 3 : 4, (uint)bidx[i]);
	for (int i = 0; i < 16; i++) dst[i] = (char)(s.bits >> (8 * i));
	return best;
}

<*
 Fits `dims` channels of 16 points to a line of 2^index_bits steps between
 end points of `bits` bits (raw values in q0 / q1). Returns the squared error.
*>
fn int bc7_fit_line(float[4][16]* pts, int dims, int bits, int index_bits, int[4]* q0, int[4]* q1, int[16]* idx)
{
	float[4] mean;
	float[4] axis;
	principal_axis(pts, 16, dims, &mean, &axis);
	float tmin = 1e9f;
	float tmax = -1e9f;
	for (int i = 0; i < 16; i++)
	{
		float t = 0;
		for (int c = 0; c < dims; c++) t += ((*pts)[i][c] - mean[c]) * axis[c];
		tmin = math::min(tmin, t);
		tmax = math::max(tmax, t);
	}
	float[4] e0;
	float[4] e1;
	for (int c = 0; c < dims; c++)
	{
		e0[c] = mean[c] + axis[c] * tmin;
		e1[c] = mean[c] + axis[c] * tmax;
	}
	int top = (1 << bits) - 1;
	int steps = 1 << index_bits;
	int best = int::max;
	for (int iter = 0; iter < 3; iter++)
	{
		int[4] a;
		int[4] b;
		int[4] xa;
		int[4] xb;
		for (int c = 0; c < dims; c++)
		{
			a[c] = math::clamp((int)(e0[c] * top / 255 + 0.5f), 0, top);
			b[c] = math::clamp((int)(e1[c] * top / 255 + 0.5f), 0, top);
			xa[c] = bc7_expand(a[c], bits);
			xb[c] = bc7_expand(b[c], bits);
		}
		int[4][16] pal;
		for (int k = 0; k < steps; k++)
		{
			int w = bc7_weight(index_bits, k);
			for (int c = 0; c < dims; c++) pal[k][c] = ((64 - w) * xa[c] + w * xb[c] + 32) >> 6;
		}
		float dd = 0;
		float[4] d;
		for (int c = 0; c < dims; c++)
		{
			d[c] = (float)(xb[c] - xa[c]);
			dd += d[c] * d[c];
		}
		int err = 0;
		int[16] ix;
		for (int i = 0; i < 16; i++)
		{
			int guess = 0;
			if (dd > 0)
			{
				float t = 0;
				for (int c = 0; c < dims; c++) t += ((*pts)[i][c] - xa[c]) * d[c];
				guess = math::clamp((int)(t / dd * (float)(steps - 1) + 0.5f), 0, steps - 1);
			}
			int pbest = int::max;
			for (int k = math::max(0, guess - 1); k <= math::min(steps - 1, guess + 1); k++)
			{
				int e = 0;
				for (int c = 0; c < dims; c++)
				{
					int diff = pal[k][c] - (int)(*pts)[i][c];
					e += diff * diff;
				}
				if (e < pbest)
				{
					pbest = e;
					ix[i] = k;
				}
			}
			err += pbest;
		}
		if (err >= best) break;
		best = err;
		*q0 = a;
		*q1 = b;
		*idx = ix;
		if (best == 0) break;
		// least squares end points from the indices
		float a2 = 0;
		float b2 = 0;
		float ab = 0;
		float[4] ax;
		float[4] bx;
		for (int i = 0; i < 16; i++)
		{
			float t = bc7_weight(index_bits, ix[i]) / 64.0f;
			float s = 1 - t;
			a2 += s * s;
			b2 += t * t;
			ab += s * t;
			for (int c = 0; c < dims; c++)
			{
				ax[c] += s * (*pts)[i][c];
				bx[c] += t * (*pts)[i][c];
			}
		}
		float det = a2 * b2 - ab * ab;
		if (math::abs(det) < 1e-6f) break;
		for (int c = 0; c < dims; c++)
		{
			e0[c] = math::clamp((ax[c] * b2 - bx[c] * ab) / det, 0.0f, 255.0f);
			e1[c] = math::clamp((bx[c] * a2 - ax[c] * ab) / det, 0.0f, 255.0f);
		}
	}
	// pixel 0 is the anchor: the top index bit is implied 0
	if ((*idx)[0] >= steps / 2)
	{
		@swap(*q0, *q1);
		for (int i = 0; i < 16; i++) (*idx)[i] = steps - 1 - (*idx)[i];
	}
	return best;
}

<*
 Mode 5 (colour 7 bits, alpha 8 bits, 2-bit indices each) or mode 4 (colour 5 bits,
 alpha 6 bits, 2 / 3-bit indices swapped by `isb`), with `rotation` swapping
 alpha and one colour channel. Returns the squared error.
*>
fn int bc7_mode45(char[64]* px, int mode, int rotation, int isb, char[16]* dst)
{
	float[4][16] color;
	float[4][16] alpha;
	for (int i = 0; i < 16; i++)
	{
		int[4] p;
		for (int c = 0; c < 4; c++) p[c] = (*px)[i * 4 + c];
		if (rotation) @swap(p[rotation - 1], p[3]);
		for (int c = 0; c < 3; c++) color[i][c] = p[c];
		alpha[i][0] = p[3];
	}
	Bc7Mode m = BC7_MODES[mode];
	int color_index = m.index_bits;
	int alpha_index = m.index2_bits;
	if (isb) @swap(color_index, alpha_index);
	int[4] c0;
	int[4] c1;
	int[4] a0;
	int[4] a1;
	int[16] ci;
	int[16] ai;
	int err = bc7_fit_line(&color, 3, m.color_bits, color_index, &c0, &c1, &ci);
	err += bc7_fit_line(&alpha, 1, m.alpha_bits, alpha_index, &a0, &a1, &ai);
	BitStream s;
	s.write((uint)mode + 1, 1u << mode);
	s.write(2, (uint)rotation);
	if (mode == 4) s.write(1, (uint)isb);
	for (int c = 0; c < 3; c++)
	{
		s.write(m.color_bits, (uint)c0[c]);
		s.write(m.color_bits, (uint)c1[c]);
	}
	s.write(m.alpha_bits, (uint)a0[0]);
	s.write(m.alpha_bits, (uint)a1[0]);
	// primary indices first: colour unless the index selection bit swapped them
	int[16]* primary = isb ? &ai : &ci;
	int[16]* secondary = isb ? &ci : &ai;
	for (int i = 0; i < 16; i++) s.write(m.index_bits - (i == 0 ? 1 : 0), (uint)(*primary)[i]);
	for (int i = 0; i < 16; i++) s.write(m.index2_bits - (i == 0 ? 1 : 0), (uint)(*secondary)[i]);
	for (int i = 0; i < 16; i++) (*dst)[i] = (char)(s.bits >> (8 * i));
	return err;
}
