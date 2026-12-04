<*
 Resampling: downscaling and mipmap generation.

 A separable filter (Mitchell-Netravali by default, B = C = 1/3), clamped at
 the edges. sRGB data is filtered in linear light and converted back.
 Alpha is filtered on its own ("separate alpha"); without it the colour is
 weighted by alpha so transparent pixels do not bleed into the visible ones.
 Rows are filtered horizontally on demand into a small ring, so a 4K
 texture needs a few rows of floats, not a full float copy.
*>
module bam::textures;
import std::math;

enum Filter : char
{
	MITCHELL,
	TRIANGLE,
	BOX,
}

fn String Filter.label(self)
{
	switch (self)
	{
		case MITCHELL: return "Mitchell";
		case TRIANGLE: return "Triangle (bilinear)";
		case BOX: return "Box";
	}
}

fn float Filter.support(self)
{
	switch (self)
	{
		case MITCHELL: return 2.0f;
		case TRIANGLE: return 1.0f;
		case BOX: return 0.5f;
	}
}

fn float Filter.weight(self, float x)
{
	x = math::abs(x);
	switch (self)
	{
		case MITCHELL:
			const float B = 1.0f / 3;
			const float C = 1.0f / 3;
			if (x < 1) return ((12 - 9 * B - 6 * C) * x * x * x + (-18 + 12 * B + 6 * C) * x * x + (6 - 2 * B)) / 6;
			if (x < 2) return ((-B - 6 * C) * x * x * x + (6 * B + 30 * C) * x * x + (-12 * B - 48 * C) * x + (8 * B + 24 * C)) / 6;
			return 0;
		case TRIANGLE:
			return x < 1 ? 1 - x : 0;
		case BOX:
			return x <= 0.5f ? 1 : 0;
	}
}

struct ResampleOptions
{
	Filter filter;
	bool srgb;            // colour channels hold sRGB data
	bool weighted_alpha;  // colour weighted by alpha (separate alpha off)
	bool renormalize;     // a normal map: unit vectors after filtering
}

const int LINEAR_STEPS = 16384;
float[256] srgb_to_linear;
char[LINEAR_STEPS] linear_to_srgb;

fn void init_srgb_tables() @init
{
	for (int i = 0; i < 256; i++)
	{
		float c = i / 255.0f;
		srgb_to_linear[i] = c <= 0.04045f ? c / 12.92f : (float)math::pow((c + 0.055) / 1.055, 2.4);
	}
	for (int i = 0; i < LINEAR_STEPS; i++)
	{
		double l = (double)i / (LINEAR_STEPS - 1);
		double s = l <= 0.0031308 ? l * 12.92 : 1.055 * math::pow(l, 1 / 2.4) - 0.055;
		linear_to_srgb[i] = (char)math::clamp((int)(s * 255 + 0.5), 0, 255);
	}
}

<* Filter taps of one axis: for output i, `count` source indices and weights from i * max. *>
struct Taps
{
	int max;
	int[] count;
	int[] index;
	float[] weight;
}

fn Taps make_taps(Filter f, uint src, uint dst, Allocator allocator)
{
	float scale = (float)src / dst;
	float fscale = math::max(scale, 1.0f);
	float radius = f.support() * fscale;
	Taps t;
	t.max = (int)math::ceil(radius * 2) + 2;
	t.count = alloc::alloc_array(allocator, int, dst);
	t.index = alloc::alloc_array(allocator, int, (sz)dst * t.max);
	t.weight = alloc::alloc_array(allocator, float, (sz)dst * t.max);
	for (uint o = 0; o < dst; o++)
	{
		float center = (o + 0.5f) * scale;
		int lo = (int)math::floor(center - radius);
		int hi = (int)math::ceil(center + radius);
		int n = 0;
		float sum = 0;
		sz base = (sz)o * t.max;
		for (int i = lo; i <= hi && n < t.max; i++)
		{
			float w = f.weight((i + 0.5f - center) / fscale);
			if (w == 0) continue;
			t.index[base + n] = math::clamp(i, 0, (int)src - 1);
			t.weight[base + n] = w;
			sum += w;
			n++;
		}
		if (n == 0 || math::abs(sum) < 1e-6f)
		{
			t.index[base] = math::clamp((int)center, 0, (int)src - 1);
			t.weight[base] = 1;
			n = 1;
			sum = 1;
		}
		for (int k = 0; k < n; k++) t.weight[base + k] /= sum;
		t.count[o] = n;
	}
	return t;
}

