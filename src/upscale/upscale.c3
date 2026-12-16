<*
 AI upscaling of textures (ported from TextureUp's upscaler): one decoded
 texture level in, the same texture 2x or 4x larger out, ready for BAM's
 mipmaps and block compression (textures::process).

 All the Vulkan work runs on one GPU thread (the service below), not on
 the task pool: the pool's workers pause when the process passes the 90%
 CPU cap, and the GPU must not wait for that. Workers hand a network pass
 to the GPU thread and wait for it; at most MAX_IN_FLIGHT textures hold
 their large float buffers at once, so a build of hundreds of textures
 doesn't hold hundreds of 4x images in memory while it waits for the GPU.

 Per texture (as TextureUp): the colours go through the network in sRGB
 as stored (no linearisation, as the networks were trained); grey maps
 stay exactly grey; packed masks and data maps go one channel at a time;
 alpha through the network as a grey picture or with Lanczos; normal maps
 are renormalised (tangent-space Z kept pointing out); 2x output is the
 network's 4x brought down with Lanczos 3.
*>
module bam::upscale;
import std::thread, std::atomic, std::math, std::io, std::io::file, std::io::path, std::core::string, std::os::env;
import bam::textures, bam::upscale::gpu, bam::core::threading, bam::diagnostics, bam::platform;

faultdef MODELS_MISSING, TOO_LARGE;

const uint TILE = 512;                 // TextureUp's default core tile
const int MAX_IN_FLIGHT = 2;           // textures holding their float buffers at once
const uint MAX_SIZE = 16384;           // DirectX 11's largest texture side

const String[2] MODEL_FILES = { "realesr-general-x4v3.tuw", "realesrgan-x4plus.tuw" };

fn gpu::ModelKind kind_of(AiModel m) => m == QUALITY ? RRDB : COMPACT;

// ---------------------------------------------------------------- availability

enum Availability : int
{
	UNKNOWN,     // not checked yet (check_async)
	CHECKING,
	READY,
	UNAVAILABLE,
}

<* Whether this PC can run the AI upscale, for the dialog. *>
struct Status
{
	Availability state;
	fault error;          // UNAVAILABLE: why
	String device;        // the GPU (static buffer)
	bool[2] models;       // which model files were found
}

<* A sentence for the dialog: the GPU, or why the AI upscale is off (tmem). *>
fn String Status.describe(&self)
{
	switch (self.state)
	{
		case UNKNOWN:
		case CHECKING:
			return "Checking the graphics card…";
		case READY:
			if (!self.models[0] && !self.models[1]) return "The AI model files are missing: put the models folder from the download next to the app.";
			return string::tformat("Runs on %s.", self.device);
		case UNAVAILABLE:
			return reason(self.error, self.device);
	}
}

fn bool Status.usable(&self) => self.state == READY && (self.models[0] || self.models[1]);

<* Why the AI upscale can't run, in a modder's words (tmem). *>
fn String reason(fault err, String device)
{
	if (env::DARWIN) return "AI upscaling needs an NVIDIA RTX graphics card (on Windows or Linux): it isn't available on a Mac.";
	switch (err)
	{
		case gpu::NO_VULKAN:
			return "Vulkan isn't available. AI upscaling needs an NVIDIA RTX graphics card with a current driver.";
		case gpu::NO_DEVICE:
			return "No graphics card was found. AI upscaling needs an NVIDIA RTX graphics card.";
		case gpu::NO_COOPMAT:
			return device.len
				? string::tformat("%s can't run the AI models: they need tensor cores (an NVIDIA RTX card, RTX 40 or 50 series recommended) and a current driver.", device)
				: "This graphics card can't run the AI models: they need tensor cores (an NVIDIA RTX card) and a current driver.";
		case MODELS_MISSING:
			return "The AI model files are missing: put the models folder from the download next to the app.";
		case TOO_LARGE:
			return "The texture would be larger than 16384 pixels, the most games read.";
		case gpu::GPU_OUT_OF_MEMORY:
			return "The graphics card ran out of memory. Close other programs that use it, or use the Fast model.";
		default:
			return "The graphics card reported an error while upscaling (see the log).";
	}
}

<* Faults that mean the GPU can't upscale at all (the build stops), not that one texture can't. *>
fn bool is_gpu_fault(fault f)
{
	switch (f)
	{
		case gpu::NO_VULKAN:
		case gpu::NO_DEVICE:
		case gpu::NO_COOPMAT:
		case gpu::VK_FAILED:
		case gpu::NO_MEMORY_TYPE:
		case gpu::GPU_OUT_OF_MEMORY:
		case gpu::BAD_WEIGHTS:
		case gpu::MISSING_TENSOR:
		case MODELS_MISSING:
			return true;
		default:
			return false;
	}
}

// ---------------------------------------------------------------- model files

String models_dir_found @private;

<*
 The folder of the model files: "models" beside the exe (the release zip;
 on macOS in the bundle's Resources), else beside the folder of the exe
 (build/ in a checkout), else in the working folder.
*>
fn String models_dir()
{
	if (models_dir_found.len) return models_dir_found;
	@pool()
	{
		String exe = platform::own_exe_path(tmem);
		String dir = exe;
		while (dir.len && dir[^1] != '/' && dir[^1] != '\\') dir = dir[:^1];
		String[4] tries = {
			string::tformat("%smodels", dir),
			string::tformat("%s../Resources/models", dir),
			string::tformat("%s../models", dir),
			"models",
		};
		foreach (t : tries)
		{
			if (!t.len) continue;
			if (file::is_file(string::tformat("%s/%s", t, MODEL_FILES[0])) || file::is_file(string::tformat("%s/%s", t, MODEL_FILES[1])))
			{
				models_dir_found = t.copy(mem);
				break;
			}
		}
	};
	return models_dir_found;
}

fn String model_path(AiModel m, Allocator allocator)
{
	String dir = models_dir();
	if (!dir.len) return "";
	return string::format(allocator, "%s/%s", dir, MODEL_FILES[m.ordinal]);
}

// ---------------------------------------------------------------- the GPU thread

enum RequestKind : char
{
	PASS,      // one network pass
	PROBE,     // what the PC can do
	RELEASE,   // free the device and the networks (the job ended)
}

struct Request
{
	RequestKind kind;
	gpu::ModelKind model;
	String weights;      // the model file
	float[] src;
	uint w;
	uint h;
	float[] dst;
	Batch* cancel;
	fault result;
	bool done;
	bool owned;          // freed by the GPU thread (PROBE, RELEASE: nobody waits)
	Request* next;
}

struct Service
{
	Mutex lock;
	ConditionVariable changed;
	Thread thread;
	bool started;
	Request* head;
	Request* tail;
	int in_flight;
	// the GPU thread's own
	gpu::Context ctx;
	bool ctx_ready;
	fault ctx_error;
	gpu::Network[2] nets;
	bool[2] net_ready;
	fault[2] net_error;
}

Service service @private;
Mutex start_lock @private;
bool start_lock_ready @private;
Atomic{int} probe_state @private;
fault probe_error @private;
char[256] probe_device @private;

fn void init_lock() @init
{
	(void)start_lock.init();
}

fn void Service.start(&self)
{
	start_lock.lock();
	defer start_lock.unlock();
	if (self.started) return;
	(void)self.lock.init();
	(void)self.changed.init();
	self.started = true;
	(void)self.thread.create(&gpu_main, self);
}

fn void Service.post(&self, Request* r)
{
	self.start();
	self.lock.lock();
	if (self.tail)
	{
		self.tail.next = r;
	}
	else
	{
		self.head = r;
	}
	self.tail = r;
	self.changed.broadcast();
	self.lock.unlock();
}

<* Runs one network pass on the GPU thread and waits for it. *>
fn void? run_pass(AiModel model, float[] src, uint w, uint h, float[] dst, Batch* cancel)
{
	Request r = { .kind = PASS, .model = kind_of(model), .src = src, .w = w, .h = h, .dst = dst, .cancel = cancel };
	@pool()
	{
		r.weights = model_path(model, tmem);
		if (!r.weights.len) return MODELS_MISSING~;
		service.post(&r);
		service.lock.lock();
		while (!r.done) service.changed.wait(&service.lock);
		service.lock.unlock();
	};
	if (r.result) return r.result~;
}

<* Starts checking the GPU in the background (at start-up, so the dialog knows). *>
fn void check_async()
{
	if (probe_state.load() != (int)Availability.UNKNOWN) return;
	probe_state.store((int)Availability.CHECKING);
	Request* r = mem::new(Request);
	*r = { .kind = PROBE, .owned = true };
	service.post(r);
}

fn Status status()
{
	Status s = { .state = (Availability)probe_state.load() };
	if (s.state == READY || s.state == UNAVAILABLE)
	{
		s.error = probe_error;
		s.device = ((ZString)&probe_device).str_view();
		@pool()
		{
			foreach (m : AiModel::values)
			{
				String p = model_path(m, tmem);
				s.models[m.ordinal] = p.len && file::is_file(p);
			}
		};
	}
	return s;
}

<* Frees the GPU device and the networks once a job is over (they hold VRAM). *>
fn void release_gpu()
{
	if (!service.started) return;
	Request* r = mem::new(Request);
	*r = { .kind = RELEASE, .owned = true };
	service.post(r);
}

<* Waits until another texture may hold its large buffers (MAX_IN_FLIGHT). *>
fn void enter()
{
	service.start();
	service.lock.lock();
	while (service.in_flight >= MAX_IN_FLIGHT) service.changed.wait(&service.lock);
	service.in_flight++;
	service.lock.unlock();
}

fn void leave()
{
	service.lock.lock();
	service.in_flight--;
	service.changed.broadcast();
	service.lock.unlock();
}

fn int gpu_main(void* arg)
{
	int result;
	@pool_init(mem, 1024 * 1024)
	{
		result = gpu_main_body(arg);
	};
	return result;
}

fn int gpu_main_body(void* arg)
{
	Service* self = arg;
	while (true)
	{
		self.lock.lock();
		while (!self.head) self.changed.wait(&self.lock);
		Request* r = self.head;
		self.head = r.next;
		if (!self.head) self.tail = null;
		self.lock.unlock();

		@pool()
		{
			switch (r.kind)
			{
				case PASS: r.result = self.pass(r);
				case PROBE: self.probe();
				case RELEASE: self.release();
			}
		};
		if (r.owned)
		{
			free(r);
			continue;
		}
		self.lock.lock();
		r.done = true;
		self.changed.broadcast();
		self.lock.unlock();
	}
}

fn void Service.probe(&self)
{
	gpu::Probe p = gpu::probe();
	probe_error = p.error;
	probe_device[..] = p.name[..];
	probe_state.store((int)(p.error ? Availability.UNAVAILABLE : Availability.READY));
	diagnostics::log_info(p.error
		? string::tformat("upscale: not available (%s): %s", p.error, p.device())
		: string::tformat("upscale: available on %s; models in %s", p.device(), models_dir().len ? models_dir() : "(not found)"));
}

fn void Service.release(&self)
{
	foreach (i, &n : self.nets)
	{
		if (self.net_ready[i]) n.free();
		self.net_ready[i] = false;
		self.net_error[i] = {};
	}
	if (self.ctx_ready) self.ctx.free();
	self.ctx_ready = false;
	self.ctx_error = {};
}

fn fault Service.pass(&self, Request* r)
{
	if (self.ctx_error) return self.ctx_error;
	if (!self.ctx_ready)
	{
		if (catch err = self.ctx.init())
		{
			self.ctx.free();
			self.ctx_error = err;
			diagnostics::log_error(err, "upscale: the GPU device");
			return err;
		}
		self.ctx_ready = true;
	}
	int m = r.model.ordinal;
	if (self.net_error[m]) return self.net_error[m];
	if (!self.net_ready[m])
	{
		gpu::WeightFile wf;
		fault err = @catch(wf.load(r.weights));
		if (err == io::FILE_NOT_FOUND) err = MODELS_MISSING;
		if (!err)
		{
			err = @catch(self.nets[m].init(&self.ctx, &wf, r.model));
			wf.free();
		}
		if (err)
		{
			self.nets[m].free();
			self.net_error[m] = err;
			diagnostics::log_error(err, r.weights);
			return err;
		}
		self.net_ready[m] = true;
	}
	fault err = @catch(self.nets[m].upscale(r.src, r.w, r.h, r.dst, TILE, REFLECT, r.cancel));
	if (err && err != gpu::CANCELLED) diagnostics::log_error(err, "upscale: a network pass");
	return err;
}

// ---------------------------------------------------------------- one texture

<*
 `src` upscaled by `ai` as a texture of `type` (its tag, set or from its
 name): `ai.factor()` times larger, straight-alpha RGBA8 in `allocator`.
*>
fn Image? upscale_image(Image* src, TexTag type, AiUpscale* ai, Allocator allocator, Batch* cancel = null)
{
	uint s = ai.factor();
	uint ow = src.width * s;
	uint oh = src.height * s;
	if (ow > MAX_SIZE || oh > MAX_SIZE) return TOO_LARGE~;
	AiMethod method = textures::ai_method(type);
	bool alpha = src.has_alpha();
	if (method == LANCZOS)
	{
		ResampleOptions o = { .filter = LANCZOS3 };
		return textures::resample(src, ow, oh, &o, allocator);
	}
	bool normal = type == NORMAL || type == MODEL_NORMAL;
	bool grey = is_grey(src);
	bool split = method == CHANNELS && !grey;
	bool ai_alpha = alpha && ai.alpha == AI;
	uint nw = src.width * gpu::NET_SCALE;
	uint nh = src.height * gpu::NET_SCALE;
	sz n = (sz)nw * nh;

	enter();
	defer leave();
	// heap, not tmem: these are hundreds of MB, and a worker's temp arena would keep them
	float[] up = alloc::alloc_array(mem, float, n * 3);
	defer free(up.ptr);
	float[] input = alloc::alloc_array(mem, float, (sz)src.width * src.height * 3);
	defer free(input.ptr);
	if (split)
	{
		float[] grey_up = alloc::alloc_array(mem, float, n * 3);
		defer free(grey_up.ptr);
		for (int c = 0; c < 3; c++)
		{
			channel_to_grey_rgb(src, c, input);
			run_pass(ai.model, input, src.width, src.height, grey_up, cancel)!;
			grey_into_channel(up, grey_up, c);
		}
	}
	else
	{
		rgb_to_float(src, input);
		run_pass(ai.model, input, src.width, src.height, up, cancel)!;
	}
	// a grey source stays exactly grey (the network drifts a little per channel)
	if (grey) make_grey(up);
	float[] alpha_up;
	defer if (alpha_up.ptr) free(alpha_up.ptr);
	if (ai_alpha)
	{
		channel_to_grey_rgb(src, 3, input);
		alpha_up = alloc::alloc_array(mem, float, n * 3);
		run_pass(ai.model, input, src.width, src.height, alpha_up, cancel)!;
	}
	Image big;
	if (s == gpu::NET_SCALE)
	{
		big = compose(up, nw, nh, alpha_up, 3, normal, type != MODEL_NORMAL, allocator);
	}
	else
	{
		// 2x: the network's 4x brought down with Lanczos in float (as TextureUp); compose makes
		// normals unit length after it
		float[] rgb = resize_float(up, nw, nh, 3, ow, oh);
		defer free(rgb.ptr);
		float[] a;
		defer if (a.ptr) free(a.ptr);
		if (alpha_up.len)
		{
			// one channel of the grey pass is enough
			for (sz i = 0; i < n; i++) alpha_up[i] = alpha_up[i * 3];
			a = resize_float(alpha_up[:n], nw, nh, 1, ow, oh);
		}
		big = compose(rgb, ow, oh, a, 1, normal, type != MODEL_NORMAL, allocator);
	}
	if (alpha && !ai_alpha)
	{
		@pool()
		{
			ResampleOptions o = { .filter = LANCZOS3 };
			Image a = textures::resample(src, ow, oh, &o, tmem);
			for (sz i = 3; i < big.px.len; i += 4) big.px[i] = a.px[i];
		};
	}
	return big;
}

// ---------------------------------------------------------------- CPU side (tested in test/upscale_test.c3)

fn void rgb_to_float(Image* img, float[] out)
{
	sz n = (sz)img.width * img.height;
	for (sz i = 0; i < n; i++)
	{
		out[i * 3] = img.px[i * 4] * (1.0f / 255.0f);
		out[i * 3 + 1] = img.px[i * 4 + 1] * (1.0f / 255.0f);
		out[i * 3 + 2] = img.px[i * 4 + 2] * (1.0f / 255.0f);
	}
}

<* Channel `c` (3: alpha) as a grey RGB picture, so it can go through the network on its own. *>
fn void channel_to_grey_rgb(Image* img, int c, float[] out)
{
	sz n = (sz)img.width * img.height;
	for (sz i = 0; i < n; i++)
	{
		float v = img.px[i * 4 + c] * (1.0f / 255.0f);
		out[i * 3] = v;
		out[i * 3 + 1] = v;
		out[i * 3 + 2] = v;
	}
}

<* Whether R, G and B are equal everywhere (a grey map needs one pass, not three). *>
fn bool is_grey(Image* img)
{
	for (sz i = 0; i + 3 < img.px.len; i += 4)
	{
		if (img.px[i] != img.px[i + 1] || img.px[i] != img.px[i + 2]) return false;
	}
	return true;
}

<* Channel `c` of `dst` (RGB floats) from the mean of a grey RGB upscale. *>
fn void grey_into_channel(float[] dst, float[] grey, int c)
{
	sz n = dst.len / 3;
	for (sz i = 0; i < n; i++) dst[i * 3 + c] = (grey[i * 3] + grey[i * 3 + 1] + grey[i * 3 + 2]) * (1.0f / 3.0f);
}

<* R, G and B set to their mean (RGB floats). *>
fn void make_grey(float[] rgb)
{
	for (sz i = 0; i + 2 < rgb.len; i += 3)
	{
		float v = (rgb[i] + rgb[i + 1] + rgb[i + 2]) * (1.0f / 3.0f);
		rgb[i] = v;
		rgb[i + 1] = v;
		rgb[i + 2] = v;
	}
}

fn char to_u8(float v) @inline
{
	v = v * 255.0f + 0.5f;
	if (v <= 0.0f) return 0;
	if (v >= 255.0f) return 255;
	return (char)v;
}

<*
 The network's float RGB (and alpha, `alpha_stride` floats a pixel; empty:
 opaque) as an RGBA8 image. Normal maps get unit vectors; `clamp_z`
 (tangent space) keeps Z out of the surface.
*>
fn Image compose(float[] rgb, uint w, uint h, float[] alpha, uint alpha_stride, bool normal_map, bool clamp_z, Allocator allocator)
{
	Image img = textures::image_new(w, h, allocator);
	Compose job = { &img, rgb, alpha, alpha_stride, normal_map, clamp_z };
	par_rows(h, &compose_rows, &job);
	return img;
}

struct Compose @private
{
	Image* img;
	float[] rgb;
	float[] alpha;
	uint alpha_stride;
	bool normal_map;
	bool clamp_z;
}

fn void compose_rows(void* ctx, sz y0, sz y1) @private
{
	Compose* j = ctx;
	for (sz i = y0 * j.img.width; i < y1 * j.img.width; i++)
	{
		float r = j.rgb[i * 3];
		float g = j.rgb[i * 3 + 1];
		float b = j.rgb[i * 3 + 2];
		if (j.normal_map)
		{
			float nx = r * 2.0f - 1.0f;
			float ny = g * 2.0f - 1.0f;
			float nz = b * 2.0f - 1.0f;
			if (j.clamp_z && nz < 0.0f) nz = 0.0f;
			float len = math::sqrt(nx * nx + ny * ny + nz * nz);
			if (len > 1e-6f)
			{
				nx /= len;
				ny /= len;
				nz /= len;
			}
			else
			{
				nx = 0.0f;
				ny = 0.0f;
				nz = 1.0f;
			}
			r = nx * 0.5f + 0.5f;
			g = ny * 0.5f + 0.5f;
			b = nz * 0.5f + 0.5f;
		}
		char* p = &j.img.px[i * 4];
		p[0] = to_u8(r);
		p[1] = to_u8(g);
		p[2] = to_u8(b);
		p[3] = j.alpha.len ? to_u8(j.alpha[i * j.alpha_stride]) : 255;
	}
}

// ---------------------------------------------------------------- float Lanczos3 (the 2x output), as TextureUp

const float LANCZOS_A = 3.0f;

fn float lanczos(float x) @inline @private
{
	if (x <= -LANCZOS_A || x >= LANCZOS_A) return 0.0f;
	if (x == 0.0f) return 1.0f;
	float px = x * (float)math::PI;
	return LANCZOS_A * math::sin(px) * math::sin(px / LANCZOS_A) / (px * px);
}

struct Kernel @private
{
	int[] first;
	float[] weights;
	int taps;
}

fn Kernel make_kernel(uint src_n, uint dst_n) @private
{
	float scale = (float)src_n / dst_n;
	float support = scale > 1.0f ? LANCZOS_A * scale : LANCZOS_A;
	float fscale = scale > 1.0f ? 1.0f / scale : 1.0f;
	int taps = (int)math::ceil(support * 2.0f) + 1;
	Kernel k = { .first = alloc::alloc_array(mem, int, dst_n), .weights = alloc::alloc_array(mem, float, (sz)dst_n * taps), .taps = taps };
	for (uint i = 0; i < dst_n; i++)
	{
		float center = (i + 0.5f) * scale - 0.5f;
		int first = (int)math::floor(center - support) + 1;
		k.first[i] = first;
		float sum = 0.0f;
		for (int t = 0; t < taps; t++)
		{
			float wgt = lanczos(((float)(first + t) - center) * fscale);
			k.weights[(sz)i * taps + t] = wgt;
			sum += wgt;
		}
		if (sum != 0.0f)
		{
			for (int t = 0; t < taps; t++) k.weights[(sz)i * taps + t] /= sum;
		}
	}
	return k;
}

fn void Kernel.free(&self) @private
{
	free(self.first.ptr);
	free(self.weights.ptr);
}

struct Resize @private
{
	float[] src;
	float[] dst;
	uint sw;
	uint sh;
	uint dw;
	uint c;
	Kernel* k;
}

fn void resize_h_rows(void* ctx, sz y0, sz y1) @private
{
	Resize* j = ctx;
	for (sz y = y0; y < y1; y++)
	{
		for (uint x = 0; x < j.dw; x++)
		{
			for (uint ch = 0; ch < j.c; ch++)
			{
				float acc = 0.0f;
				for (int t = 0; t < j.k.taps; t++)
				{
					int sx = math::clamp(j.k.first[x] + t, 0, (int)j.sw - 1);
					acc += j.src[(y * j.sw + sx) * j.c + ch] * j.k.weights[(sz)x * j.k.taps + t];
				}
				j.dst[(y * j.dw + x) * j.c + ch] = acc;
			}
		}
	}
}

fn void resize_v_rows(void* ctx, sz y0, sz y1) @private
{
	Resize* j = ctx;
	for (sz y = y0; y < y1; y++)
	{
		for (uint x = 0; x < j.dw; x++)
		{
			for (uint ch = 0; ch < j.c; ch++)
			{
				float acc = 0.0f;
				for (int t = 0; t < j.k.taps; t++)
				{
					int sy = math::clamp(j.k.first[y] + t, 0, (int)j.sh - 1);
					acc += j.src[((sz)sy * j.dw + x) * j.c + ch] * j.k.weights[y * j.k.taps + t];
				}
				j.dst[(y * j.dw + x) * j.c + ch] = acc;
			}
		}
	}
}

<* `src` (sw × sh, `c` floats a pixel) resized with Lanczos3; a new buffer on the heap. *>
fn float[] resize_float(float[] src, uint sw, uint sh, uint c, uint dw, uint dh)
{
	float[] tmp = alloc::alloc_array(mem, float, (sz)dw * sh * c);
	defer free(tmp.ptr);
	float[] dst = alloc::alloc_array(mem, float, (sz)dw * dh * c);
	Kernel kh = make_kernel(sw, dw);
	defer kh.free();
	Kernel kv = make_kernel(sh, dh);
	defer kv.free();
	Resize jh = { src, tmp, sw, sh, dw, c, &kh };
	par_rows(sh, &resize_h_rows, &jh);
	Resize jv = { tmp, dst, dw, sh, dw, c, &kv };
	par_rows(dh, &resize_v_rows, &jv);
	return dst;
}

// ---------------------------------------------------------------- rows across the pool

alias RowFn = fn void(void* ctx, sz y0, sz y1);

<*
 Shared by the caller and its helpers. The caller works through the chunks
 too, so it never waits on a pool with no free worker (the others may be
 waiting their turn at the GPU); a helper that starts late finds nothing
 left. The last one out frees it.
*>
struct RowWork @private
{
	RowFn func;
	void* ctx;
	sz rows;
	sz chunk;
	sz chunks;
	Atomic{long} next;
	Atomic{long} done;
	Atomic{long} refs;
	Mutex lock;
	ConditionVariable all_done;
}

const sz ROW_CHUNK = 16;

fn void RowWork.run(&self) @private
{
	while (true)
	{
		long i = self.next.add(1);
		if (i >= self.chunks) return;
		sz y0 = (sz)i * self.chunk;
		self.func(self.ctx, y0, math::min(y0 + self.chunk, self.rows));
		if (self.done.add(1) + 1 == self.chunks)
		{
			self.lock.lock();
			self.all_done.broadcast();
			self.lock.unlock();
		}
	}
}

fn void RowWork.release(&self) @private
{
	if (self.refs.sub(1) != 1) return;
	self.lock.destroy();
	self.all_done.destroy();
	free(self);
}

fn void row_helper(void* ctx, sz index) @private
{
	RowWork* w = ctx;
	w.run();
	w.release();
}

<* func over rows [0, rows) in chunks, on the calling thread and free pool workers. *>
fn void par_rows(sz rows, RowFn func, void* ctx)
{
	if (rows == 0) return;
	sz chunks = (rows + ROW_CHUNK - 1) / ROW_CHUNK;
	// a small picture isn't worth the pool (nor starting it)
	if (chunks < 4)
	{
		func(ctx, 0, rows);
		return;
	}
	TaskPool* pool = threading::pool();
	sz helpers = math::min((sz)pool.worker_count() - 1, chunks - 1);
	if (helpers <= 0)
	{
		func(ctx, 0, rows);
		return;
	}
	RowWork* w = mem::new(RowWork);
	w.func = func;
	w.ctx = ctx;
	w.rows = rows;
	w.chunk = ROW_CHUNK;
	w.chunks = chunks;
	w.refs.store((long)helpers + 1);
	(void)w.lock.init();
	(void)w.all_done.init();
	for (sz i = 0; i < helpers; i++) pool.submit(&row_helper, w);
	w.run();
	w.lock.lock();
	while (w.done.load() < (long)w.chunks) w.all_done.wait(&w.lock);
	w.lock.unlock();
	w.release();
}
