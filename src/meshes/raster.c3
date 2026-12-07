<*
 Draws a Mesh into RGBA pixels for the preview: a small software rasterizer
 (the preview is one image, so it needs no GPU code of its own).

 The view is a rotation (model space to view space: right, up, toward the
 viewer), a zoom and a pan; turntable() makes the usual one: turned by `yaw`
 around the model's up axis (Z) and seen from `pitch` above. Parallel
 projection, fitted to the image by the bounding sphere so the model keeps
 its size while it turns. Faces are flat shaded from both sides (many models
 have single-sided planes), with a depth buffer. Drawn at `samples` times the
 size and averaged down (2: smooth edges; 1: quicker, while a view moves);
 where nothing is drawn the image is transparent.

 The large preview lights the model (Shading LIT / PBR, after
 Mesh.compute_shading): smooth normals from the vertices, bent by the
 part's normal map, under a key light and a fill light that turn with the
 view, plus ambient light. LIT is the classic look of the older games'
 viewers (diffuse and a white highlight); PBR, for Starfield, takes the
 roughness and metalness maps (a GGX highlight, metals tinted by their
 colour). Lighting costs several times the flat drawing: both previews
 draw it in bands on the task pool's threads (render_rect's `threads`).
*>
module bam::meshes;
import std::math, std::thread, std::atomic;
import bam::core::threading;

const float DEFAULT_YAW = 0.6f;     // radians: a three-quarter view of the front
const float DEFAULT_PITCH = 0.3f;

enum Shading : char
{
	FLAT,    // one shade a face (the details panel)
	LIT,     // smooth normals, normal maps, diffuse and specular light
	PBR,     // as LIT, with roughness and metalness (Starfield)
}

struct View
{
	float[9] rot;    // rows: right, up, toward the viewer, in model space
	float zoom;      // 1: the bounding sphere fills the image
	float pan_x;     // shift right, in sizes of the image's smaller side
	float pan_y;     // shift down
}

<* Turned by `yaw` around the model's up axis (Z), seen from `pitch` above, from its front (+Y). *>
fn View turntable(float yaw, float pitch)
{
	float cy = math::cos(yaw);
	float sy = math::sin(yaw);
	float cp = math::cos(pitch);
	float sp = math::sin(pitch);
	return {
		.rot = {
			-cy, sy, 0,
			-sy * sp, -cy * sp, cp,
			sy * cp, cy * cp, sp,
		},
		.zoom = 1,
	};
}

fn View default_view() => turntable(DEFAULT_YAW, DEFAULT_PITCH);

<*
 Turns the model as a drag on the screen does: `dx` radians around the
 screen's up axis (right: its front turns right), `dy` around the screen's
 right axis (down: its front turns down). Free: no axis is kept upright.
*>
fn void View.turn(&self, float dx, float dy)
{
	float[9] r = self.rot;
	float c = math::cos(dx);
	float s = math::sin(dx);
	for (int k = 0; k < 3; k++)
	{
		float right = r[k];
		float near = r[6 + k];
		r[k] = right * c + near * s;
		r[6 + k] = near * c - right * s;
	}
	c = math::cos(dy);
	s = math::sin(dy);
	for (int k = 0; k < 3; k++)
	{
		float up = r[3 + k];
		float near = r[6 + k];
		r[3 + k] = up * c - near * s;
		r[6 + k] = near * c + up * s;
	}
	// keep it a rotation (rounding adds up over many small turns)
	normalize3(r[0:3]);
	float d = r[3] * r[0] + r[4] * r[1] + r[5] * r[2];
	for (int k = 0; k < 3; k++) r[3 + k] -= d * r[k];
	normalize3(r[3:3]);
	r[6] = r[1] * r[5] - r[2] * r[4];
	r[7] = r[2] * r[3] - r[0] * r[5];
	r[8] = r[0] * r[4] - r[1] * r[3];
	self.rot = r;
}

fn void normalize3(float[] v) @private
{
	float len = math::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
	if (len <= 0) return;
	foreach (&x : v) *x /= len;
}

<* Centre and radius of the sphere the view is fitted to. *>
struct Bounds
{
	float[3] center;
	float radius;
}

fn Bounds bounds(Mesh* m)
{
	Bounds b;
	sz n = m.vertex_count();
	if (!n) return b;
	float[3] lo = { float::inf, float::inf, float::inf };
	float[3] hi = { -float::inf, -float::inf, -float::inf };
	for (sz i = 0; i < n; i++)
	{
		for (int k = 0; k < 3; k++)
		{
			float v = m.pos[i * 3 + k];
			if (v < lo[k]) lo[k] = v;
			if (v > hi[k]) hi[k] = v;
		}
	}
	for (int k = 0; k < 3; k++) b.center[k] = (lo[k] + hi[k]) * 0.5f;
	float r2 = 0;
	for (sz i = 0; i < n; i++)
	{
		float dx = m.pos[i * 3] - b.center[0];
		float dy = m.pos[i * 3 + 1] - b.center[1];
		float dz = m.pos[i * 3 + 2] - b.center[2];
		float d = dx * dx + dy * dy + dz * dz;
		if (d > r2) r2 = d;
	}
	b.radius = math::sqrt(r2);
	return b;
}

<*
 Draws `m` as `size` × `size` RGBA pixels into `out` (size * size * 4 bytes).
 `rgb` is the model's colour (0..1).
*>
fn void render(Mesh* m, Bounds* b, View view, uint size, char[] out, float[3] rgb)
{
	render_rect(m, b, view, size, size, out, rgb, 2);
}

