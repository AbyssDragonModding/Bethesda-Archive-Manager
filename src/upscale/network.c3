<*
 Real-ESRGAN networks on the GPU, ported from TextureUp:
   COMPACT : SRVGGNetCompact (realesr-general-x4v3), 34 convs + PReLU + pixel shuffle.
   RRDB    : RRDBNet (RealESRGAN_x4plus), 23 residual-in-residual dense blocks.
 Both scale by 4. The image is processed in tiles with an overlap (tiling.c3);
 one command buffer per tile slot is recorded once and resubmitted for
 every tile, two slots in flight so the CPU fills one while the GPU runs
 the other.
*>
module bam::upscale::gpu;
import vulkan;
import std::core::mem, std::core::string, std::collections::list;
import bam::core::threading;

faultdef CANCELLED;

enum ModelKind : char
{
	COMPACT,
	RRDB,
}

const uint ROW_BLOCK = 32;     // conv kernels process 32 pixel row segments (MT = 2)
const uint SG_PER_WG = 4;
const uint NET_SCALE = 4;

// ---- Network

const uint ACT_NONE = 0;
const uint ACT_LRELU = 1;
const uint ACT_PRELU = 2;

struct ConvParams
{
	ulong w_off;
	ulong b_off;
	ulong a_off;
	uint cin;      // padded to 16
	uint cout;     // padded to 16
	uint act;
}

struct ConvPush
{
	ulong src, wts, bias, alpha, dst, res1, res2;
	uint w, h, cin, in_stride, cout, out_stride, out_offset, res1_stride, res2_stride;
	float s1, s2;
	uint act, flags;
}

struct PackPush
{
	ulong src, dst;
	uint w, h, stride;
}

struct UpPush
{
	ulong src, dst;
	uint w, h, c;
}

struct UnpackPush
{
	ulong t, base, dst;
	uint w, h, scale, stride, mode;
}

struct Act
{
	GpuBuffer* buf;
	uint stride;
}

struct Network
{
	Context* ctx;
	ModelKind kind;
	uint scale;
	bool f16_acc;
	GpuBuffer weights;
	List{ConvParams} convs;
	vk::VkPipeline[5] conv_pipes;   // indexed by output tiles NT (1..4)
	vk::VkPipeline pack_pipe;
	vk::VkPipeline up_pipe;
	vk::VkPipeline unpack_pipe;
	TileSession session;
}

// compiled by scripts/build_shaders.ps1 from shaders/ (glslc, Vulkan SDK)
const char[] SPV_CONV_F32 = $embed("../../resources/shaders/conv3x3_f32.spv");
const char[] SPV_CONV_F16 = $embed("../../resources/shaders/conv3x3_f16.spv");
const char[] SPV_PACK = $embed("../../resources/shaders/pack.spv");
const char[] SPV_UP = $embed("../../resources/shaders/upsample2x.spv");
const char[] SPV_UNPACK = $embed("../../resources/shaders/unpack.spv");

fn uint pad16(uint v) @private => (v + 15) & ~15u;

<* Appends a conv layer (weights [cout][cin][3][3]) re-laid out as fp16 [tap][cin16][cout16]. *>
fn void? add_conv(List{char}* blob, List{ConvParams}* convs, WeightFile* wf, String prefix, uint act, String prelu_name = "") @private
{
	Tensor* w = wf.get(string::tformat("%s.weight", prefix))!;
	Tensor* b = wf.get(string::tformat("%s.bias", prefix))!;
	if (w.ndim != 4 || w.dims[2] != 3 || w.dims[3] != 3) return BAD_WEIGHTS~;
	uint cout = w.dims[0];
	uint cin = w.dims[1];
	if (cout > 64 || cin > 192 || b.count < cout) return BAD_WEIGHTS~;
	ConvParams p = { .cin = pad16(cin), .cout = pad16(cout), .act = act };

	align_blob(blob);
	p.w_off = (ulong)blob.len();
	sz wcount = 9 * (sz)p.cin * p.cout;
	for (sz i = 0; i < wcount * 2; i++) blob.push(0);
	ushort* wd = (ushort*)&(*blob)[(sz)p.w_off];
	for (uint co = 0; co < cout; co++)
	{
		for (uint ci = 0; ci < cin; ci++)
		{
			for (uint tap = 0; tap < 9; tap++)
			{
				wd[((sz)tap * p.cin + ci) * p.cout + co] = wf.half(w, ((sz)co * cin + ci) * 9 + tap);
			}
		}
	}
	p.b_off = (ulong)push_floats(blob, wf, b, p.cout);
	if (prelu_name.len)
	{
		Tensor* a = wf.get(prelu_name)!;
		p.a_off = (ulong)push_floats(blob, wf, a, p.cout);
	}
	else
	{
		p.a_off = p.b_off;
	}
	convs.push(p);
}

