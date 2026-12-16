<*
 How an image is cut into tiles for the networks (from TextureUp): cores of
 `tile` pixels, each read with TILE_OVERLAP pixels of context on every side
 (mirrored, or wrapped for tileable textures, at the image's borders), so
 the network sees past the core's edge and the cores join without seams.
 Only each tile's core goes into the result. Pure CPU, so it is tested
 without a GPU.
*>
module bam::upscale::gpu;
import std::core::mem, std::collections::list, std::math;

const uint TILE_OVERLAP = 16;

enum EdgeMode : char
{
	REFLECT,   // mirror at the borders (normal images)
	WRAP,      // tileable textures: borders see the opposite side
}

fn int edge_index(int i, int n, EdgeMode mode)
{
	if (i >= 0 && i < n) return i;
	if (mode == WRAP)
	{
		int m = i % n;
		return m < 0 ? m + n : m;
	}
	if (n == 1) return 0;
	int period = 2 * (n - 1);
	int m = i % period;
	if (m < 0) m += period;
	return m < n ? m : period - m;
}

struct TileJob
{
	uint x0;   // core origin in input pixels
	uint y0;
	uint cw;   // core size
	uint ch;
}

struct TilePlan
{
	uint core_w;   // core size (the last row / column of tiles may use less)
	uint core_h;
	uint tw;       // tile size the network runs on: core + 2 * overlap
	uint th;
	List{TileJob} jobs;
}

<* The tiles of a w x h image: small images get one tile that just covers them. *>
fn TilePlan plan_tiles(uint w, uint h, uint tile, Allocator allocator)
{
	TilePlan p;
	p.core_w = math::min(tile, (w + ROW_BLOCK - 1) / ROW_BLOCK * ROW_BLOCK);
	p.core_h = math::min(tile, (h + ROW_BLOCK - 1) / ROW_BLOCK * ROW_BLOCK);
	p.tw = p.core_w + 2 * TILE_OVERLAP;
	p.th = p.core_h + 2 * TILE_OVERLAP;
	p.jobs.init(allocator);
	for (uint y = 0; y < h; y += p.core_h)
	{
		for (uint x = 0; x < w; x += p.core_w)
		{
			p.jobs.push({ x, y, math::min(p.core_w, w - x), math::min(p.core_h, h - y) });
		}
	}
	return p;
}

fn void TilePlan.free(&self) => self.jobs.free();

<* Fills a network input tile (tw x th float RGB) for `job`: the core and its overlap, borders mirrored or wrapped. *>
fn void fill_tile(float[] src, uint w, uint h, TilePlan* plan, TileJob* job, float* dst, EdgeMode edge)
{
	int ox = (int)job.x0 - (int)TILE_OVERLAP;
	int oy = (int)job.y0 - (int)TILE_OVERLAP;
	for (uint ty = 0; ty < plan.th; ty++)
	{
		int sy = edge_index(oy + (int)ty, (int)h, edge);
		for (uint tx = 0; tx < plan.tw; tx++)
		{
			int sx = edge_index(ox + (int)tx, (int)w, edge);
			sz si = ((sz)sy * w + sx) * 3;
			sz di = ((sz)ty * plan.tw + tx) * 3;
			dst[di] = src[si];
			dst[di + 1] = src[si + 1];
			dst[di + 2] = src[si + 2];
		}
	}
}

<* Copies the core of a network output tile ((tw * s) x (th * s) float RGB) into `dst`, the whole (w * s)-wide result. *>
fn void gather_tile(float* out, TilePlan* plan, TileJob* job, float[] dst, uint w, uint s)
{
	uint otw = plan.tw * s;
	uint dw = w * s;
	uint off = TILE_OVERLAP * s;
	for (uint y = 0; y < job.ch * s; y++)
	{
		float* srow = out + ((sz)(y + off) * otw + off) * 3;
		float* drow = &dst[((sz)(job.y0 * s + y) * dw + (sz)(job.x0 * s)) * 3];
		mem::copy(drow, srow, (sz)job.cw * s * 3 * 4);
	}
}
