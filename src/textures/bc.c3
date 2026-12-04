<*
 BC1 (DXT1), BC3 (DXT5), BC4 (ATI1) and BC5 (ATI2): decoding and encoding.

 BC1 colour: principal axis of the block's colours → end points, then two
 rounds of least-squares refinement of the end points from the chosen
 indices; blocks of one colour use the exact 565 match tables.
 BC4 (one channel; BC3 alpha, BC5 is two): 8-value mode from min / max with
 refinement, and the 6-value mode (with exact 0 and 255) when it is better.
*>
module bam::textures;
import std::math;

fn void expand565(uint c, int[4]* rgb)
{
	int r = (int)(c >> 11) & 31;
	int g = (int)(c >> 5) & 63;
	int b = (int)c & 31;
	(*rgb)[0] = r << 3 | r >> 2;
	(*rgb)[1] = g << 2 | g >> 4;
	(*rgb)[2] = b << 3 | b >> 2;
	(*rgb)[3] = 255;
}

<* The four colours of a BC1 block. `bc1`: c0 <= c1 selects 3 colours + transparent. *>
fn void bc1_palette(uint c0, uint c1, bool bc1, int[4][4]* pal)
{
	expand565(c0, &(*pal)[0]);
	expand565(c1, &(*pal)[1]);
	if (c0 > c1 || !bc1)
	{
		for (int k = 0; k < 3; k++)
		{
			(*pal)[2][k] = (2 * (*pal)[0][k] + (*pal)[1][k]) / 3;
			(*pal)[3][k] = ((*pal)[0][k] + 2 * (*pal)[1][k]) / 3;
		}
		(*pal)[2][3] = 255;
		(*pal)[3][3] = 255;
	}
	else
	{
		for (int k = 0; k < 3; k++) (*pal)[2][k] = ((*pal)[0][k] + (*pal)[1][k]) / 2;
		(*pal)[2][3] = 255;
		(*pal)[3] = { 0, 0, 0, 0 };
	}
}

fn void decode_bc1(char* src, char[64]* out, bool bc1)
{
	uint c0 = (uint)src[0] | (uint)src[1] << 8;
	uint c1 = (uint)src[2] | (uint)src[3] << 8;
	int[4][4] pal;
	bc1_palette(c0, c1, bc1, &pal);
	uint idx = (uint)src[4] | (uint)src[5] << 8 | (uint)src[6] << 16 | (uint)src[7] << 24;
	for (int i = 0; i < 16; i++)
	{
		uint sel = (idx >> (2 * i)) & 3;
		for (int k = 0; k < 4; k++) (*out)[i * 4 + k] = (char)pal[sel][k];
	}
}

<*
 Decodes a BC4 block into one channel of `out`. `signed` (BC4 / BC5 SNORM):
 -1 … 1 is stored as 0 … 255.
*>
fn void decode_bc4(char* src, char[64]* out, int channel, bool signed = false)
{
	int[8] v;
	if (signed)
	{
		// worked in an offset domain: -127 … 127 → 0 … 254
		int a0 = math::max(-127, (int)(ichar)src[0]) + 127;
		int a1 = math::max(-127, (int)(ichar)src[1]) + 127;
		bc4_palette(a0, a1, &v, 254);
		for (int k = 0; k < 8; k++) v[k] = (v[k] * 255 + 127) / 254;
	}
	else
	{
		bc4_palette(src[0], src[1], &v, 255);
	}
	ulong bits = 0;
	for (int i = 0; i < 6; i++) bits |= (ulong)src[2 + i] << (8 * i);
	for (int i = 0; i < 16; i++) (*out)[i * 4 + channel] = (char)v[(int)(bits >> (3 * i)) & 7];
}

<* The eight values of a BC4 block; `top` is the 6-value mode's maximum (255, or 254 signed). *>
fn void bc4_palette(int a0, int a1, int[8]* v, int top)
{
	(*v)[0] = a0;
	(*v)[1] = a1;
	if (a0 > a1)
	{
		for (int i = 1; i < 7; i++) (*v)[i + 1] = ((7 - i) * a0 + i * a1 + 3) / 7;
	}
	else
	{
		for (int i = 1; i < 5; i++) (*v)[i + 1] = ((5 - i) * a0 + i * a1 + 2) / 5;
		(*v)[6] = 0;
		(*v)[7] = top;
	}
}

// ---------------------------------------------------------------- principal axis