fn void align_blob(List{char}* blob) @private
{
	while (blob.len() % 256) blob.push(0);
}

fn sz push_floats(List{char}* blob, WeightFile* wf, Tensor* t, uint padded) @private
{
	align_blob(blob);
	sz off = (sz)blob.len();
	for (uint i = 0; i < padded; i++)
	{
		float v = i < t.count ? wf.value(t, i) : 0.0f;
		char[4] bytes = bitcast(v, char[4]);
		foreach (c : bytes) blob.push(c);
	}
	return off;
}

<* The conv layers of a network, in the order TileSession.init records them. *>
fn void? build_layers(WeightFile* wf, ModelKind kind, List{char}* blob, List{ConvParams}* convs)
{
	@pool()
	{
		switch (kind)
		{
			case COMPACT:
				// body.0 conv, body.1 prelu, ..., body.64 conv, body.65 prelu, body.66 conv
				for (uint i = 0; i < 33; i++)
				{
					add_conv(blob, convs, wf, string::tformat("body.%d", i * 2), ACT_PRELU, string::tformat("body.%d.weight", i * 2 + 1))!;
				}
				add_conv(blob, convs, wf, "body.66", ACT_NONE)!;
				// the pixel shuffle reads 48 channels: 3 colours x 4 x 4
				if ((*convs)[33].cout != 48) return BAD_WEIGHTS~;
			case RRDB:
				add_conv(blob, convs, wf, "conv_first", ACT_NONE)!;
				for (uint b = 0; b < 23; b++)
				{
					for (uint r = 1; r <= 3; r++)
					{
						for (uint c = 1; c <= 5; c++)
						{
							add_conv(blob, convs, wf, string::tformat("body.%d.rdb%d.conv%d", b, r, c), c < 5 ? ACT_LRELU : ACT_NONE)!;
						}
					}
				}
				add_conv(blob, convs, wf, "conv_body", ACT_NONE)!;
				add_conv(blob, convs, wf, "conv_up1", ACT_LRELU)!;
				add_conv(blob, convs, wf, "conv_up2", ACT_LRELU)!;
				add_conv(blob, convs, wf, "conv_hr", ACT_LRELU)!;
				add_conv(blob, convs, wf, "conv_last", ACT_NONE)!;
		}
	};
}

fn void? Network.init(&self, Context* ctx, WeightFile* wf, ModelKind kind, bool fast_accumulate = false)
{
	*self = { .ctx = ctx, .kind = kind, .scale = NET_SCALE };
	self.f16_acc = ctx.f16_accumulate && (fast_accumulate || !ctx.f32_accumulate);

	List{char} blob;
	blob.init(mem, 1 << 20);
	defer blob.free();
	self.convs.init(mem);
	if (catch err = build_layers(wf, kind, &blob, &self.convs))
	{
		self.convs.free();
		*self = {};
		return err~;
	}

	self.weights = ctx.create_buffer((sz)blob.len(), DEVICE)!;
	ctx.upload(&self.weights, blob.array_view())!;

	char[] conv_spv = self.f16_acc ? SPV_CONV_F16 : SPV_CONV_F32;
	for (uint nt = 1; nt <= 4; nt++)
	{
		uint[5] spec = { ctx.subgroup_size, nt, SG_PER_WG, ROW_BLOCK / 16, SG_PER_WG * ctx.subgroup_size };
		self.conv_pipes[nt] = ctx.create_pipeline(conv_spv, &spec)!;
	}
	self.pack_pipe = ctx.create_pipeline(SPV_PACK, {})!;
	self.up_pipe = ctx.create_pipeline(SPV_UP, {})!;
	self.unpack_pipe = ctx.create_pipeline(SPV_UNPACK, {})!;
}

fn void Network.free(&self)
{
	if (!self.ctx) return;
	self.session.free();
	foreach (p : self.conv_pipes) self.ctx.destroy_pipeline(p);
	self.ctx.destroy_pipeline(self.pack_pipe);
	self.ctx.destroy_pipeline(self.up_pipe);
	self.ctx.destroy_pipeline(self.unpack_pipe);
	self.ctx.destroy_buffer(&self.weights);
	self.convs.free();
	*self = {};
}

// ---- Tile session: activation buffers + recorded command buffers for one tile size