<*
 Draws `m` as `width` × `height` RGBA pixels into `out`, at `samples` (1 or
 2) per pixel and axis. LIT and PBR need Mesh.compute_shading (else FLAT).
 With `threads` above 1, the image is cut into bands of rows drawn at once
 on the task pool (each band clips every triangle to its rows: no band
 writes another's pixels); the same pixels as with one thread.
*>
fn void render_rect(Mesh* m, Bounds* b, View view, uint width, uint height, char[] out, float[3] rgb, uint samples = 2, Shading shading = FLAT, uint threads = 1)
{
	out[..] = 0;
	sz n = m.vertex_count();
	if (!n || b.radius <= 0 || width == 0 || height == 0) return;
	samples = math::clamp(samples, 1u, 2u);
	uint bw = width * samples;
	uint bh = height * samples;
	@pool()
	{
		// view space: x right, y down (pixels), z toward the viewer
		float[] vx = alloc::new_array(tmem, float, n);
		float[] vy = alloc::new_array(tmem, float, n);
		float[] vz = alloc::new_array(tmem, float, n);
		float[9] r = view.rot;
		float side = (float)math::min(bw, bh);
		float zoom = view.zoom > 0 ? view.zoom : 1;
		float scale = side * 0.47f * zoom / b.radius;
		float cx = (float)bw * 0.5f + view.pan_x * side;
		float cy = (float)bh * 0.5f + view.pan_y * side;
		for (sz i = 0; i < n; i++)
		{
			float x = m.pos[i * 3] - b.center[0];
			float y = m.pos[i * 3 + 1] - b.center[1];
			float z = m.pos[i * 3 + 2] - b.center[2];
			vx[i] = cx + (r[0] * x + r[1] * y + r[2] * z) * scale;
			vy[i] = cy - (r[3] * x + r[4] * y + r[5] * z) * scale;
			vz[i] = (r[6] * x + r[7] * y + r[8] * z) * scale;
		}

		Target target = {
			.bw = bw,
			.bh = bh,
			.row1 = bh,
			.depth = alloc::new_array(tmem, float, (sz)bw * bh),
			.color = alloc::new_array(tmem, char, (sz)bw * bh * 4),   // alpha 0: nothing drawn
			.vx = vx, .vy = vy, .vz = vz,
			.rgb = rgb,
			.rot = r,
		};
		if (shading != FLAT && m.nrm.len() == n * 3 && m.tan.len() == n * 4)
		{
			// normals and tangents in view space (a rotation: no scale)
			target.nrm = alloc::new_array(tmem, float, n * 3);
			target.tan = alloc::new_array(tmem, float, n * 4);
			for (sz i = 0; i < n; i++)
			{
				for (int row = 0; row < 3; row++)
				{
					target.nrm[i * 3 + row] = r[row * 3] * m.nrm[i * 3] + r[row * 3 + 1] * m.nrm[i * 3 + 1] + r[row * 3 + 2] * m.nrm[i * 3 + 2];
					target.tan[i * 4 + row] = r[row * 3] * m.tan[i * 4] + r[row * 3 + 1] * m.tan[i * 4 + 1] + r[row * 3 + 2] * m.tan[i * 4 + 2];
				}
				target.tan[i * 4 + 3] = m.tan[i * 4 + 3];
			}
			target.lit = true;
			target.pbr = shading == PBR;
		}

		Frame frame = {
			.m = m,
			.target = &target,
			.out = out,
			.width = width,
			.height = height,
			.samples = samples,
		};
		threads = math::clamp(threads, 1u, 64u);
		if (threads == 1)
		{
			frame.bands = 1;
			frame.band_rows = height;
			draw_band(&frame, 0);
			return;
		}
		// a few bands a thread: the model sits in the middle, its rows cost more than the edges'
		frame.bands = math::min(height, threads * 4);
		frame.band_rows = (height + frame.bands - 1) / frame.bands;
		frame.bands = (height + frame.band_rows - 1) / frame.band_rows;
		run_bands(&frame, threads);
	};
}

<* One image being drawn in bands: what each band reads, and which bands are taken. *>
struct Frame @private
{
	Mesh* m;
	Target* target;
	char[] out;
	uint width;
	uint height;
	uint samples;
	uint bands;
	uint band_rows;        // rows of `out` a band
}

<*
 Draws output rows [band * band_rows, + band_rows): clears its rows, draws
 every part clipped to them, then averages them down into `out`.
*>
fn void draw_band(Frame* f, uint band) @private
{
	uint y0 = band * f.band_rows;
	uint y1 = math::min(y0 + f.band_rows, f.height);
	if (y0 >= y1) return;
	Target t = *f.target;
	t.row0 = y0 * f.samples;
	t.row1 = y1 * f.samples;
	sz first = (sz)t.row0 * t.bw;
	sz last = (sz)t.row1 * t.bw;
	t.depth[first..last - 1] = -float::inf;
	t.color[first * 4..last * 4 - 1] = 0;
	Mesh* m = f.m;
	if (!m.parts.len())
	{
		Part whole = { .tri_count = (uint)m.triangle_count(), .image = -1 };
		draw_part(m, &t, &whole);
	}
	// the solid parts first; the see-through ones over them, in the file's order
	for (int pass = 0; pass < 2; pass++)
	{
		foreach (&p : m.parts)
		{
			if (p.alpha_blend == (pass == 0)) continue;
			draw_part(m, &t, p);
		}
	}

	char[] out = f.out;
	uint width = f.width;
	if (f.samples == 1)
	{
		out[first * 4..last * 4 - 1] = t.color[first * 4..last * 4 - 1];
		return;
	}
	// average 2 × 2 down, the colours by their alpha; coverage (and see-through parts) become alpha
	uint bw = t.bw;
	for (uint y = y0; y < y1; y++)
	{
		for (uint x = 0; x < width; x++)
		{
			uint[3] sum;
			uint alpha = 0;
			for (uint k = 0; k < 4; k++)
			{
				sz si = ((sz)(y * 2 + k / 2) * bw + (sz)(x * 2 + k % 2)) * 4;
				uint a = t.color[si + 3];
				if (!a) continue;
				for (int ch = 0; ch < 3; ch++) sum[ch] += t.color[si + ch] * a;
				alpha += a;
			}
			if (!alpha) continue;
			sz o = ((sz)y * width + x) * 4;
			for (int ch = 0; ch < 3; ch++) out[o + ch] = (char)(sum[ch] / alpha);
			out[o + 3] = (char)(alpha / 4);
		}
	}
}

<*
 The bands of one image, shared by the threads drawing it. Lives on the
 heap: a pool worker may only get to its job after the image is done (it
 then finds no band left), so the last of the caller and the jobs frees it.
*>
struct BandWork @private
{
	Frame* frame;            // read only after taking a band: the caller waits until it is drawn
	uint bands;
	Atomic{uint} next;       // the next band to take
	Atomic{uint} done;       // bands drawn
	Atomic{uint} refs;       // the caller and the jobs not yet run
	Allocator allocator;     // what made it (the last to let go may be another thread, with another `mem`)
	Mutex lock;
	ConditionVariable all_done;
}

<*
 Draws f's bands on `threads` threads: this one and threads - 1 jobs on the
 task pool, ahead of its queued bulk work. Bands are taken one at a time,
 so a busy pool only means this thread draws more of them.
*>
fn void run_bands(Frame* f, uint threads) @private
{
	BandWork* w = mem::new(BandWork);
	w.allocator = mem;
	w.frame = f;
	w.bands = f.bands;
	(void)w.lock.init();
	(void)w.all_done.init();
	TaskPool* pool = threading::pool();
	uint jobs = math::min(math::min(threads - 1, (uint)pool.worker_count()), f.bands - 1);
	w.refs.store(jobs + 1);
	for (uint i = 0; i < jobs; i++) pool.submit(&band_job, w);
	take_bands(w);
	w.lock.lock();
	while (w.done.load() < f.bands) w.all_done.wait(&w.lock);
	w.lock.unlock();
	release_bands(w);
}

fn void band_job(void* ctx, sz unused) @private
{
	BandWork* w = ctx;
	take_bands(w);
	release_bands(w);
}

fn void take_bands(BandWork* w) @private
{
	uint bands = w.bands;
	while (true)
	{
		uint band = w.next.add(1);
		if (band >= bands) return;
		draw_band(w.frame, band);
		if (w.done.add(1) + 1 == bands)
		{
			w.lock.lock();
			w.all_done.broadcast();
			w.lock.unlock();
		}
	}
}

fn void release_bands(BandWork* w) @private
{
	if (w.refs.sub(1) != 1) return;
	w.lock.destroy();
	w.all_done.destroy();
	alloc::free(w.allocator, w);
}

<* What render() draws into: the supersampled buffers and the vertices in view space. *>
struct Target @private
{
	uint bw;
	uint bh;
	uint row0;       // the rows drawn: [row0, row1) (a band)
	uint row1;
	float[] depth;
	char[] color;
	float[] vx;
	float[] vy;
	float[] vz;
	float[3] rgb;
	// lighting: per vertex, in view space (empty: flat)
	float[] nrm;
	float[] tan;
	bool lit;
	bool pbr;
	float[9] rot;    // the view's rotation (rows: right, up, toward the viewer, in model space)
}

fn void draw_part(Mesh* m, Target* t, Part* p) @private
{
	if (t.lit)
	{
		draw_lit(m, t, p);
	}
	else
	{
		draw_triangles(m, t, p);
	}
}

<*
 How see-through a part's pixel is (0..255), when the part's alpha test or
 blending reads it (255 otherwise): its opacity map (red; Starfield), else
 its colour texture's alpha (Starfield: the vertex alpha instead); times
 the vertex alpha (RGBA use) or the vertex colour channel its Starfield
 material names (`vc`: the vertex colour from Tint.at); times its
 material's alpha.
*>
fn char part_alpha(Part* p, Picture* pic, Picture* omap, float u, float v, float[4] vc) @private @inline
{
	if (!p.alpha_test && !p.alpha_blend) return 255;
	float a = 1;
	if (omap)
	{
		a = (float)omap.rgba[texel(omap, u, v)] / 255.0f;
	}
	else if (p.starfield_alpha)
	{
		a = vc[3];
	}
	else if (pic)
	{
		a = (float)pic.rgba[texel(pic, u, v) + 3] / 255.0f;
	}
	if (p.vertex_use == RGBA) a *= vc[3];
	if (p.vertex_channel >= 1 && p.vertex_channel <= 4) a *= vc[p.vertex_channel - 1];
	if (p.transparency > 0) a *= 1.0f - p.transparency;
	return (char)(math::clamp(a, 0.0f, 1.0f) * 255.0f + 0.5f);
}

<* A triangle's vertex colours (0..1 RGBA at its corners); `on` false when the mesh has none or all three are white. *>
struct Tint @private
{
	bool on;
	bool present;    // the mesh has vertex colours (white ones count for LERP)
	float[4][3] corner;
}

fn Tint triangle_tint(Mesh* m, uint a, uint b, uint c) @private @inline
{
	Tint t;
	if (m.col.len() < m.vertex_count() * 4) return t;
	t.present = true;
	uint[3] v = { a, b, c };
	for (int k = 0; k < 3; k++)
	{
		for (int ch = 0; ch < 4; ch++)
		{
			char x = m.col[(sz)v[k] * 4 + ch];
			if (x != 255) t.on = true;
			t.corner[k][ch] = (float)x / 255.0f;
		}
	}
	return t;
}

<*
 The vertex colour at a pixel (weights `w0` to `w2`): white when the
 triangle has none, or when the part uses neither them (Tint.put) nor
 their alpha (part_alpha).
*>
fn float[4] Tint.at(&self, Part* p, float w0, float w1, float w2) @private @inline
{
	if (!self.present) return { 1, 1, 1, 1 };
	if (!self.applies(p) && !p.starfield_alpha && !p.vertex_channel) return { 1, 1, 1, 1 };
	float[4] c;
	for (int ch = 0; ch < 4; ch++) c[ch] = w0 * self.corner[0][ch] + w1 * self.corner[1][ch] + w2 * self.corner[2][ch];
	return c;
}

fn bool Tint.applies(&self, Part* p) @private @inline
{
	switch (p.vertex_use)
	{
		case NONE: return false;
		case LERP: return self.present;
		default: return self.on;
	}
}

<* Puts the vertex colour `c` (from Tint.at) on a colour, as the part uses it. *>
fn void Tint.put(&self, Part* p, float[3]* col, float[4] c) @private @inline
{
	if (!self.applies(p)) return;
	if (p.vertex_use == LERP)
	{
		for (int ch = 0; ch < 3; ch++) (*col)[ch] += (c[ch] - (*col)[ch]) * c[3];
	}
	else
	{
		for (int ch = 0; ch < 3; ch++) (*col)[ch] *= c[ch];
	}
}

<*
 An effect's opacity at a pixel facing the viewer by `facing` (the cosine of
 the angle, 0..1): its colour's alpha, times its falloff (start opacity
 where facing reaches the start angle, stop opacity at the stop angle).