const int STRIDE = 7;  // per pixel in the row ring: r g b a, then r g b weighted by alpha

<* Filters source row `y` horizontally into `row` (dst width × STRIDE floats). *>
fn void filter_row(Image* src, uint y, Taps* tx, uint dw, ResampleOptions* o, float[] row)
{
	char* line = &src.px[(sz)y * src.width * 4];
	for (uint x = 0; x < dw; x++)
	{
		float[STRIDE] acc;
		sz base = (sz)x * tx.max;
		for (int k = 0; k < tx.count[x]; k++)
		{
			float w = tx.weight[base + k];
			char* p = line + (sz)tx.index[base + k] * 4;
			float a = p[3] / 255.0f;
			for (int c = 0; c < 3; c++)
			{
				float v = o.srgb ? srgb_to_linear[p[c]] : p[c] / 255.0f;
				acc[c] += w * v;
				acc[4 + c] += w * a * v;
			}
			acc[3] += w * a;
		}
		row[(sz)x * STRIDE : STRIDE] = acc[..];
	}
}

<* A copy of `src` resized to dw × dh. *>
fn Image resample(Image* src, uint dw, uint dh, ResampleOptions* o, Allocator allocator)
{
	Image dst = image_new(dw, dh, allocator);
	@pool()
	{
		Taps tx = make_taps(o.filter, src.width, dw, tmem);
		Taps ty = make_taps(o.filter, src.height, dh, tmem);
		// ring of horizontally filtered rows; rows only move forward
		int slots = ty.max + 1;
		float[] ring = mem::talloc_array(float, (sz)slots * dw * STRIDE);
		int[] held = mem::talloc_array(int, slots);
		held[..] = -1;
		float[] acc = mem::talloc_array(float, (sz)dw * STRIDE);
		for (uint y = 0; y < dh; y++)
		{
			acc[..] = 0;
			sz base = (sz)y * ty.max;
			for (int k = 0; k < ty.count[y]; k++)
			{
				int sy = ty.index[base + k];
				int slot = sy % slots;
				float[] row = ring[(sz)slot * dw * STRIDE : (sz)dw * STRIDE];
				if (held[slot] != sy)
				{
					filter_row(src, (uint)sy, &tx, dw, o, row);
					held[slot] = sy;
				}
				float w = ty.weight[base + k];
				for (sz i = 0; i < row.len; i++) acc[i] += w * row[i];
			}
			char* out = &dst.px[(sz)y * dw * 4];
			for (uint x = 0; x < dw; x++)
			{
				float* p = &acc[(sz)x * STRIDE];
				float a = math::clamp(p[3], 0.0f, 1.0f);
				float[3] col;
				bool weighted = o.weighted_alpha && p[3] > 1e-4f;
				for (int c = 0; c < 3; c++) col[c] = weighted ? p[4 + c] / p[3] : p[c];
				if (o.renormalize)
				{
					float nx = col[0] * 2 - 1;
					float ny = col[1] * 2 - 1;
					float nz = col[2] * 2 - 1;
					float len = math::sqrt(nx * nx + ny * ny + nz * nz);
					if (len > 1e-4f)
					{
						col[0] = (nx / len + 1) / 2;
						col[1] = (ny / len + 1) / 2;
						col[2] = (nz / len + 1) / 2;
					}
				}
				for (int c = 0; c < 3; c++)
				{
					float v = math::clamp(col[c], 0.0f, 1.0f);
					out[(sz)x * 4 + c] = o.srgb ? linear_to_srgb[(int)(v * (LINEAR_STEPS - 1) + 0.5f)] : (char)(v * 255 + 0.5f);
				}
				out[(sz)x * 4 + 3] = (char)(a * 255 + 0.5f);
			}
		}
	};
	return dst;
}

<* Number of levels of a full mip chain down to 1 × 1. *>
fn uint full_mip_count(uint width, uint height)
{
	uint n = 1;
	uint s = math::max(width, height);
	while (s > 1)
	{
		s >>= 1;
		n++;
	}
	return n;
}