const uint SLOTS = 2;

struct TileSession
{
	Network* net;
	uint tw;     // input tile width (core + overlap, multiple of ROW_BLOCK)
	uint th;
	GpuBuffer[12] bufs;
	sz buf_count;
	GpuBuffer[SLOTS] host_in;
	GpuBuffer[SLOTS] host_out;
	GpuBuffer dev_in;    // device copy of the input tile (float RGB)
	GpuBuffer dev_out;   // device side result (float RGB), copied to host_out by DMA
	vk::VkCommandBuffer[SLOTS] cmd;
	vk::VkFence[SLOTS] fence;
}

fn void TileSession.free(&self)
{
	if (!self.net) return;
	Context* ctx = self.net.ctx;
	api.deviceWaitIdle(ctx.device);
	for (sz i = 0; i < self.buf_count; i++) ctx.destroy_buffer(&self.bufs[i]);
	ctx.destroy_buffer(&self.dev_in);
	ctx.destroy_buffer(&self.dev_out);
	for (uint s = 0; s < SLOTS; s++)
	{
		ctx.destroy_buffer(&self.host_in[s]);
		ctx.destroy_buffer(&self.host_out[s]);
		ctx.destroy_fence(self.fence[s]);
		// command buffers are freed with the pool
	}
	*self = {};
}

fn sz tensor_bytes(uint w, uint h, uint c) @private => (sz)(w + 2) * (sz)(h + 2) * (sz)c * 2;

fn GpuBuffer*? TileSession.new_buf(&self, sz size)
{
	GpuBuffer* b = &self.bufs[self.buf_count++];
	*b = self.net.ctx.create_buffer(size, DEVICE)!;
	return b;
}