<* Mean and principal axis of `n` points of `dims` channels (power iteration). *>
fn void principal_axis(float[4][16]* pts, int n, int dims, float[4]* mean, float[4]* axis)
{
	*mean = {};
	for (int i = 0; i < n; i++)
	{
		for (int c = 0; c < dims; c++) (*mean)[c] += (*pts)[i][c];
	}
	for (int c = 0; c < dims; c++) (*mean)[c] /= n;
	float[4][4] cov;
	float[4] lo = { 1e9f, 1e9f, 1e9f, 1e9f };
	float[4] hi = { -1e9f, -1e9f, -1e9f, -1e9f };
	for (int i = 0; i < n; i++)
	{
		float[4] d;
		for (int c = 0; c < dims; c++)
		{
			d[c] = (*pts)[i][c] - (*mean)[c];
			lo[c] = math::min(lo[c], (*pts)[i][c]);
			hi[c] = math::max(hi[c], (*pts)[i][c]);
		}
		for (int a = 0; a < dims; a++)
		{
			for (int b = 0; b < dims; b++) cov[a][b] += d[a] * d[b];
		}
	}
	// start from the bounding box diagonal
	float[4] v;
	for (int c = 0; c < dims; c++) v[c] = hi[c] - lo[c];
	for (int iter = 0; iter < 8; iter++)
	{
		float[4] w;
		for (int a = 0; a < dims; a++)
		{
			for (int b = 0; b < dims; b++) w[a] += cov[a][b] * v[b];
		}
		float len = 0;
		for (int c = 0; c < dims; c++) len += w[c] * w[c];
		if (len < 1e-12f) break;
		len = math::sqrt(len);
		for (int c = 0; c < dims; c++) v[c] = w[c] / len;
	}
	float len = 0;
	for (int c = 0; c < dims; c++) len += v[c] * v[c];
	if (len < 1e-12f)
	{
		v = { 1, 1, 1, 1 };
		len = dims;
	}
	len = math::sqrt(len);
	*axis = {};
	for (int c = 0; c < dims; c++) (*axis)[c] = v[c] / len;
}

// ---------------------------------------------------------------- BC1 encoding

<* Exact single-colour matches: OMATCH[v] = (high, low) with (2 * high + low) / 3 == v as near as possible. *>
char[2][256] omatch5;
char[2][256] omatch6;

fn void init_omatch() @init
{
	for (int v = 0; v < 256; v++)
	{
		int best5 = 1000;
		int best6 = 1000;
		for (int a = 0; a < 64; a++)
		{
			for (int b = 0; b < 64; b++)
			{
				if (a < 32 && b < 32)
				{
					int ea = a << 3 | a >> 2;
					int eb = b << 3 | b >> 2;
					int err = math::abs((2 * ea + eb) / 3 - v);
					if (err < best5)
					{
						best5 = err;
						omatch5[v] = { (char)a, (char)b };
					}
				}
				int ea = a << 2 | a >> 4;
				int eb = b << 2 | b >> 4;
				int err = math::abs((2 * ea + eb) / 3 - v);
				if (err < best6)
				{
					best6 = err;
					omatch6[v] = { (char)a, (char)b };
				}
			}
		}
	}
}

fn uint quant565(float[4]* c)
{
	uint r = (uint)math::clamp((int)((*c)[0] * 31 / 255 + 0.5f), 0, 31);
	uint g = (uint)math::clamp((int)((*c)[1] * 63 / 255 + 0.5f), 0, 63);
	uint b = (uint)math::clamp((int)((*c)[2] * 31 / 255 + 0.5f), 0, 31);
	return r << 11 | g << 5 | b;
}

<*
 Best indices of the block for end points c0, c1; returns the squared error.
 `opaque[i]` false: the pixel must take the transparent index (3-colour mode).
*>
fn int bc1_fit(char[64]* px, bool[16]* opaque, uint c0, uint c1, bool bc1, uint* indices)
{
	int[4][4] pal;
	bc1_palette(c0, c1, bc1, &pal);
	bool three = bc1 && c0 <= c1;
	int total = 0;
	uint idx = 0;
	for (int i = 0; i < 16; i++)
	{
		uint sel = 3;
		if ((*opaque)[i])
		{
			int best = int::max;
			int count = three ? 3 : 4;
			for (int k = 0; k < count; k++)
			{
				int dr = pal[k][0] - (*px)[i * 4];
				int dg = pal[k][1] - (*px)[i * 4 + 1];
				int db = pal[k][2] - (*px)[i * 4 + 2];
				int e = dr * dr + dg * dg + db * db;
				if (e < best)
				{
					best = e;
					sel = (uint)k;
				}
			}
			total += best;
		}
		idx |= sel << (2 * i);
	}
	*indices = idx;
	return total;
}

