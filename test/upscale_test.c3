module bam_upscale_tests;
import std::math, std::io, std::io::file, std::collections::list, std::time::clock;
import bam::textures, bam::formats::dds, bam::upscale, bam::upscale::gpu;

// ---------------------------------------------------------------- weight files

<* A weight file in memory: TUW1 (all f32) or TUW2 (4-D tensors f16). *>
fn char[] make_tuw(bool typed, Allocator a)
{
	List{char} b;
	b.init(a);
	b.push_all(typed ? "TUW2" : "TUW1");
	push_u32(&b, 2);
	// conv.weight: 2 x 1 x 3 x 3
	push_name(&b, "conv.weight", typed, 1);
	push_u32(&b, 4);
	foreach (d : (uint[4]){ 2, 1, 3, 3 }) push_u32(&b, d);
	for (int i = 0; i < 18; i++)
	{
		float v = (float)(i - 9) * 0.1f + 0.0123f;
		if (typed)
		{
			ushort h = gpu::f32_to_f16(v);
			b.push((char)(h & 0xFF));
			b.push((char)(h >> 8));
		}
		else
		{
			push_u32(&b, bitcast(v, uint));
		}
	}
	// conv.bias: 2, always f32
	push_name(&b, "conv.bias", typed, 0);
	push_u32(&b, 1);
	push_u32(&b, 2);
	push_u32(&b, bitcast(0.5f, uint));
	push_u32(&b, bitcast(-0.25f, uint));
	return b.array_view();
}

fn void push_u32(List{char}* b, uint v)
{
	for (int i = 0; i < 4; i++) b.push((char)(v >> (8 * i)));
}

fn void push_name(List{char}* b, String name, bool typed, char type)
{
	b.push((char)name.len);
	b.push(0);
	b.push_all(name);
	if (typed) b.push(type);
}

fn void weight_files_parse() @test
{
	@pool()
	{
		foreach (typed : (bool[2]){ false, true })
		{
			gpu::WeightFile wf;
			wf.parse(make_tuw(typed, tmem))!!;
			defer wf.free();
			assert(wf.tensors.len() == 2);
			gpu::Tensor* w = wf.get("conv.weight")!!;
			assert(w.ndim == 4 && w.dims[0] == 2 && w.dims[3] == 3 && w.count == 18);
			assert(w.type == (typed ? gpu::TensorType.F16 : gpu::TensorType.F32));
			gpu::Tensor* bias = wf.get("conv.bias")!!;
			assert(bias.type == F32 && wf.value(bias, 0) == 0.5f && wf.value(bias, 1) == -0.25f);
			// the GPU gets the same fp16 bits from either file
			for (int i = 0; i < 18; i++)
			{
				float v = (float)(i - 9) * 0.1f + 0.0123f;
				assert(wf.half(w, i) == gpu::f32_to_f16(v), "%d", i);
				assert(math::abs(wf.value(w, i) - v) < 1e-3f);
			}
			assert(@catch(wf.get("missing")) == gpu::MISSING_TENSOR);
		}
	};
}

fn void damaged_weight_files_are_refused() @test
{
	@pool()
	{
		char[] good = make_tuw(true, tmem);
		gpu::WeightFile wf;
		// every cut short of the whole file is refused, never read past
		for (sz n = 0; n < good.len; n++)
		{
			assert(@catch(wf.parse(good[:n])) == gpu::BAD_WEIGHTS, "cut at %d", n);
			wf.free();
		}
		char[] bad = mem::talloc_array(char, good.len);
		bad[..] = good[..];
		bad[3] = '9';
		assert(@catch(wf.parse(bad)) == gpu::BAD_WEIGHTS, "magic");
		wf.free();
		// a huge dimension does not overflow the size check
		bad[..] = good[..];
		bad[8 + 2 + 11 + 1 + 4] = 0xFF;
		bad[8 + 2 + 11 + 1 + 4 + 3] = 0x7F;
		assert(@catch(wf.parse(bad)) == gpu::BAD_WEIGHTS, "dims");
		wf.free();
	};
}