*>
fn float effect_fade(Part* p, float facing) @private @inline
{
	float a = p.effect_color[3];
	if (!p.falloff) return a;
	float[4] f = p.falloff_params;
	float t;
	if (math::abs(f[0] - f[1]) < 1e-4f)
	{
		t = facing >= f[0] ? 1 : 0;
	}
	else
	{
		t = math::clamp((facing - f[1]) / (f[0] - f[1]), 0.0f, 1.0f);
	}
	return a * math::clamp(f[3] + (f[2] - f[3]) * t, 0.0f, 1.0f);
}

<* An effect's colour at a pixel: its texture (else white) tinted by its colour; no light. *>
fn float[3] effect_color(Part* p, Picture* pic, float u, float v) @private @inline
{
	float[3] col = { 1, 1, 1 };
	if (pic)
	{
		sz ti = texel(pic, u, v);
		for (int ch = 0; ch < 3; ch++) col[ch] = (float)pic.rgba[ti + ch] / 255.0f;
	}
	for (int ch = 0; ch < 3; ch++) col[ch] *= p.effect_color[ch];
	return col;
}

<*
 Writes a pixel of a part: solid ones replace what is there (and its depth);
 see-through ones (alpha blending) go over it by their alpha and leave the
 depth for what is behind them.
*>
fn void put_pixel(Target* t, sz idx, float z, float[3] col, char alpha, bool blend, bool add = false) @private @inline
{
	sz o = idx * 4;
	if (blend && add)
	{
		// a glow adds its light: over nothing, as much alpha as it has light
		float a = (float)alpha / 255.0f;
		float peak = 0;
		for (int ch = 0; ch < 3; ch++)
		{
			float c = math::clamp(col[ch], 0.0f, 1.0f) * 255.0f * a;
			peak = math::max(peak, c);
			if (!t.color[o + 3])
			{
				t.color[o + ch] = (char)(math::clamp(col[ch], 0.0f, 1.0f) * 255.0f + 0.5f);
			}
			else
			{
				t.color[o + ch] = (char)math::min(255.0f, (float)t.color[o + ch] + c + 0.5f);
			}
		}
		if (!t.color[o + 3]) t.color[o + 3] = (char)(peak + 0.5f);
		return;
	}
	if (!blend || alpha == 255 || !t.color[o + 3])
	{
		for (int ch = 0; ch < 3; ch++) t.color[o + ch] = (char)math::clamp(col[ch] * 255.0f + 0.5f, 0.0f, 255.0f);
		t.color[o + 3] = blend ? alpha : 255;
		if (!blend) t.depth[idx] = z;
		return;
	}
	float a = (float)alpha / 255.0f;
	for (int ch = 0; ch < 3; ch++)
	{
		float c = math::clamp(col[ch] * 255.0f, 0.0f, 255.0f);
		t.color[o + ch] = (char)(c * a + (float)t.color[o + ch] * (1 - a) + 0.5f);
	}
	t.color[o + 3] = (char)((float)alpha + (float)t.color[o + 3] * (1 - a) + 0.5f);
}

<*
 Draws a part flat: its colour texture sampled at the UVs (nearest texel,
 repeating), or plain in the model colour. Shaded by the angle to the
 light, from both sides. Its alpha test leaves out texels under its
 alpha_ref (leaves, hair); alpha blending lays it over what is behind.