fn void? TileSession.init(&self, Network* net, uint tw, uint th)
{
	*self = { .net = net, .tw = tw, .th = th };
	Context* ctx = net.ctx;
	uint s = net.scale;
	for (uint i = 0; i < SLOTS; i++)
	{
		self.host_in[i] = ctx.create_buffer((sz)tw * th * 3 * 4, HOST_UPLOAD)!;
		self.host_out[i] = ctx.create_buffer((sz)tw * th * s * s * 3 * 4, HOST_READBACK)!;
		self.cmd[i] = ctx.alloc_command_buffer()!;
		self.fence[i] = ctx.create_fence()!;
	}
	self.dev_in = ctx.create_buffer((sz)tw * th * 3 * 4, DEVICE)!;
	self.dev_out = ctx.create_buffer((sz)tw * th * s * s * 3 * 4, DEVICE)!;
	switch (net.kind)
	{
		case COMPACT:
			GpuBuffer* in16 = self.new_buf(tensor_bytes(tw, th, 16))!;
			GpuBuffer* a = self.new_buf(tensor_bytes(tw, th, 64))!;
			GpuBuffer* b = self.new_buf(tensor_bytes(tw, th, 64))!;
			GpuBuffer* o = self.new_buf(tensor_bytes(tw, th, 48))!;
			ctx.zero({ in16, a, b, o })!;
			for (uint slot = 0; slot < SLOTS; slot++)
			{
				vk::VkCommandBuffer cb = self.cmd[slot];
				ctx.begin(cb)!;
				ctx.barrier(cb);
				self.pack(cb, slot, in16);
				Act cur = { in16, 16 };
				Act[2] pingpong = { { a, 64 }, { b, 64 } };
				for (sz i = 0; i < 33; i++)
				{
					Act dst = pingpong[i % 2];
					self.conv(cb, &net.convs[(sz)i], cur, dst, 0, tw, th);
					cur = dst;
				}
				self.conv(cb, &net.convs[33], cur, { o, 48 }, 0, tw, th);
				self.unpack(cb, slot, o, 48, 1);
				ctx.end(cb)!;
			}
		case RRDB:
			GpuBuffer* in16 = self.new_buf(tensor_bytes(tw, th, 16))!;
			GpuBuffer* feat = self.new_buf(tensor_bytes(tw, th, 64))!;
			GpuBuffer* cx = self.new_buf(tensor_bytes(tw, th, 192))!;
			GpuBuffer* cb_ = self.new_buf(tensor_bytes(tw, th, 192))!;
			GpuBuffer* cc = self.new_buf(tensor_bytes(tw, th, 192))!;
			GpuBuffer* u1 = self.new_buf(tensor_bytes(tw * 2, th * 2, 64))!;
			GpuBuffer* u1b = self.new_buf(tensor_bytes(tw * 2, th * 2, 64))!;
			GpuBuffer* u2 = self.new_buf(tensor_bytes(tw * 4, th * 4, 64))!;
			GpuBuffer* u2b = self.new_buf(tensor_bytes(tw * 4, th * 4, 64))!;
			GpuBuffer* out = self.new_buf(tensor_bytes(tw * 4, th * 4, 16))!;
			ctx.zero({ in16, feat, cx, cb_, cc, u1, u1b, u2, u2b, out })!;
			for (uint slot = 0; slot < SLOTS; slot++)
			{
				vk::VkCommandBuffer cb = self.cmd[slot];
				ctx.begin(cb)!;
				ctx.barrier(cb);
				self.pack(cb, slot, in16);
				sz ci = 0;
				ConvParams* first = &net.convs[ci++];
				self.conv(cb, first, { in16, 16 }, { feat, 64 }, 0, tw, th);
				self.conv(cb, first, { in16, 16 }, { cx, 192 }, 0, tw, th);
				Act[3] rdb_bufs = { { cx, 192 }, { cb_, 192 }, { cc, 192 } };
				for (uint blk = 0; blk < 23; blk++)
				{
					for (uint r = 0; r < 3; r++)
					{
						Act z = rdb_bufs[r];
						for (uint c = 0; c < 4; c++)
						{
							self.conv(cb, &net.convs[ci++], z, z, 64 + c * 32, tw, th);
						}
						ConvParams* c5 = &net.convs[ci++];
						if (r < 2)
						{
							// x5 * 0.2 + x  -> input of the next dense block
							self.conv(cb, c5, z, rdb_bufs[r + 1], 0, tw, th, z, 0.2f);
						}
						else
						{
							// (x5 * 0.2 + x) * 0.2 + rrdb_input, in place over the block input
							self.conv(cb, c5, z, rdb_bufs[0], 0, tw, th, z, 0.2f, rdb_bufs[0], 0.2f);
						}
					}
				}
				// feat = feat + conv_body(body)
				self.conv(cb, &net.convs[ci++], rdb_bufs[0], { feat, 64 }, 0, tw, th, { feat, 64 }, 1.0f);
				self.upsample(cb, feat, u1, tw, th);
				self.conv(cb, &net.convs[ci++], { u1, 64 }, { u1b, 64 }, 0, tw * 2, th * 2);
				self.upsample(cb, u1b, u2, tw * 2, th * 2);
				self.conv(cb, &net.convs[ci++], { u2, 64 }, { u2b, 64 }, 0, tw * 4, th * 4);
				self.conv(cb, &net.convs[ci++], { u2b, 64 }, { u2, 64 }, 0, tw * 4, th * 4);
				self.conv(cb, &net.convs[ci++], { u2, 64 }, { out, 16 }, 0, tw * 4, th * 4);
				self.unpack(cb, slot, out, 16, 0);
				ctx.end(cb)!;
			}
	}
}

fn void TileSession.pack(&self, vk::VkCommandBuffer cb, uint slot, GpuBuffer* dst)
{
	vk::VkBufferCopy region = { .size = (ulong)self.dev_in.size };
	api.cmdCopyBuffer(cb, self.host_in[slot].buffer, self.dev_in.buffer, 1, &region);
	self.net.ctx.barrier(cb);
	PackPush p = { .src = self.dev_in.addr, .dst = dst.addr, .w = self.tw, .h = self.th, .stride = 16 };
	self.net.ctx.dispatch(cb, self.net.pack_pipe, &p, PackPush::size, (self.tw + 15) / 16, (self.th + 15) / 16);
	self.net.ctx.barrier(cb);
}

fn void TileSession.upsample(&self, vk::VkCommandBuffer cb, GpuBuffer* src, GpuBuffer* dst, uint w, uint h)
{
	UpPush p = { .src = src.addr, .dst = dst.addr, .w = w, .h = h, .c = 64 };
	ulong total = (ulong)w * h * 4 * 64;
	ulong groups = (total + 63) / 64;
	uint gx = groups > 32768 ? 32768 : (uint)groups;
	uint gy = (uint)((groups + gx - 1) / gx);
	self.net.ctx.dispatch(cb, self.net.up_pipe, &p, UpPush::size, gx, gy);
	self.net.ctx.barrier(cb);
}