fn void half_floats_round_to_nearest_even() @test
{
	assert(gpu::f32_to_f16(1.0f) == 0x3C00);
	assert(gpu::f32_to_f16(-2.0f) == 0xC000);
	assert(gpu::f32_to_f16(65504.0f) == 0x7BFF);
	assert(gpu::f32_to_f16(1e9f) == 0x7C00, "overflow: infinity");
	assert(gpu::f32_to_f16(5.9604645e-8f) == 0x0001, "the smallest subnormal");
	assert(gpu::f32_to_f16(1.0f + 1.0f / 2048) == 0x3C00, "a tie goes to even");
	assert(gpu::f32_to_f16(1.0f + 3.0f / 2048) == 0x3C02, "a tie goes to even (up)");
	for (ushort h = 0; h < 0x7C00; h += 7)
	{
		assert(gpu::f32_to_f16(gpu::f16_to_f32(h)) == h, "%x", h);
		assert(gpu::f32_to_f16(gpu::f16_to_f32(h | 0x8000)) == (h | 0x8000));
	}
}

// ---------------------------------------------------------------- tiling

fn void edges_mirror_or_wrap() @test
{
	assert(gpu::edge_index(-1, 10, REFLECT) == 1 && gpu::edge_index(-3, 10, REFLECT) == 3);
	assert(gpu::edge_index(10, 10, REFLECT) == 8 && gpu::edge_index(12, 10, REFLECT) == 6);
	assert(gpu::edge_index(-40, 10, REFLECT) >= 0 && gpu::edge_index(-40, 10, REFLECT) < 10, "far outside");
	assert(gpu::edge_index(5, 1, REFLECT) == 0);
	assert(gpu::edge_index(-1, 10, WRAP) == 9 && gpu::edge_index(10, 10, WRAP) == 0 && gpu::edge_index(-21, 10, WRAP) == 9);
}

fn void tiles_cover_the_image_once() @test
{
	@pool()
	{
		gpu::TilePlan p = gpu::plan_tiles(1000, 300, 512, tmem);
		assert(p.core_w == 512 && p.core_h == 320, "small sides round up to 32");
		assert(p.tw == 512 + 32 && p.th == 320 + 32, "16 pixels of context on each side");
		assert(p.jobs.len() == 2);
		gpu::TilePlan small = gpu::plan_tiles(20, 8, 512, tmem);
		assert(small.jobs.len() == 1 && small.core_w == 32 && small.tw == 64);
		uint[] covered = mem::talloc_array(uint, 200 * 130);
		covered[..] = 0;
		gpu::TilePlan q = gpu::plan_tiles(200, 130, 64, tmem);
		foreach (j : q.jobs)
		{
			for (uint y = j.y0; y < j.y0 + j.ch; y++) for (uint x = j.x0; x < j.x0 + j.cw; x++) covered[y * 200 + x]++;
		}
		foreach (c : covered) assert(c == 1);
	};
}