*>
fn void draw_triangles(Mesh* m, Target* t, Part* p) @private
{
	uint first = p.first_tri;
	uint count = p.tri_count;
	Picture* pic = p.image >= 0 && p.image < m.images.len() ? &m.images[p.image] : null;
	bool alpha_test = p.alpha_test;
	char alpha_ref = p.alpha_ref;
	// light from the upper left, a little toward the viewer
	float lx = -0.45f;
	float ly = 0.6f;
	float lz = 0.66f;
	uint bw = t.bw;
	bool textured = pic && pic.width && pic.height && pic.rgba.len >= (sz)pic.width * pic.height * 4;
	if (!textured) pic = null;
	Picture* omap = m.uv.len() >= m.vertex_count() * 2 ? map_picture(m, p.opacity_map) : null;
	textured = textured && m.uv.len() >= m.vertex_count() * 2;
	sz end = math::min((sz)first + count, m.triangle_count());
	for (sz tri = first; tri < end; tri++)
	{
		uint a = m.tris[tri * 3];
		uint bb = m.tris[tri * 3 + 1];
		uint c = m.tris[tri * 3 + 2];
		Tint tint = triangle_tint(m, a, bb, c);
		float ax = t.vx[a];
		float ay = t.vy[a];
		float az = t.vz[a];
		float bx = t.vx[bb];
		float by = t.vy[bb];
		float bz = t.vz[bb];
		float qx = t.vx[c];
		float qy = t.vy[c];
		float qz = t.vz[c];
		// outside this band's rows: nothing to draw (and nothing to set up)
		if (math::max(ay, math::max(by, qy)) < (float)t.row0 || math::min(ay, math::min(by, qy)) >= (float)t.row1) continue;

		// face normal in view space (y flipped back to up)
		float e1x = bx - ax;
		float e1y = ay - by;
		float e1z = bz - az;
		float e2x = qx - ax;
		float e2y = ay - qy;
		float e2z = qz - az;
		float nx = e1y * e2z - e1z * e2y;
		float ny = e1z * e2x - e1x * e2z;
		float nz = e1x * e2y - e1y * e2x;
		float len = math::sqrt(nx * nx + ny * ny + nz * nz);
		if (len <= 0) continue;
		float d = math::abs(nx * lx + ny * ly + nz * lz) / len;
		float facing = math::abs(nz) / len;
		float light = textured ? 0.4f + 0.6f * d : (40.0f + 215.0f * d) / 255.0f;
		char[3] plain = {
			(char)math::clamp(t.rgb[0] * light * 255.0f, 0.0f, 255.0f),
			(char)math::clamp(t.rgb[1] * light * 255.0f, 0.0f, 255.0f),
			(char)math::clamp(t.rgb[2] * light * 255.0f, 0.0f, 255.0f),
		};
		float ua;
		float va;
		float ub;
		float vb;
		float uc;
		float vc;
		bool uvs = textured || omap;
		if (uvs)
		{
			ua = m.uv[(sz)a * 2];
			va = m.uv[(sz)a * 2 + 1];
			ub = m.uv[(sz)bb * 2];
			vb = m.uv[(sz)bb * 2 + 1];
			uc = m.uv[(sz)c * 2];
			vc = m.uv[(sz)c * 2 + 1];
		}

		float area = (bx - ax) * (qy - ay) - (by - ay) * (qx - ax);
		if (math::abs(area) < 1e-6f) continue;
		int x0 = (int)math::max(0.0f, math::floor(math::min(ax, math::min(bx, qx))));
		int x1 = (int)math::min((float)bw - 1, math::ceil(math::max(ax, math::max(bx, qx))));
		int y0 = (int)math::max((float)t.row0, math::floor(math::min(ay, math::min(by, qy))));
		int y1 = (int)math::min((float)t.row1 - 1, math::ceil(math::max(ay, math::max(by, qy))));
		float inv = 1.0f / area;
		for (int py = y0; py <= y1; py++)
		{
			float fy = (float)py + 0.5f;
			for (int px = x0; px <= x1; px++)
			{
				float fx = (float)px + 0.5f;
				float w0 = ((bx - fx) * (qy - fy) - (by - fy) * (qx - fx)) * inv;
				float w1 = ((qx - fx) * (ay - fy) - (qy - fy) * (ax - fx)) * inv;
				float w2 = 1.0f - w0 - w1;
				if (w0 < 0 || w1 < 0 || w2 < 0) continue;
				float z = w0 * az + w1 * bz + w2 * qz;
				sz idx = (sz)py * bw + px;
				if (z <= t.depth[idx]) continue;
				float u;
				float v;
				if (uvs)
				{
					u = w0 * ua + w1 * ub + w2 * uc;
					v = w0 * va + w1 * vb + w2 * vc;
				}
				float[4] tc = tint.at(p, w0, w1, w2);
				char alpha = part_alpha(p, pic, omap, u, v, tc);
				if (alpha_test && alpha < alpha_ref) continue;
				if (p.alpha_blend && !alpha) continue;
				float[3] col;
				if (p.effect)
				{
					if (p.alpha_blend) alpha = (char)((float)alpha * effect_fade(p, facing) + 0.5f);
					if (p.alpha_blend && !alpha) continue;
					col = effect_color(p, textured ? pic : null, u, v);
				}
				else if (textured)
				{
					sz ti = texel(pic, u, v);
					for (int ch = 0; ch < 3; ch++) col[ch] = math::floor(math::min(255.0f, (float)pic.rgba[ti + ch] * light)) / 255.0f;
				}
				else
				{
					for (int ch = 0; ch < 3; ch++) col[ch] = (float)plain[ch] / 255.0f;
				}
				tint.put(p, &col, tc);
				put_pixel(t, idx, z, col, p.alpha_blend ? alpha : 255, p.alpha_blend, p.alpha_add);
			}
		}
	}
}

// ---------------------------------------------------------------- lighting (the large preview)

<*
 Smooth normals (the faces around each vertex, by their area) and tangents
 (along U, with the bitangent's sign) for LIT and PBR drawing. Vertices are
 taken as the file splits them: its hard edges stay hard.
*>
fn void Mesh.compute_shading(&self)
{
	sz n = self.vertex_count();
	self.nrm.clear();
	self.tan.clear();
	if (!n) return;
	bool uvs = self.uv.len() >= n * 2;
	@pool()
	{
		float[] nacc = alloc::new_array(tmem, float, n * 3);
		float[] tacc = alloc::new_array(tmem, float, n * 3);
		float[] bacc = alloc::new_array(tmem, float, n * 3);
		sz count = self.triangle_count();
		for (sz i = 0; i < count; i++)
		{
			uint[3] v = { self.tris[i * 3], self.tris[i * 3 + 1], self.tris[i * 3 + 2] };
			float[3] e1;
			float[3] e2;
			for (int k = 0; k < 3; k++)
			{
				e1[k] = self.pos[(sz)v[1] * 3 + k] - self.pos[(sz)v[0] * 3 + k];
				e2[k] = self.pos[(sz)v[2] * 3 + k] - self.pos[(sz)v[0] * 3 + k];
			}
			float[3] f = cross3(e1, e2);
			float[3] tt;
			float[3] bt;
			bool has_t;
			if (uvs)
			{
				float du1 = self.uv[(sz)v[1] * 2] - self.uv[(sz)v[0] * 2];
				float dv1 = self.uv[(sz)v[1] * 2 + 1] - self.uv[(sz)v[0] * 2 + 1];
				float du2 = self.uv[(sz)v[2] * 2] - self.uv[(sz)v[0] * 2];
				float dv2 = self.uv[(sz)v[2] * 2 + 1] - self.uv[(sz)v[0] * 2 + 1];
				float det = du1 * dv2 - du2 * dv1;
				if (math::abs(det) > 1e-12f)
				{
					for (int k = 0; k < 3; k++)
					{
						tt[k] = (e1[k] * dv2 - e2[k] * dv1) / det;
						bt[k] = (e2[k] * du1 - e1[k] * du2) / det;
					}
					normalize3(tt[..]);
					normalize3(bt[..]);
					has_t = true;
				}
			}
			foreach (vi : v)
			{
				for (int k = 0; k < 3; k++)
				{
					nacc[(sz)vi * 3 + k] += f[k];
					if (has_t)
					{
						tacc[(sz)vi * 3 + k] += tt[k];
						bacc[(sz)vi * 3 + k] += bt[k];
					}
				}
			}
		}
		for (sz i = 0; i < n; i++)
		{
			float[3] nv = { nacc[i * 3], nacc[i * 3 + 1], nacc[i * 3 + 2] };
			if (dot3(nv, nv) <= 1e-30f) nv = { 0, 0, 1 };
			normalize3(nv[..]);
			float[3] tv = { tacc[i * 3], tacc[i * 3 + 1], tacc[i * 3 + 2] };
			float d = dot3(nv, tv);
			for (int k = 0; k < 3; k++) tv[k] -= nv[k] * d;
			if (dot3(tv, tv) <= 1e-12f)
			{
				// no UV direction: any perpendicular
				tv = math::abs(nv[0]) < 0.9f ? cross3(nv, { 1, 0, 0 }) : cross3(nv, { 0, 1, 0 });
			}
			normalize3(tv[..]);
			float[3] bv = { bacc[i * 3], bacc[i * 3 + 1], bacc[i * 3 + 2] };
			float sign = dot3(cross3(nv, tv), bv) < 0 ? -1.0f : 1.0f;
			foreach (x : nv) self.nrm.push(x);
			foreach (x : tv) self.tan.push(x);
			self.tan.push(sign);
		}
	};
}

fn float[3] cross3(float[3] a, float[3] b) @private
	=> { a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };

fn float dot3(float[3] a, float[3] b) @private => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];