fn void TileSession.unpack(&self, vk::VkCommandBuffer cb, uint slot, GpuBuffer* t, uint stride, uint mode)
{
	uint s = self.net.scale;
	UnpackPush p = {
		.t = t.addr, .base = self.dev_in.addr, .dst = self.dev_out.addr,
		.w = self.tw, .h = self.th, .scale = s, .stride = stride, .mode = mode,
	};
	self.net.ctx.dispatch(cb, self.net.unpack_pipe, &p, UnpackPush::size, (self.tw * s + 15) / 16, (self.th * s + 15) / 16);
	self.net.ctx.barrier(cb);
	vk::VkBufferCopy region = { .size = (ulong)self.dev_out.size };
	api.cmdCopyBuffer(cb, self.dev_out.buffer, self.host_out[slot].buffer, 1, &region);
	self.net.ctx.barrier(cb);
}

fn void TileSession.conv(&self, vk::VkCommandBuffer cb, ConvParams* cp, Act src, Act dst, uint out_offset, uint w, uint h,
	Act res1 = {}, float s1 = 1.0f, Act res2 = {}, float s2 = 1.0f)
{
	Network* net = self.net;
	ulong base = net.weights.addr;
	ConvPush p = {
		.src = src.buf.addr,
		.wts = base + cp.w_off,
		.bias = base + cp.b_off,
		.alpha = base + cp.a_off,
		.dst = dst.buf.addr,
		.res1 = res1.buf ? res1.buf.addr : 0,
		.res2 = res2.buf ? res2.buf.addr : 0,
		.w = w, .h = h,
		.cin = cp.cin, .in_stride = src.stride,
		.cout = cp.cout, .out_stride = dst.stride, .out_offset = out_offset,
		.res1_stride = res1.stride, .res2_stride = res2.stride,
		.s1 = s1, .s2 = s2,
		.act = cp.act,
		.flags = (res1.buf ? 1u : 0u) | (res2.buf ? 2u : 0u),
	};
	uint segs = h * (w / ROW_BLOCK);
	uint groups = (segs + SG_PER_WG - 1) / SG_PER_WG;
	uint gx = groups > 16384 ? 16384 : groups;
	uint gy = (groups + gx - 1) / gx;
	net.ctx.dispatch(cb, net.conv_pipes[cp.cout / 16], &p, ConvPush::size, gx, gy);
	net.ctx.barrier(cb);
}

// ---- Whole image upscaling

<*
 Upscales a float RGB image (0..1) of w x h into `dst`, (w * 4) x (h * 4).
 `tile` is the core tile size in input pixels (multiple of 32); when the GPU
 runs out of memory for it, smaller tiles are tried down to 64.
*>
fn void? Network.upscale(&self, float[] src, uint w, uint h, float[] dst, uint tile, EdgeMode edge, Batch* cancel = null)
{
	TilePlan plan;
	while (true)
	{
		plan = plan_tiles(w, h, tile, mem);
		if (self.session.net != null && self.session.tw == plan.tw && self.session.th == plan.th) break;
		self.session.free();
		fault err = @catch(self.session.init(self, plan.tw, plan.th));
		if (!err) break;
		self.session.free();
		plan.free();
		if (err != GPU_OUT_OF_MEMORY || tile <= 64) return err~;
		tile /= 2;
	}
	defer plan.free();
	Context* ctx = self.ctx;
	TileSession* ts = &self.session;

	int[SLOTS] slot_job = { -1, -1 };
	sz total = plan.jobs.len();
	for (sz j = 0; j <= total; j++)
	{
		uint slot = (uint)(j % SLOTS);
		// wait for the tile that used this slot and copy its result out
		if (slot_job[slot] >= 0)
		{
			ctx.wait(ts.fence[slot])!;
			gather_tile((float*)ts.host_out[slot].mapped, &plan, &plan.jobs[slot_job[slot]], dst, w, self.scale);
			slot_job[slot] = -1;
		}
		if (j == total)
		{
			uint other = (uint)((j + 1) % SLOTS);
			if (slot_job[other] >= 0)
			{
				ctx.wait(ts.fence[other])!;
				gather_tile((float*)ts.host_out[other].mapped, &plan, &plan.jobs[slot_job[other]], dst, w, self.scale);
				slot_job[other] = -1;
			}
			break;
		}
		if (cancel && cancel.is_cancelled())
		{
			for (uint k = 0; k < SLOTS; k++) if (slot_job[k] >= 0) ctx.wait(ts.fence[k])!;
			return CANCELLED~;
		}
		fill_tile(src, w, h, &plan, &plan.jobs[j], (float*)ts.host_in[slot].mapped, edge);
		ctx.submit(ts.cmd[slot], ts.fence[slot])!;
		slot_job[slot] = (int)j;
	}
}