<*
 A stand-in for a network: each output pixel 4 x 4 copies of a 5 x 5 box
 blur of the input (zero outside the tile, as the GPU's padding). It sees
 2 pixels around itself, less than the overlap, so tiles must join into
 exactly what one pass over the mirrored whole image gives: no seams.
*>
fn void fake_network(float* tile, uint tw, uint th, float* out)
{
	for (uint y = 0; y < th; y++)
	{
		for (uint x = 0; x < tw; x++)
		{
			float[3] acc;
			for (int dy = -2; dy <= 2; dy++)
			{
				for (int dx = -2; dx <= 2; dx++)
				{
					int sx = (int)x + dx;
					int sy = (int)y + dy;
					if (sx < 0 || sy < 0 || sx >= (int)tw || sy >= (int)th) continue;
					for (int c = 0; c < 3; c++) acc[c] += tile[((sz)sy * tw + sx) * 3 + c];
				}
			}
			for (uint oy = 0; oy < 4; oy++)
			{
				for (uint ox = 0; ox < 4; ox++)
				{
					for (int c = 0; c < 3; c++) out[(((sz)y * 4 + oy) * tw * 4 + (sz)x * 4 + ox) * 3 + c] = acc[c] / 25;
				}
			}
		}
	}
}

fn void tiles_join_without_seams() @test
{
	@pool()
	{
		uint w = 150;
		uint h = 97;
		float[] src = mem::talloc_array(float, (sz)w * h * 3);
		foreach (i, &v : src) *v = (float)((i * 7919) % 255) / 255;
		// tiled
		float[] tiled = mem::talloc_array(float, (sz)w * h * 48);
		gpu::TilePlan p = gpu::plan_tiles(w, h, 64, tmem);
		float[] tile = mem::talloc_array(float, (sz)p.tw * p.th * 3);
		float[] out = mem::talloc_array(float, (sz)p.tw * p.th * 48);
		foreach (&j : p.jobs)
		{
			gpu::fill_tile(src, w, h, &p, j, tile.ptr, REFLECT);
			fake_network(tile.ptr, p.tw, p.th, out.ptr);
			gpu::gather_tile(out.ptr, &p, j, tiled, w, 4);
		}
		// one pass over the whole image, mirrored the same way
		uint pw = w + 32;
		uint ph = h + 32;
		float[] whole = mem::talloc_array(float, (sz)pw * ph * 3);
		for (uint y = 0; y < ph; y++)
		{
			for (uint x = 0; x < pw; x++)
			{
				int sx = gpu::edge_index((int)x - 16, (int)w, REFLECT);
				int sy = gpu::edge_index((int)y - 16, (int)h, REFLECT);
				for (int c = 0; c < 3; c++) whole[((sz)y * pw + x) * 3 + c] = src[((sz)sy * w + sx) * 3 + c];
			}
		}
		float[] ref = mem::talloc_array(float, (sz)pw * ph * 48);
		fake_network(whole.ptr, pw, ph, ref.ptr);
		for (uint y = 0; y < h * 4; y++)
		{
			for (uint x = 0; x < w * 4; x++)
			{
				for (int c = 0; c < 3; c++)
				{
					float a = tiled[((sz)y * w * 4 + x) * 3 + c];
					float b = ref[((sz)(y + 64) * pw * 4 + x + 64) * 3 + c];
					assert(math::abs(a - b) < 1e-5f, "(%d, %d): %f vs %f", x, y, a, b);
				}
			}
		}
	};
}

// ---------------------------------------------------------------- alpha, grey and normal maps

fn void normal_maps_come_out_unit_length() @test
{
	@pool()
	{
		// a vector the network left too long, one pointing into the surface, and a zero one
		float[] rgb = { 1.0f, 1.0f, 1.0f,  0.5f, 0.5f, 0.1f,  0.5f, 0.5f, 0.5f };
		float[] alpha = { 0.2f, 0.2f, 0.2f,  1.2f, 1.2f, 1.2f,  -0.1f, -0.1f, -0.1f };
		Image n = upscale::compose(rgb, 3, 1, alpha, 3, true, true, tmem);
		for (int i = 0; i < 3; i++)
		{
			float x = n.px[i * 4] / 127.5f - 1;
			float y = n.px[i * 4 + 1] / 127.5f - 1;
			float z = n.px[i * 4 + 2] / 127.5f - 1;
			assert(math::abs(math::sqrt(x * x + y * y + z * z) - 1) < 0.02f, "pixel %d", i);
			assert(z >= -0.01f, "tangent-space Z stays out of the surface");
		}
		assert(n.px[3] == 51 && n.px[7] == 255 && n.px[11] == 0, "alpha clamped");
		assert(n.px[10] == 255 && n.px[8] == 128, "a zero vector points straight out");
		// model-space normals keep their Z sign
		Image m = upscale::compose(rgb[3:3], 1, 1, {}, 3, true, false, tmem);
		assert(m.px[2] < 10, "model-space Z points away: %d", m.px[2]);
		assert(m.px[3] == 255, "no alpha: opaque");
		// a colour map is not touched
		Image c = upscale::compose(rgb[3:3], 1, 1, {}, 3, false, true, tmem);
		assert(c.px[0] == 128 && c.px[2] == 26);
	};
}

<* The 2x output: the network's 4x halved with Lanczos3 in float. Flat stays flat, a ramp stays a ramp. *>
fn void halving_keeps_flat_areas_and_ramps() @test
{
	uint w = 24;
	uint h = 8;
	float[] src = mem::new_array(float, (sz)w * h * 3);
	defer free(src.ptr);
	for (uint y = 0; y < h; y++)
	{
		for (uint x = 0; x < w; x++)
		{
			sz i = ((sz)y * w + x) * 3;
			src[i] = 0.25f;                   // flat
			src[i + 1] = (x + 0.5f) / w;      // ramp across
			src[i + 2] = (y + 0.5f) / h;      // ramp down
		}
	}
	float[] dst = upscale::resize_float(src, w, h, 3, w / 2, h / 2);
	defer free(dst.ptr);
	for (uint y = 0; y < h / 2; y++)
	{
		for (uint x = 0; x < w / 2; x++)
		{
			sz i = ((sz)y * (w / 2) + x) * 3;
			assert(math::abs(dst[i] - 0.25f) < 1e-5f, "flat area changed at %d,%d: %f", x, y, dst[i]);
			// away from the clamped edges a ramp is reproduced exactly
			if (x >= 2 && x < w / 2 - 2) assert(math::abs(dst[i + 1] - (x + 0.5f) / (float)(w / 2)) < 1e-3f, "ramp at %d: %f", x, dst[i + 1]);
			if (y >= 2 && y < h / 2 - 2) assert(math::abs(dst[i + 2] - (y + 0.5f) / (float)(h / 2)) < 1e-3f, "ramp at row %d: %f", y, dst[i + 2]);
		}
	}
}

fn void grey_maps_and_channels() @test
{
	@pool()
	{
		Image img = textures::image_new(2, 1, tmem);
		img.px[..] = (char[8]){ 10, 10, 10, 200,  77, 77, 77, 255 }[..];
		assert(upscale::is_grey(&img));
		img.px[1] = 11;
		assert(!upscale::is_grey(&img));
		float[] g = mem::talloc_array(float, 6);
		upscale::channel_to_grey_rgb(&img, 3, g);
		assert(math::abs(g[0] - 200.0f / 255) < 1e-6f && g[1] == g[0] && g[2] == g[0] && g[3] == 1.0f, "alpha as a grey picture");
		float[] rgb = { 0.1f, 0.2f, 0.3f };
		upscale::make_grey(rgb);
		assert(math::abs(rgb[0] - 0.2f) < 1e-6f && rgb[0] == rgb[1] && rgb[1] == rgb[2]);
		float[] dst = mem::talloc_array(float, 3);
		dst[..] = 0;
		upscale::grey_into_channel(dst, (float[]){ 0.3f, 0.6f, 0.9f }, 1);
		assert(math::abs(dst[1] - 0.6f) < 1e-6f && dst[0] == 0 && dst[2] == 0, "one channel from the mean of a grey pass");
	};
}

fn void each_kind_has_its_method() @test
{
	assert(textures::ai_method(DIFFUSE) == RGB && textures::ai_method(AUTO) == RGB && textures::ai_method(NORMAL) == RGB);
	assert(textures::ai_method(ROUGHNESS) == CHANNELS && textures::ai_method(ENVIRONMENT_MASK) == CHANNELS);
	assert(textures::ai_method(FLOW) == LANCZOS, "flow vectors are not bent by the AI");
	AiUpscale ai;
	assert(ai.factor() == 2, "2x unless 4x is picked");
	ai.scale = 4;
	assert(ai.factor() == 4);
}

<* Flow maps are only resized, so the whole processing path runs without a GPU. *>
fn void process_upscales_flow_maps_without_the_ai() @test
{
	@pool()
	{
		DdsInfo info = { .width = 32, .height = 16, .mips = 1, .dxgi = dds::DXGI_B8G8R8A8_UNORM };
		char[] file = mem::talloc_array(char, dds::LEGACY_HEADER + 32 * 16 * 4);
		uint h = dds::build(&info, file);
		for (sz i = h; i < file.len; i += 4) file[i:4] = (char[4]){ (char)(i % 251), 128, 90, 255 }[..];
		TextureSettings s = textures::defaults_for(SKYRIM_SE);
		s.ai = { .on = true, .scale = 4 };
		s.downscale = 2;
		Processed r = textures::process("textures\\water\\river_flow.dds", file, &s, mem)!!;
		defer free(r.data.ptr);
		assert(r.outcome == CONVERTED);
		DdsInfo out = dds::parse(r.data)!!;
		assert(out.width == 128 && out.height == 64, "4x, and no downscale with the AI on: %d × %d", out.width, out.height);
		assert(out.mips == textures::full_mip_count(128, 64));
		assert(r.data.len == out.header_size + dds::surface_size(&out));
		// too large for a game: kept out with a readable reason
		DdsInfo big = { .width = 8192, .height = 4, .mips = 1, .dxgi = dds::DXGI_BC1_UNORM };
		char[] bigfile = mem::talloc_array(char, dds::LEGACY_HEADER + 8192 / 4 * 8);
		dds::build(&big, bigfile);
		assert(@catch(textures::process("textures\\water\\big_flow.dds", bigfile, &s, mem)) == upscale::TOO_LARGE);
	};
}

// ---------------------------------------------------------------- the GPU against a CPU reference

<* SRVGGNetCompact on the CPU in f32 (TextureUp's scripts/reference.py), on a tile with zero padding. *>
fn float[] compact_reference(gpu::WeightFile* wf, float[] tile, uint w, uint h)
{
	float[] x = mem::talloc_array(float, (sz)w * h * 64);
	float[] y = mem::talloc_array(float, (sz)w * h * 64);
	uint cin = 3;
	x[:tile.len] = tile[..];
	// x holds `cin` channels a pixel
	for (int layer = 0; layer < 34; layer++)
	{
		@pool()
		{
			gpu::Tensor* wt = wf.get(string::tformat("body.%d.weight", layer * 2))!!;
			gpu::Tensor* bt = wf.get(string::tformat("body.%d.bias", layer * 2))!!;
			uint cout = wt.dims[0];
			float[] wts = mem::talloc_array(float, 9 * (sz)cin * cout);   // [tap][ci][co]
			for (uint co = 0; co < cout; co++) for (uint ci = 0; ci < cin; ci++) for (uint t = 0; t < 9; t++)
			{
				wts[((sz)t * cin + ci) * cout + co] = gpu::f16_to_f32(wf.half(wt, ((sz)co * cin + ci) * 9 + t));
			}
			float[64] slope;
			if (layer < 33)
			{
				gpu::Tensor* at = wf.get(string::tformat("body.%d.weight", layer * 2 + 1))!!;
				for (uint co = 0; co < cout; co++) slope[co] = wf.value(at, co);
			}
			for (uint py = 0; py < h; py++)
			{
				for (uint px = 0; px < w; px++)
				{
					float[64] acc;
					for (uint co = 0; co < cout; co++) acc[co] = wf.value(bt, co);
					for (uint t = 0; t < 9; t++)
					{
						int sx = (int)px + (int)(t % 3) - 1;
						int sy = (int)py + (int)(t / 3) - 1;
						if (sx < 0 || sy < 0 || sx >= (int)w || sy >= (int)h) continue;
						float* in = &x[((sz)sy * w + sx) * cin];
						float* wrow = &wts[(sz)t * cin * cout];
						for (uint ci = 0; ci < cin; ci++)
						{
							float v = in[ci];
							float* wr = wrow + (sz)ci * cout;
							for (uint co = 0; co < cout; co++) acc[co] += v * wr[co];
						}
					}
					float* o = &y[((sz)py * w + px) * cout];
					for (uint co = 0; co < cout; co++) o[co] = layer < 33 && acc[co] < 0 ? acc[co] * slope[co] : acc[co];
				}
			}
			cin = cout;
		};
		float[] t = x;
		x = y;
		y = t;
	}
	// pixel shuffle (channel c * 16 + i * 4 + j -> (y * 4 + i, x * 4 + j, c)) plus the nearest upscaled input
	float[] out = mem::talloc_array(float, (sz)w * h * 48);
	for (uint py = 0; py < h * 4; py++)
	{
		for (uint px = 0; px < w * 4; px++)
		{
			uint sub = (py % 4) * 4 + px % 4;
			sz s = ((sz)(py / 4) * w + px / 4);
			for (uint c = 0; c < 3; c++) out[((sz)py * w * 4 + px) * 3 + c] = x[s * 48 + (sz)c * 16 + sub] + tile[s * 3 + c];
		}
	}
	return out;
}

fn void gpu_matches_the_cpu_reference() @test
{
	String weights = "models/realesr-general-x4v3.tuw";
	if (!file::is_file(weights))
	{
		io::printn("  (skipped: no models/realesr-general-x4v3.tuw)");
		return;
	}
	gpu::Probe probe = gpu::probe();
	if (probe.error)
	{
		io::printfn("  (skipped: no GPU for the AI upscale: %s)", probe.error);
		return;
	}
	@pool()
	{
		gpu::WeightFile wf;
		wf.load(weights)!!;
		defer wf.free();
		gpu::Context ctx;
		ctx.init()!!;
		defer ctx.free();
		gpu::Network net;
		net.init(&ctx, &wf, COMPACT)!!;
		defer net.free();
		uint w = 24;
		uint h = 20;
		float[] src = mem::talloc_array(float, (sz)w * h * 3);
		for (uint y = 0; y < h; y++) for (uint x = 0; x < w; x++)
		{
			sz i = ((sz)y * w + x) * 3;
			src[i] = 0.5f + 0.4f * math::sin((float)x * 0.37f + (float)y * 0.11f);
			src[i + 1] = 0.5f + 0.4f * math::cos((float)y * 0.23f);
			src[i + 2] = (float)((x / 7 + y / 5) % 2) * 0.8f + 0.1f;
		}
		float[] got = mem::talloc_array(float, (sz)w * h * 48);
		net.upscale(src, w, h, got, 512, REFLECT)!!;
		// the reference on the same mirrored tile the engine builds
		gpu::TilePlan p = gpu::plan_tiles(w, h, 512, tmem);
		float[] tile = mem::talloc_array(float, (sz)p.tw * p.th * 3);
		gpu::fill_tile(src, w, h, &p, &p.jobs[0], tile.ptr, REFLECT);
		float[] ref = compact_reference(&wf, tile, p.tw, p.th);
		double sum;
		float worst;
		for (uint y = 0; y < h * 4; y++)
		{
			for (uint x = 0; x < w * 4; x++)
			{
				for (uint c = 0; c < 3; c++)
				{
					float a = got[((sz)y * w * 4 + x) * 3 + c];
					float b = ref[((sz)(y + 64) * p.tw * 4 + x + 64) * 3 + c];
					float d = math::abs(a - b);
					sum += d;
					if (d > worst) worst = d;
				}
			}
		}
		double mean = sum / ((double)w * h * 48);
		io::eprintfn("  %s: GPU vs CPU reference, mean %.5f, max %.4f", ctx.name(), mean, worst);
		// the GPU keeps activations in fp16
		assert(mean < 0.002 && worst < 0.02, "mean %f max %f", mean, worst);
	};
}