<* The picture `index1` (an index in Mesh.images + 1; 0: none) if it has pixels. *>
fn Picture* map_picture(Mesh* m, int index1) @private
{
	if (index1 <= 0 || (sz)index1 > m.images.len()) return null;
	Picture* pic = &m.images[(sz)index1 - 1];
	if (!pic.width || !pic.height || pic.rgba.len < (sz)pic.width * pic.height * 4) return null;
	return pic;
}

<* Where texel (u, v) (repeating; nearest) is in `pic`'s pixels. *>
fn sz texel(Picture* pic, float u, float v) @private @inline
{
	u -= math::floor(u);
	v -= math::floor(v);
	uint tx = math::min((uint)(u * (float)pic.width), pic.width - 1);
	uint ty = math::min((uint)(v * (float)pic.height), pic.height - 1);
	return ((sz)ty * pic.width + tx) * 4;
}

// the lights, in view space (x right, y up, z toward the viewer): they turn with the view
const float[3] KEY_LIGHT @private = { -0.4632f, 0.6176f, 0.6356f };    // upper left, toward the viewer
const float[3] FILL_LIGHT @private = { 0.7140f, -0.3245f, 0.6203f };   // lower right
const float[3] KEY_HALF @private = { -0.2632f, 0.3509f, 0.8987f };     // halfway between the key light and the viewer
const float[3] PBR_KEY_HALF @private = { -0.25610f, 0.34147f, 0.90433f };    // the same, exactly (PBR)
const float[3] PBR_FILL_HALF @private = { 0.39664f, -0.18026f, 0.90010f };   // halfway between the fill light and the viewer

<* The maps a part's lit drawing reads (null: none, or the mesh has no UVs). *>
struct PartMaps @private
{
	Picture* color;
	Picture* normal;
	Picture* rough;
	Picture* metal;
	Picture* opacity;
	Picture* spec;
	Picture* glow;
	Picture* height;
	Picture* cube;
	Picture* env_mask;
	Picture* dark;
	Picture* detail;
	Picture* decal;
	Picture* back;
	Picture* light_mask;
	Picture* tint_mask;
	Picture* palette;
	Picture* reflect;
	Picture* lighting;
	Picture* occlusion;
}

fn PartMaps part_maps(Mesh* m, Part* p) @private
{
	PartMaps s;
	s.cube = map_picture(m, p.map(CUBE));
	if (m.uv.len() < m.vertex_count() * 2) return s;
	s.color = map_picture(m, p.image + 1);
	s.normal = map_picture(m, p.normal_map);
	s.rough = map_picture(m, p.rough_map);
	s.metal = map_picture(m, p.metal_map);
	s.opacity = map_picture(m, p.opacity_map);
	s.spec = map_picture(m, p.map(SPECULAR));
	s.glow = map_picture(m, p.map(GLOW));
	s.height = map_picture(m, p.map(HEIGHT));
	s.env_mask = map_picture(m, p.map(ENV_MASK));
	s.dark = map_picture(m, p.map(DARK));
	s.detail = map_picture(m, p.map(DETAIL));
	s.decal = map_picture(m, p.map(DECAL));
	s.back = map_picture(m, p.map(BACKLIGHT));
	s.light_mask = map_picture(m, p.map(LIGHT_MASK));
	s.tint_mask = map_picture(m, p.map(TINT_MASK));
	s.palette = map_picture(m, p.map(PALETTE));
	s.reflect = map_picture(m, p.map(REFLECT));
	s.lighting = map_picture(m, p.map(LIGHTING));
	s.occlusion = map_picture(m, p.map(OCCLUSION));
	return s;
}

<* A texel of `pic` (repeating; nearest) as 0..1 RGBA. *>
fn float[4] sample(Picture* pic, float u, float v) @private @inline
{
	sz i = texel(pic, u, v);
	return { (float)pic.rgba[i] / 255.0f, (float)pic.rgba[i + 1] / 255.0f, (float)pic.rgba[i + 2] / 255.0f, (float)pic.rgba[i + 3] / 255.0f };
}