<* Puts c0 / c1 in the order the mode needs and fits them. *>
fn int bc1_try(char[64]* px, bool[16]* opaque, uint a, uint b, bool bc1, bool three, uint* c0, uint* c1, uint* indices)
{
	if (three)
	{
		*c0 = math::min(a, b);
		*c1 = math::max(a, b);
	}
	else
	{
		*c0 = math::max(a, b);
		*c1 = math::min(a, b);
	}
	return bc1_fit(px, opaque, *c0, *c1, bc1, indices);
}

<*
 Encodes 16 RGBA pixels as a BC1 colour block (8 bytes). `bc1`: a BC1
 texture, transparent pixels (alpha < 128) use the punch-through mode; false
 for the colour half of BC2 / BC3, which is always 4 colours.
*>
fn void encode_bc1(char[64]* px, char* dst, bool bc1)
{
	bool[16] opaque;
	float[4][16] pts;
	int n = 0;
	for (int i = 0; i < 16; i++)
	{
		opaque[i] = !bc1 || (*px)[i * 4 + 3] >= 128;
		if (!opaque[i]) continue;
		for (int c = 0; c < 3; c++) pts[n][c] = (*px)[i * 4 + c];
		n++;
	}
	bool three = n < 16;
	uint c0;
	uint c1;
	uint indices;
	if (n == 0)
	{
		// all transparent
		c0 = 0;
		c1 = 0;
		indices = 0xFFFFFFFF;
		put_bc1(dst, c0, c1, indices);
		return;
	}
	// one colour: exact match tables
	bool single = true;
	for (int i = 1; i < n && single; i++)
	{
		single = pts[i][0] == pts[0][0] && pts[i][1] == pts[0][1] && pts[i][2] == pts[0][2];
	}
	if (single && !three)
	{
		int r = (int)pts[0][0];
		int g = (int)pts[0][1];
		int b = (int)pts[0][2];
		uint hi = (uint)omatch5[r][0] << 11 | (uint)omatch6[g][0] << 5 | omatch5[b][0];
		uint lo = (uint)omatch5[r][1] << 11 | (uint)omatch6[g][1] << 5 | omatch5[b][1];
		int err1 = bc1_try(px, &opaque, hi, lo, bc1, false, &c0, &c1, &indices);
		// and the plain rounding, in case it is exact
		float[4] col = { pts[0][0], pts[0][1], pts[0][2], 0 };
		uint q = quant565(&col);
		uint q0;
		uint q1;
		uint qi;
		int err2 = bc1_try(px, &opaque, q, q, bc1, false, &q0, &q1, &qi);
		if (err2 < err1)
		{
			c0 = q0;
			c1 = q1;
			indices = qi;
		}
		put_bc1(dst, c0, c1, indices);
		return;
	}
	float[4] mean;
	float[4] axis;
	principal_axis(&pts, n, 3, &mean, &axis);
	float tmin = 1e9f;
	float tmax = -1e9f;
	for (int i = 0; i < n; i++)
	{
		float t = 0;
		for (int c = 0; c < 3; c++) t += (pts[i][c] - mean[c]) * axis[c];
		tmin = math::min(tmin, t);
		tmax = math::max(tmax, t);
	}
	float[4] e0;
	float[4] e1;
	for (int c = 0; c < 3; c++)
	{
		e0[c] = mean[c] + axis[c] * tmax;
		e1[c] = mean[c] + axis[c] * tmin;
	}
	int best = bc1_try(px, &opaque, quant565(&e0), quant565(&e1), bc1, three, &c0, &c1, &indices);
	// least-squares refinement of the end points from the indices
	for (int iter = 0; iter < 2 && best > 0; iter++)
	{
		float a2 = 0;
		float b2 = 0;
		float ab = 0;
		float[4] ax;
		float[4] bx;
		for (int i = 0; i < 16; i++)
		{
			if (!opaque[i]) continue;
			uint sel = (indices >> (2 * i)) & 3;
			float t;
			if (three)
			{
				t = sel == 0 ? 0.0f : sel == 1 ? 1.0f : 0.5f;
			}
			else
			{
				t = sel == 0 ? 0.0f : sel == 1 ? 1.0f : sel == 2 ? 1.0f / 3 : 2.0f / 3;
			}
			float s = 1 - t;
			a2 += s * s;
			b2 += t * t;
			ab += s * t;
			for (int c = 0; c < 3; c++)
			{
				ax[c] += s * (*px)[i * 4 + c];
				bx[c] += t * (*px)[i * 4 + c];
			}
		}
		float det = a2 * b2 - ab * ab;
		if (math::abs(det) < 1e-6f) break;
		float[4] na;
		float[4] nb;
		for (int c = 0; c < 3; c++)
		{
			na[c] = math::clamp((ax[c] * b2 - bx[c] * ab) / det, 0.0f, 255.0f);
			nb[c] = math::clamp((bx[c] * a2 - ax[c] * ab) / det, 0.0f, 255.0f);
		}
		uint t0;
		uint t1;
		uint ti;
		int err = bc1_try(px, &opaque, quant565(&na), quant565(&nb), bc1, three, &t0, &t1, &ti);
		if (err >= best) break;
		best = err;
		c0 = t0;
		c1 = t1;
		indices = ti;
	}
	put_bc1(dst, c0, c1, indices);
}