<* A texel of `pic` held at its edges (a palette: its rows mustn't wrap round). *>
fn float[3] sample_clamped(Picture* pic, float u, float v) @private @inline
{
	uint tx = (uint)math::clamp(u * (float)pic.width, 0.0f, (float)pic.width - 1);
	uint ty = (uint)math::clamp(v * (float)pic.height, 0.0f, (float)pic.height - 1);
	sz i = ((sz)ty * pic.width + tx) * 4;
	return { (float)pic.rgba[i] / 255.0f, (float)pic.rgba[i + 1] / 255.0f, (float)pic.rgba[i + 2] / 255.0f };
}

<*
 A cube map (six faces +X −X +Y −Y +Z −Z one under another) seen in
 direction `d` (model space, Z up; the faces' Y is up).
*>
fn float[3] sample_cube(Picture* cube, float[3] d) @private
{
	float x = d[0];
	float y = d[2];
	float z = d[1];
	float ax = math::abs(x);
	float ay = math::abs(y);
	float az = math::abs(z);
	uint face;
	float sc;
	float tc;
	float ma;
	if (ax >= ay && ax >= az)
	{
		face = x >= 0 ? 0 : 1;
		sc = x >= 0 ? -z : z;
		tc = -y;
		ma = ax;
	}
	else if (ay >= az)
	{
		face = y >= 0 ? 2 : 3;
		sc = x;
		tc = y >= 0 ? z : -z;
		ma = ay;
	}
	else
	{
		face = z >= 0 ? 4 : 5;
		sc = z >= 0 ? x : -x;
		tc = -y;
		ma = az;
	}
	if (ma <= 0) return { 0.5f, 0.5f, 0.5f };
	uint side = cube.height / 6;
	if (!side) return { 0.5f, 0.5f, 0.5f };
	float u = (sc / ma + 1) * 0.5f;
	float v = (tc / ma + 1) * 0.5f;
	uint tx = math::min((uint)math::max(0.0f, u * (float)cube.width), cube.width - 1);
	uint ty = math::min((uint)math::max(0.0f, v * (float)side), side - 1) + face * side;
	sz i = ((sz)ty * cube.width + tx) * 4;
	return { (float)cube.rgba[i] / 255.0f, (float)cube.rgba[i + 1] / 255.0f, (float)cube.rgba[i + 2] / 255.0f };
}

<* A plain studio around the model (when it reflects one but no cube map was found): a bright sky over a dark floor. *>
fn float[3] studio(float[3] d) @private
{
	float t = math::clamp((d[2] + 0.15f) / 0.6f, 0.0f, 1.0f);
	t = t * t * (3 - 2 * t);
	float[3] floor = { 0.20f, 0.19f, 0.18f };
	float[3] sky = { 0.78f, 0.82f, 0.88f };
	float[3] out;
	for (int ch = 0; ch < 3; ch++) out[ch] = floor[ch] + (sky[ch] - floor[ch]) * t;
	return out;
}

fn float smoothstep(float e0, float e1, float x) @private @inline
{
	float t = math::clamp((x - e0) / (e1 - e0), 0.0f, 1.0f);
	return t * t * (3 - 2 * t);
}

<* Photoshop's overlay (Skyrim's face tints). *>
fn float overlay(float base, float blend) @private @inline
	=> base < 0.5f ? 2 * base * blend : 1 - 2 * (1 - blend) * (1 - base);

<* Draws a part with smooth normals, its maps and the lights (render_rect with LIT or PBR). *>
fn void draw_lit(Mesh* m, Target* t, Part* p) @private
{
	PartMaps maps = part_maps(m, p);
	Picture* pic = maps.color;
	Look lk = p.look.known ? p.look : DEFAULT_LOOK;
	bool pbr = t.pbr || lk.f76_pbr;
	// (a normal map without alpha was given alpha 0 when the older games need it: no highlight then)
	bool spec_on = lk.spec && !(lk.spec_needs_alpha && !maps.normal) && !(lk.smooth_spec && !maps.spec);
	bool needs_uv = m.uv.len() >= m.vertex_count() * 2;
	uint bw = t.bw;
	sz end = math::min((sz)p.first_tri + p.tri_count, m.triangle_count());
	for (sz tri = p.first_tri; tri < end; tri++)
	{
		uint a = m.tris[tri * 3];
		uint bb = m.tris[tri * 3 + 1];
		uint c = m.tris[tri * 3 + 2];
		Tint tint = triangle_tint(m, a, bb, c);
		float ax = t.vx[a];
		float ay = t.vy[a];
		float az = t.vz[a];
		float bx = t.vx[bb];
		float by = t.vy[bb];
		float bz = t.vz[bb];
		float qx = t.vx[c];
		float qy = t.vy[c];
		float qz = t.vz[c];
		// outside this band's rows: nothing to draw (and nothing to set up)
		if (math::max(ay, math::max(by, qy)) < (float)t.row0 || math::min(ay, math::min(by, qy)) >= (float)t.row1) continue;
		float area = (bx - ax) * (qy - ay) - (by - ay) * (qx - ax);
		if (math::abs(area) < 1e-6f) continue;
		int x0 = (int)math::max(0.0f, math::floor(math::min(ax, math::min(bx, qx))));
		int x1 = (int)math::min((float)bw - 1, math::ceil(math::max(ax, math::max(bx, qx))));
		int y0 = (int)math::max((float)t.row0, math::floor(math::min(ay, math::min(by, qy))));
		int y1 = (int)math::min((float)t.row1 - 1, math::ceil(math::max(ay, math::max(by, qy))));
		if (x0 > x1 || y0 > y1) continue;
		float inv = 1.0f / area;
		float ua;
		float va;
		float ub;
		float vb;
		float uc;
		float vc;
		if (needs_uv)
		{
			ua = m.uv[(sz)a * 2];
			va = m.uv[(sz)a * 2 + 1];
			ub = m.uv[(sz)bb * 2];
			vb = m.uv[(sz)bb * 2 + 1];
			uc = m.uv[(sz)c * 2];
			vc = m.uv[(sz)c * 2 + 1];
		}
		float sign = t.tan[(sz)a * 4 + 3];
		for (int py = y0; py <= y1; py++)
		{
			float fy = (float)py + 0.5f;
			for (int px = x0; px <= x1; px++)
			{
				float fx = (float)px + 0.5f;
				float w0 = ((bx - fx) * (qy - fy) - (by - fy) * (qx - fx)) * inv;
				float w1 = ((qx - fx) * (ay - fy) - (qy - fy) * (ax - fx)) * inv;
				float w2 = 1.0f - w0 - w1;
				if (w0 < 0 || w1 < 0 || w2 < 0) continue;
				float z = w0 * az + w1 * bz + w2 * qz;
				sz idx = (sz)py * bw + px;
				if (z <= t.depth[idx]) continue;
				float u;
				float v;
				if (needs_uv)
				{
					u = w0 * ua + w1 * ub + w2 * uc;
					v = w0 * va + w1 * vb + w2 * vc;
				}
				// the surface's normal, facing the viewer (both sides are drawn), and its tangent frame
				float[3] nv;
				float[3] tv;
				for (int k = 0; k < 3; k++)
				{
					nv[k] = w0 * t.nrm[(sz)a * 3 + k] + w1 * t.nrm[(sz)bb * 3 + k] + w2 * t.nrm[(sz)c * 3 + k];
					tv[k] = w0 * t.tan[(sz)a * 4 + k] + w1 * t.tan[(sz)bb * 4 + k] + w2 * t.tan[(sz)c * 4 + k];
				}
				normalize3(nv[..]);
				bool back = nv[2] < 0;
				if (back)
				{
					for (int k = 0; k < 3; k++) nv[k] = -nv[k];
				}
				float d = dot3(nv, tv);
				for (int k = 0; k < 3; k++) tv[k] -= nv[k] * d;
				normalize3(tv[..]);
				float[3] bv = cross3(nv, tv);
				for (int k = 0; k < 3; k++) bv[k] *= sign;
				if (lk.parallax && maps.height)
				{
					// the texture shifted toward the viewer by its height (as NifSkope's Skyrim shader)
					float h = (float)maps.height.rgba[texel(maps.height, u, v)] / 255.0f;
					float[3] e = { tv[2], bv[2], nv[2] };
					normalize3(e[..]);
					u += e[0] * (h * 0.08f - 0.04f);
					v += e[1] * (h * 0.08f - 0.04f);
				}
				float[4] tc = tint.at(p, w0, w1, w2);
				char alpha = part_alpha(p, pic, maps.opacity, u, v, tc);
				if (p.alpha_test && alpha < p.alpha_ref) continue;
				if (p.alpha_blend && !alpha) continue;
				float[3] albedo = t.rgb;
				float[4] base = { 1, 1, 1, 1 };
				if (pic)
				{
					base = sample(pic, u, v);
					albedo = { base[0], base[1], base[2] };
				}
				if (p.effect)
				{
					// unlit: its colour, faded at grazing angles
					tint.put(p, &albedo, tc);
					if (p.alpha_blend) alpha = (char)((float)alpha * effect_fade(p, nv[2]) + 0.5f);
					if (p.alpha_blend && !alpha) continue;
					float[3] ec = effect_color(p, pic, u, v);
					tint.put(p, &ec, tc);
					put_pixel(t, idx, z, ec, p.alpha_blend ? alpha : 255, p.alpha_blend, p.alpha_add);
					continue;
				}
				// Morrowind / Oblivion: the dark, detail and decal textures
				if (maps.dark)
				{
					float[4] k = sample(maps.dark, u, v);
					for (int ch = 0; ch < 3; ch++) albedo[ch] *= k[ch];
				}
				if (maps.detail && !lk.facegen)
				{
					float[4] k = sample(maps.detail, u, v);
					for (int ch = 0; ch < 3; ch++) albedo[ch] = math::min(1.0f, albedo[ch] * k[ch] * 2);
				}
				if (maps.decal)
				{
					float[4] k = sample(maps.decal, u, v);
					for (int ch = 0; ch < 3; ch++) albedo[ch] += (k[ch] - albedo[ch]) * k[3];
				}
				if (lk.palette && maps.palette)
				{
					// greyscale to palette: the colour from the palette, by the texture's green and the vertex red
					albedo = sample_clamped(maps.palette, base[1], lk.palette_scale * tc[0]);
				}
				else
				{
					tint.put(p, &albedo, tc);
				}
				if (lk.facegen)
				{
					// Skyrim faces: the detail and tint masks overlaid (grey when missing), then doubled
					float[4] dm = maps.detail ? sample(maps.detail, u, v) : (float[4]){ 0.25f, 0.25f, 0.25f, 1 };
					float[4] tm = maps.tint_mask ? sample(maps.tint_mask, u, v) : (float[4]){ 0.5f, 0.5f, 0.5f, 1 };
					for (int ch = 0; ch < 3; ch++) albedo[ch] = math::min(1.0f, 2 * overlay(overlay(albedo[ch], dm[ch]), tm[ch]));
				}
				if (lk.tint)
				{
					for (int ch = 0; ch < 3; ch++) albedo[ch] *= lk.tint_color[ch];
				}
				float[4] nm = { 0.5f, 0.5f, 1, 1 };
				if (maps.normal)
				{
					nm = sample(maps.normal, u, v);
					float nx = nm[0] * 2 - 1;
					float ny = nm[1] * 2 - 1;
					if (lk.model_space)
					{
						// model space (Skyrim _msn): red X, blue Y, green Z, turned into the view
						float[3] mn = { nx, nm[2] * 2 - 1, ny };
						for (int row = 0; row < 3; row++) nv[row] = t.rot[row * 3] * mn[0] + t.rot[row * 3 + 1] * mn[1] + t.rot[row * 3 + 2] * mn[2];
						if (back)
						{
							for (int k = 0; k < 3; k++) nv[k] = -nv[k];
						}
					}
					else
					{
						// tangent space (DirectX, as the games' maps: green along +V); blue rebuilt (two-channel maps)
						float nz = math::sqrt(math::max(0.0f, 1.0f - nx * nx - ny * ny));
						for (int k = 0; k < 3; k++) nv[k] = nx * tv[k] + ny * bv[k] + nz * nv[k];
					}
					normalize3(nv[..]);
				}
				// the environment the surface reflects (model space: it stays put while the view turns)
				float[3] env;
				bool has_env = lk.env || (pbr && maps.cube);
				if (has_env)
				{
					float[3] rv;
					for (int k = 0; k < 3; k++) rv[k] = 2 * nv[2] * nv[k];
					rv[2] -= 1;
					float[3] rm;
					for (int k = 0; k < 3; k++) rm[k] = t.rot[k] * rv[0] + t.rot[3 + k] * rv[1] + t.rot[6 + k] * rv[2];
					env = maps.cube ? sample_cube(maps.cube, rm) : studio(rm);
				}
				float[3] col;
				if (pbr)
				{
					col = shade_part_pbr(p, &lk, &maps, nv, albedo, u, v, has_env, env);
				}
				else
				{
					col = shade_part_classic(&lk, &maps, nv, albedo, nm, u, v, spec_on, has_env, env);
				}
				put_pixel(t, idx, z, col, p.alpha_blend ? alpha : 255, p.alpha_blend, p.alpha_add);
			}
		}
	}
}

// a light from behind the model (view space), for the effects that need one: rim light, back light
const float[3] BACK_LIGHT @private = { 0.2433f, 0.4380f, -0.8655f };
const float BACK_POWER @private = 0.6f;

<*
 The older games' look (Morrowind to Fallout 4): ambient and two diffuse
 lights, the highlight of the part's look (its colour, strength and power,
 masked by the specular map or the normal map's alpha), the environment
 (masked), light of its own (the glow map and emissive colour), and
 Skyrim's rim, soft and back light (Fallout 4's back light and subsurface).
*>
fn float[3] shade_part_classic(Look* lk, PartMaps* maps, float[3] n, float[3] albedo, float[4] nm, float u, float v, bool spec_on, bool has_env, float[3] env) @private
{
	float nl = dot3(n, KEY_LIGHT);
	float key = math::max(0.0f, nl);
	float fill = math::max(0.0f, dot3(n, FILL_LIGHT));
	float diffuse = 0.30f + 0.80f * key + 0.25f * fill;
	float[3] out;
	for (int ch = 0; ch < 3; ch++) out[ch] = albedo[ch] * diffuse;
	// the highlight's mask and power
	float mask = 1;
	float smooth = lk.gloss;
	if (maps.spec)
	{
		float[4] s = sample(maps.spec, u, v);
		mask = s[0];
		if (lk.smooth_spec) smooth *= s[1];
	}
	else if (lk.spec_from_normal && maps.normal)
	{
		mask = nm[3];
	}
	if (spec_on && key > 0)
	{
		float power = lk.smooth_spec ? math::pow(2.0f, smooth * 10 + 1) : lk.gloss;
		float h = math::pow(math::max(0.0f, dot3(n, KEY_HALF)), power);
		if (lk.smooth_spec) h *= math::min(4.0f, math::sqrt(power / 40.0f));
		h = math::min(1.0f, 0.28f * lk.spec_strength * mask * h);
		for (int ch = 0; ch < 3; ch++) out[ch] += h * lk.spec_color[ch];
	}
	if (has_env)
	{
		float em = 1;
		if (maps.env_mask)
		{
			em = (float)maps.env_mask.rgba[texel(maps.env_mask, u, v)] / 255.0f;
		}
		else if (lk.spec_from_normal && maps.normal)
		{
			em = nm[3];
		}
		else if (lk.smooth_spec)
		{
			em = maps.spec ? mask : 0;
		}
		float k = lk.env_scale * em * (lk.smooth_spec ? lk.spec_strength : 1) * 0.5f * diffuse;
		for (int ch = 0; ch < 3; ch++) out[ch] += env[ch] * k;
	}
	// light of its own
	float[3] glow;
	if (maps.glow)
	{
		float[4] g = sample(maps.glow, u, v);
		bool tinted = lk.emissive[0] + lk.emissive[1] + lk.emissive[2] > 0.004f;
		for (int ch = 0; ch < 3; ch++) glow[ch] = g[ch] * (tinted ? lk.emissive[ch] : 1);
	}
	else if (lk.emit)
	{
		glow = lk.emissive;
	}
	for (int ch = 0; ch < 3; ch++) out[ch] += lk.glow_add ? glow[ch] : albedo[ch] * glow[ch];
	// light through and around it
	float behind = math::max(0.0f, -dot3(n, BACK_LIGHT));
	if (maps.light_mask && (lk.rim || lk.soft))
	{
		float[4] lm = sample(maps.light_mask, u, v);
		if (lk.rim)
		{
			float r = math::pow(math::max(0.0f, 1 - n[2]), math::max(lk.effect2, 0.01f)) * smoothstep(-0.2f, 1.0f, -BACK_LIGHT[2]) * BACK_POWER;
			for (int ch = 0; ch < 3; ch++) out[ch] += albedo[ch] * lm[ch] * r;
		}
		if (lk.soft)
		{
			float e1 = lk.effect1;
			float wrap = math::max(0.0f, (nl + e1) / (1 + e1)) * smoothstep(1.0f, 0.0f, key) * math::sqrt(math::clamp(e1, 0.0f, 1.0f));
			for (int ch = 0; ch < 3; ch++) out[ch] += albedo[ch] * lm[ch] * wrap;
		}
	}
	if (lk.backlight && maps.back)
	{
		float[4] b = sample(maps.back, u, v);
		for (int ch = 0; ch < 3; ch++) out[ch] += albedo[ch] * b[ch] * behind * BACK_POWER;
	}
	if (lk.backlight_power > 0)
	{
		for (int ch = 0; ch < 3; ch++) out[ch] += albedo[ch] * behind * lk.backlight_power * BACK_POWER;
	}
	if (lk.smooth_spec && lk.effect1 > 0)
	{
		// Fallout 4's subsurface: light wrapped past the edge of the lit side
		float e1 = lk.effect1;
		float wrap = math::max(0.0f, (nl + e1) / (1 + e1)) * smoothstep(1.0f, 0.0f, math::sqrt(key));
		for (int ch = 0; ch < 3; ch++) out[ch] += albedo[ch] * albedo[ch] * wrap * 0.8f;
	}
	return out;
}