fn void put_bc1(char* dst, uint c0, uint c1, uint indices)
{
	dst[0] = (char)c0;
	dst[1] = (char)(c0 >> 8);
	dst[2] = (char)c1;
	dst[3] = (char)(c1 >> 8);
	dst[4] = (char)indices;
	dst[5] = (char)(indices >> 8);
	dst[6] = (char)(indices >> 16);
	dst[7] = (char)(indices >> 24);
}

// ---------------------------------------------------------------- BC4 encoding

fn int bc4_fit(int[16]* v, int a0, int a1, int top, ulong* bits)
{
	int[8] pal;
	bc4_palette(a0, a1, &pal, top);
	int total = 0;
	ulong b = 0;
	for (int i = 0; i < 16; i++)
	{
		int best = int::max;
		int sel = 0;
		for (int k = 0; k < 8; k++)
		{
			int d = pal[k] - (*v)[i];
			if (d * d < best)
			{
				best = d * d;
				sel = k;
			}
		}
		total += best;
		b |= (ulong)sel << (3 * i);
	}
	*bits = b;
	return total;
}

<*
 Encodes one channel of 16 RGBA pixels as a BC4 block (8 bytes).
 `signed`: BC4 / BC5 SNORM, the channel's 0 … 255 meaning -1 … 1.
*>
fn void encode_bc4(char[64]* px, int channel, char* dst, bool signed = false)
{
	int top = signed ? 254 : 255;
	int[16] v;
	int lo = top;
	int hi = 0;
	int lo6 = top;   // without the exact 0 / top of the 6-value mode
	int hi6 = 0;
	for (int i = 0; i < 16; i++)
	{
		int x = (*px)[i * 4 + channel];
		v[i] = signed ? (x * 254 + 127) / 255 : x;
		lo = math::min(lo, v[i]);
		hi = math::max(hi, v[i]);
		if (v[i] != 0 && v[i] != top)
		{
			lo6 = math::min(lo6, v[i]);
			hi6 = math::max(hi6, v[i]);
		}
	}
	int a0 = hi;
	int a1 = lo;
	ulong bits = 0;
	if (hi == lo)
	{
		put_bc4(dst, hi, lo, 0, signed);
		return;
	}
	int best = bc4_fit(&v, hi, lo, top, &bits);
	for (int iter = 0; iter < 2 && best > 0; iter++)
	{
		// least squares: value = (1 - t) * a0 + t * a1, t of each index
		float a2 = 0;
		float b2 = 0;
		float ab = 0;
		float ax = 0;
		float bx = 0;
		for (int i = 0; i < 16; i++)
		{
			int sel = (int)(bits >> (3 * i)) & 7;
			float t = sel == 0 ? 0.0f : sel == 1 ? 1.0f : (float)(sel - 1) / 7.0f;
			float s = 1 - t;
			a2 += s * s;
			b2 += t * t;
			ab += s * t;
			ax += s * v[i];
			bx += t * v[i];
		}
		float det = a2 * b2 - ab * ab;
		if (math::abs(det) < 1e-6f) break;
		int n0 = math::clamp((int)((ax * b2 - bx * ab) / det + 0.5f), 0, top);
		int n1 = math::clamp((int)((bx * a2 - ax * ab) / det + 0.5f), 0, top);
		if (n0 <= n1) break;
		ulong nb;
		int err = bc4_fit(&v, n0, n1, top, &nb);
		if (err >= best) break;
		best = err;
		a0 = n0;
		a1 = n1;
		bits = nb;
	}
	if (best > 0 && (lo == 0 || hi == top))
	{
		// 6-value mode: a0 <= a1, plus exact 0 and top
		if (lo6 > hi6)
		{
			lo6 = lo;
			hi6 = hi;
		}
		ulong nb;
		int err = bc4_fit(&v, lo6, hi6, top, &nb);
		if (err < best)
		{
			best = err;
			a0 = lo6;
			a1 = hi6;
			bits = nb;
		}
	}
	put_bc4(dst, a0, a1, bits, signed);
}

fn void put_bc4(char* dst, int a0, int a1, ulong bits, bool signed)
{
	dst[0] = (char)(signed ? a0 - 127 : a0);
	dst[1] = (char)(signed ? a1 - 127 : a1);
	for (int i = 0; i < 6; i++) dst[2 + i] = (char)(bits >> (8 * i));
}