<*
 The physically based look: Starfield (roughness, metalness, occlusion and
 emissive maps of its material's first layer) and Fallout 76 (its
 reflectance map, and its lighting map: smoothness, occlusion, emission mask).
*>
fn float[3] shade_part_pbr(Part* p, Look* lk, PartMaps* maps, float[3] n, float[3] albedo, float u, float v, bool has_env, float[3] env) @private
{
	float rough = 0.6f;
	float ao = 1;
	float[3] base;
	float[3] f0;
	float[3] kd;
	float[3] emissive;
	for (int ch = 0; ch < 3; ch++) base[ch] = albedo[ch] * albedo[ch];
	if (lk.f76_pbr)
	{
		float[4] l = maps.lighting ? sample(maps.lighting, u, v) : (float[4]){ 0.25f, 1, 0, 1 };
		rough = 1 - l[0];
		ao = l[1];
		float[4] r = maps.reflect ? sample(maps.reflect, u, v) : (float[4]){ 0.2f, 0.2f, 0.2f, 1 };
		for (int ch = 0; ch < 3; ch++)
		{
			f0[ch] = math::max(r[ch] * r[ch], 0.02f);
			kd[ch] = 1 - f0[ch];
		}
		if (maps.glow || lk.emit)
		{
			float[4] g = maps.glow ? sample(maps.glow, u, v) : (float[4]){ 1, 1, 1, 1 };
			for (int ch = 0; ch < 3; ch++) emissive[ch] = g[ch] * g[ch] * (lk.emit ? lk.emissive[ch] : 1) * l[3];
		}
	}
	else
	{
		if (maps.rough) rough = (float)maps.rough.rgba[texel(maps.rough, u, v)] / 255.0f;
		float metal = maps.metal ? (float)maps.metal.rgba[texel(maps.metal, u, v)] / 255.0f : 0.0f;
		if (maps.occlusion) ao = (float)maps.occlusion.rgba[texel(maps.occlusion, u, v)] / 255.0f;
		metal = math::clamp(metal, 0.0f, 1.0f);
		for (int ch = 0; ch < 3; ch++)
		{
			f0[ch] = 0.04f + (base[ch] - 0.04f) * metal;
			kd[ch] = 1 - metal;
		}
		if (lk.sf_emit && maps.glow)
		{
			float[4] g = sample(maps.glow, u, v);
			for (int ch = 0; ch < 3; ch++) emissive[ch] = g[ch] * g[ch] * lk.sf_emissive[ch] * lk.sf_emissive[3];
		}
	}
	float[3] env_linear;
	if (has_env)
	{
		for (int ch = 0; ch < 3; ch++) env_linear[ch] = env[ch] * env[ch];
	}
	return shade_pbr_full(n, base, rough, f0, kd, ao, has_env, env_linear, emissive);
}

<* The older games' look with the preview's plain white highlight (DEFAULT_LOOK). *>
fn float[3] shade_classic(float[3] n, float[3] albedo) @private
{
	Look lk = DEFAULT_LOOK;
	PartMaps maps;
	return shade_part_classic(&lk, &maps, n, albedo, { 0.5f, 0.5f, 1, 1 }, 0, 0, true, false, {});
}

<* Physically based, from a colour (sRGB) and its roughness and metalness. *>
fn float[3] shade_pbr(float[3] n, float[3] srgb, float rough, float metal) @private
{
	metal = math::clamp(metal, 0.0f, 1.0f);
	float[3] base;
	float[3] f0;
	float[3] kd;
	for (int ch = 0; ch < 3; ch++)
	{
		base[ch] = srgb[ch] * srgb[ch];
		f0[ch] = 0.04f + (base[ch] - 0.04f) * metal;
		kd[ch] = 1 - metal;
	}
	return shade_pbr_full(n, base, rough, f0, kd, 1, false, {}, {});
}

<*
 Physically based: GGX highlights, Schlick Fresnel, Smith shadowing, from
 linear colours: `base` the surface's, `f0` its reflectance head on, `kd`
 how much of its colour is diffuse; `ao` darkens the ambient and diffuse
 light; `env` (when `has_env`) is reflected instead of the plain ambient
 highlight; `emissive` is added. Tone mapped back to sRGB.
*>
fn float[3] shade_pbr_full(float[3] n, float[3] base, float rough, float[3] f0, float[3] kd, float ao, bool has_env, float[3] env, float[3] emissive) @private
{
	rough = math::clamp(rough, 0.05f, 1.0f);
	ao = math::clamp(ao, 0.0f, 1.0f);
	float nv = math::max(n[2], 1e-3f);
	float alpha = rough * rough;
	float a2 = alpha * alpha;
	float k = (rough + 1) * (rough + 1) / 8;
	float gv = nv / (nv * (1 - k) + k);
	float[3] out;
	for (int ch = 0; ch < 3; ch++)
	{
		// ambient
		float spec_ambient = has_env ? env[ch] * (0.85f - 0.6f * rough) : 0.30f - 0.18f * rough;
		out[ch] = base[ch] * kd[ch] * 0.22f * ao + f0[ch] * spec_ambient;
	}
	float[3][2] lights = { KEY_LIGHT, FILL_LIGHT };
	float[3][2] halves = { PBR_KEY_HALF, PBR_FILL_HALF };
	float[2] power = { 3.0f, 0.9f };
	for (int li = 0; li < 2; li++)
	{
		float[3] l = lights[li];
		float nl = dot3(n, l);
		if (nl <= 0) continue;
		float[3] h = halves[li];
		float nh = math::max(0.0f, dot3(n, h));
		float vh = math::max(0.0f, h[2]);
		float dd = nh * nh * (a2 - 1) + 1;
		float d = a2 / ((float)math::PI * dd * dd);
		float g = gv * nl / (nl * (1 - k) + k);
		float fw = (1 - vh) * (1 - vh);
		fw = fw * fw * (1 - vh);
		for (int ch = 0; ch < 3; ch++)
		{
			float f = f0[ch] + (1 - f0[ch]) * fw;
			float spec = d * g * f / (4 * nv * nl);
			float diffuse = (1 - f) * kd[ch] * base[ch] / (float)math::PI * ao;
			out[ch] += (diffuse + spec) * nl * power[li];
		}
	}
	for (int ch = 0; ch < 3; ch++)
	{
		float x = out[ch] + emissive[ch];
		x = x * (2.51f * x + 0.03f) / (x * (2.43f * x + 0.59f) + 0.14f);    // ACES (fitted)
		out[ch] = math::sqrt(math::clamp(x, 0.0f, 1.0f));
	}
	return out;
}
