<*
 Long running operations (extraction, archive builds) run on a background
 coordinator thread that feeds the task pool. The UI polls Job.progress.

 An extraction can take its files from several archives at once (the GUI
 shows them as one tree: Textures0 … Textures9).

 Extraction can also be spread over worker *processes* (`--worker-extract`):
 every process opens the archives on its own, so a crash in one (a corrupt
 entry, a codec bug) cannot take the application down, and very large
 archives are processed in parallel address spaces.
*>
module bam::core::jobs;
import std::io, std::io::file, std::io::path, std::thread, std::atomic, std::time, std::math;
import std::collections::list, std::collections::map, std::os::process, std::os::env, std::sort, std::time::clock;
import bam::formats::dds;
import bam::formats, bam::core::threading, bam::core::project, bam::diagnostics, bam::textures, bam::meshes;
import bam::upscale, bam::upscale::gpu;

enum JobKind : char
{
	EXTRACT,
	BUILD,
	UPSCALE,   // AI upscale of selected textures into a folder (start_upscale)
}

enum JobState : int
{
	RUNNING,
	DONE,
	FAILED,
	CANCELLED,
}

<* A project file to pack: its path in the archive and where its bytes are (heap). *>
struct BuildSource
{
	String path;
	String source;
	TexTag tag;
	ulong size;
}

<* A texture to upscale: an entry of an open archive, or a project's file on disk. *>
struct UpscaleSource
{
	Archive* archive;   // null: `file`
	sz index;
	String file;        // heap ("" for an archive entry)
	String path;        // its path in the archive or project (heap): where it goes under out_dir
	TexTag tag;
}

<* One file to extract: an entry of an open archive. *>
struct ExtractItem
{
	Archive* archive;
	sz index;
}

struct Job
{
	JobKind kind;
	Atomic{int} state;
	Atomic{long} done;
	Atomic{long} total;
	Atomic{long} bytes;
	Atomic{int} errors;
	Mutex error_lock;
	fault first_error;
	String first_error_item;
	String first_error_file;
	String first_error_func;
	int first_error_line;
	Batch batch;
	Thread thread;
	Clock started;
	double seconds;
	// extract
	List{ExtractItem} items;
	String out_dir;
	bool use_processes;
	String exe;
	// extract: the files the selected models need (with_related)
	bool with_related;
	List{Archive*} search;        // open archives to look in (the job doesn't own them)
	List{Archive*} own_archives;  // opened by the job for those files; closed when it is freed
	Atomic{int} related_added;
	Atomic{int} related_missing;
	String missing_example;       // the first file not found (heap, "" none)
	// build: one archive after the other (a set split like CAO's: main, textures, numbered ones)
	Builder builder;
	String out_path;              // the archive being written
	List{BuildSource} sources;    // the project's included files
	List{ArchivePlan} plans;      // which sources go in which archive
	List{String} outs;            // where each archive of `plans` goes (heap)
	Atomic{int} part;             // the archive being written, 0 based
	sz written;                   // archives finished
	List{Packed} window;
	sz window_base;
	// build: textures processed before packing (TextureSettings), into tex_dir
	bool process_textures;
	TextureSettings tex;
	Atomic{int} phase;            // BuildPhase
	String tex_dir;
	List{sz} tex_items;           // builder items that are .dds
	List{TexTag} item_tags;       // tag of each builder item, set by hand in the project
	List{String} tex_paths;       // where each processed texture goes
	Atomic{int} tex_converted;
	Atomic{int} tex_unchanged;
	Atomic{int} tex_skipped;
	// upscale: the textures, into out_dir (tex: the settings, tex.ai on)
	List{UpscaleSource} upscale;
}

enum BuildPhase : int
{
	PACKING,
	TEXTURES,
}

fn void Job.init(&self, JobKind kind)
{
	*self = { .kind = kind };
	(void)self.error_lock.init();
	self.batch.init();
	self.items.init(mem);
	// a List not initialised allocates from tmem: these outlive the caller's and the job's pools
	self.search.init(mem);
	self.own_archives.init(mem);
	self.started = clock::now();
}

fn JobState Job.get_state(&self) => (JobState)self.state.load();
fn bool Job.is_running(&self) => self.get_state() == RUNNING;
fn float Job.fraction(&self)
{
	long t = self.total.load();
	return t > 0 ? (float)self.done.load() / t : 0;
}

fn void Job.cancel(&self) => self.batch.cancel();

<* Waits for the coordinator and releases the job. *>
fn void Job.free(&self)
{
	(void)self.thread.join();
	self.batch.destroy();
	self.error_lock.destroy();
	self.items.free();
	self.search.free();
	foreach (a : self.own_archives) a.close();
	self.own_archives.free();
	if (self.missing_example.len) free(self.missing_example.ptr);
	if (self.kind == BUILD) self.builder.free();
	foreach (&src : self.sources)
	{
		free(src.path.ptr);
		free(src.source.ptr);
	}
	self.sources.free();
	formats::free_plans(&self.plans);
	foreach (o : self.outs) free(o.ptr);
	self.outs.free();
	foreach (p : self.tex_paths) free(p.ptr);
	self.tex_paths.free();
	self.tex_items.free();
	self.item_tags.free();
	foreach (&u : self.upscale)
	{
		if (u.file.len) free(u.file.ptr);
		free(u.path.ptr);
	}
	self.upscale.free();
	if (self.tex_dir.len) free(self.tex_dir.ptr);
	if (self.out_dir.len) free(self.out_dir.ptr);
	if (self.first_error_item.len) free(self.first_error_item.ptr);
	mem::free(self);
}

fn void Job.record_error(&self, fault err, String item, String file = $$FILE, String func = $$FUNC, int line = $$LINE)
{
	self.errors.add(1);
	self.error_lock.lock();
	if (!self.first_error)
	{
		self.first_error = err;
		self.first_error_item = item.copy(mem);
		self.first_error_file = file;
		self.first_error_func = func;
		self.first_error_line = line;
	}
	self.error_lock.unlock();
	diagnostics::log_error(err, item, file, func, line);
}

fn void Job.finish(&self, JobState state)
{
	self.seconds = (double)(long)self.started.to_now() / 1e9;
	self.state.store((int)state);
}

// ---------------------------------------------------------------- extraction

<*
 Extracts `items` below `out_dir`, each with its path in its archive. The
 archives must stay open until the job is freed. With `with_related`, the
 files the selected models (.nif) need come along: looked for in `search`
 (the open archives), then in the other archives of each model's folder
 (see collect_related).
*>
fn Job* start_extract(ExtractItem[] items, String out_dir, bool use_processes = false, String exe = "", bool with_related = false, Archive*[] search = {})
{
	Job* job = mem::new(Job);
	job.init(EXTRACT);
	job.items.push_all(items);
	job.with_related = with_related;
	job.search.push_all(search);
	job.out_dir = out_dir.copy(mem);
	job.use_processes = use_processes && exe.len > 0;
	job.exe = exe;
	job.total.store(items.len);
	(void)job.thread.create(&extract_main, job);
	return job;
}

<* Every entry of `archive`, for start_extract. *>
fn ExtractItem[] all_items(Archive* archive, Allocator allocator)
{
	ExtractItem[] items = alloc::alloc_array(allocator, ExtractItem, archive.len());
	foreach (i, &it : items) *it = { archive, i };
	return items;
}

// ---------------------------------------------------------------- a model's files

<* Where the files of the models are looked for: every entry of the open archives, by path. *>
struct RelatedLookup @private
{
	Job* job;
	HashMap{String, ExtractItem} entries;   // keys: the archives' own entry paths
	String data_dir;                         // the folder of the model being looked at
}

<* The entry `path` is in: in an open archive, else in another archive of the model's folder (opened once, kept by the job). *>
fn ExtractItem? RelatedLookup.find(&self, String path) @private
{
	if (try it = self.entries.get(path)) return it;
	sz index;
	String archive = meshes::locate_file(path, self.data_dir, &index)!;
	Archive* a = null;
	foreach (o : self.job.search) if (o.file_path == archive) a = o;
	foreach (o : self.job.own_archives) if (o.file_path == archive) a = o;
	if (!a)
	{
		a = formats::open(archive)!;
		self.job.own_archives.push(a);
	}
	if (index >= a.len() || a.entries[index].path != path) return formats::ENTRY_OUT_OF_RANGE~;
	return { a, index };
}

fn bool related_exists(void* ctx, String path) @private
{
	RelatedLookup* l = ctx;
	return @ok(l.find(path));
}

fn char[]? related_read(void* ctx, String path) @private
{
	RelatedLookup* l = ctx;
	ExtractItem it = l.find(path)!;
	return it.archive.read(tmem, it.index);
}

<*
 Adds to the items the files the selected models need (textures, materials,
 Starfield's .mesh files) that are not among them already; counts those
 that can't be found.
*>
fn void Job.collect_related(&self) @private
{
	diagnostics::set_activity("finding the files of the models", "");
	RelatedLookup look = { .job = self };
	look.entries.init(mem);
	defer look.entries.free();
	foreach (a : self.search)
	{
		for (sz i = 0; i < a.len(); i++)
		{
			if (!look.entries.has_key(a.entries[i].path)) look.entries.set(a.entries[i].path, { a, i });
		}
	}
	HashMap{String, bool} have;
	have.init(mem);
	defer have.free();
	foreach (it : self.items) have.set(it.archive.entries[it.index].path, true);
	sz count = self.items.len();
	for (sz k = 0; k < count; k++)
	{
		if (self.batch.is_cancelled()) return;
		ExtractItem model = self.items[k];
		String name = model.archive.entries[model.index].path;
		if (!name.ends_with(".nif")) continue;
		@pool()
		{
			char[]? data = model.archive.read(tmem, model.index);
			if (catch data) continue;
			// the model's folder: where its archive is (a game's Data folder)
			String dir = model.archive.file_path;
			sz slash = math::max(dir.rindex_of_char('\\') ?? -1, dir.rindex_of_char('/') ?? -1);
			look.data_dir = slash > 0 ? dir[:slash] : "";
			meshes::RelatedSource src = { &look, &related_exists, &related_read, look.data_dir };
			List{String} found;
			List{String} missing;
			found.init(tmem);
			missing.init(tmem);
			if (catch meshes::related_files(data, &src, &found, &missing, tmem)) continue;
			foreach (path : found)
			{
				if (have.has_key(path)) continue;
				ExtractItem? it = look.find(path);
				if (catch it) continue;
				// the key must outlive this pool: the archive's own copy of the path
				have.set(it.archive.entries[it.index].path, true);
				self.items.push(it);
				self.related_added.add(1);
			}
			foreach (path : missing)
			{
				self.related_missing.add(1);
				if (!self.missing_example.len) self.missing_example = path.copy(mem);
				diagnostics::log_info(string::tformat("extract: %s needs %s, not found", name, path));
			}
		};
	}
	self.total.store(self.items.len());
}

fn void extract_one(void* ctx, sz i) @private
{
	Job* job = ctx;
	ExtractItem it = job.items[i];
	if (catch err = it.archive.extract(it.index, job.out_dir))
	{
		job.record_error(err, it.archive.entries[it.index].path);
	}
	else
	{
		job.bytes.add(it.archive.entries[it.index].size);
	}
	job.done.add(1);
}

fn int extract_main(void* arg) @private
{
	int result;
	@pool_init(mem, 1024 * 1024)
	{
		result = extract_main_body(arg);
	};
	return result;
}

fn int extract_main_body(void* arg) @private
{
	Job* job = arg;
	threading::lower_thread_priority();   // background work: the UI thread goes first
	diagnostics::set_activity("extracting", job.items.len() ? job.items[0].archive.file_path : "");
	(void)path::mkdir(job.out_dir, true);
	if (job.with_related) job.collect_related();
	if (job.use_processes)
	{
		extract_with_processes(job);
	}
	else
	{
		threading::pool().parallel_for(job.items.len(), &extract_one, job, &job.batch);
	}
	diagnostics::set_activity("idle", "");
	if (job.batch.is_cancelled())
	{
		job.finish(CANCELLED);
	}
	else
	{
		job.finish(job.errors.load() > 0 ? FAILED : DONE);
	}
	return 0;
}

<*
 Splits the work into one list file per worker process and follows their
 output. A list names an archive ("@<path>") before the indices taken from
 it; the files of an archive are kept together and in archive order.
*>
fn void extract_with_processes(Job* job) @private
{
	sz count = job.items.len();
	int procs = (int)math::clamp((sz)threading::pool().worker_count(), (sz)1, math::max((sz)1, count / 64));
	procs = math::min(procs, 8);
	Process[8] running;
	bool[8] alive;
	String[8] lists;
	sz[8] next;      // the next file of each worker's list: workers go in order
	@pool()
	{
		// group by archive (in order of first appearance), then by index
		List{Archive*} archives;
		archives.init(tmem);
		foreach (it : job.items)
		{
			bool known = false;
			foreach (a : archives) if (a == it.archive) known = true;
			if (!known) archives.push(it.archive);
		}
		ExtractItem[] order = mem::talloc_array(ExtractItem, count);
		sz filled = 0;
		foreach (a : archives)
		{
			sz first = filled;
			foreach (it : job.items) if (it.archive == a) order[filled++] = it;
			quicksort(order[first:filled - first], &by_index);
		}

		String tmp = env::tget_var(env::WIN32 ? "TEMP" : "TMPDIR") ?? (env::WIN32 ? "." : "/tmp");
		sz per = (count + procs - 1) / procs;
		for (int p = 0; p < procs; p++)
		{
			DString s;
			s.tinit();
			Archive* current = null;
			for (sz i = (sz)p * per; i < math::min(count, ((sz)p + 1) * per); i++)
			{
				if (order[i].archive != current)
				{
					current = order[i].archive;
					s.appendf("@%s\n", current.file_path);
				}
				s.appendf("%d\n", order[i].index);
			}
			lists[p] = formats::path_join(tmem, tmp, string::tformat("bam_worker_%d_%d.txt", (long)(uptr)job, p));
			if (catch err = file::save(lists[p], s.str_view()))
			{
				job.record_error(err, lists[p]);
				continue;
			}
			String[] cmd = { job.exe, "--worker-extract", job.out_dir, lists[p] };
			Process? proc = process::spawn(cmd, SpawnOptions.INHERIT_ENV | SpawnOptions.NO_WINDOW);
			if (catch err = proc)
			{
				job.record_error(err, "worker process");
				continue;
			}
			running[p] = proc;
			alive[p] = true;
		}
		// each worker prints '+' per extracted file and '!' per failure
		char[256] buf;
		bool still_running = true;
		while (still_running)
		{
			still_running = false;
			for (int p = 0; p < procs; p++)
			{
				if (!alive[p]) continue;
				if (job.batch.is_cancelled()) (void)running[p].terminate();
				sz n = running[p].read_stdout(&buf, buf.len) ?? 0;
				if (n <= 0)
				{
					(void)running[p].join();
					(void)running[p].destroy();
					(void)file::delete(lists[p]);
					alive[p] = false;
					continue;
				}
				still_running = true;
				foreach (c : buf[:n])
				{
					sz i = (sz)p * per + next[p];
					if (c == '+' || c == '!') next[p]++;
					if (c == '+')
					{
						job.done.add(1);
						if (i < count) job.bytes.add(order[i].archive.entries[order[i].index].size);
					}
					if (c == '!')
					{
						job.done.add(1);
						job.errors.add(1);
						job.error_lock.lock();
						if (!job.first_error) job.first_error = formats::CORRUPT_ARCHIVE;
						job.error_lock.unlock();
					}
				}
			}
		}
	};
	if (job.batch.is_cancelled()) return;
	// account for files whose marker was lost (worker crashed)
	long missing = (long)count - job.done.load();
	if (missing > 0)
	{
		job.errors.add((int)missing);
		job.done.store((long)count);
	}
}

fn int by_index(ExtractItem* a, ExtractItem* b) @private
{
	return a.index < b.index ? -1 : (a.index > b.index ? 1 : 0);
}

<*
 Entry point of a worker process: extracts what a list file names ("@<archive
 path>" lines, each followed by indices of that archive). Prints '+' per
 extracted file and '!' per failure (a whole archive that cannot be opened
 fails all of its files).
*>
fn int run_worker(String out_dir, String list_file)
{
	threading::lower_thread_priority();   // like the in-process workers: the UI keeps the CPU it needs
	char[]? text = file::load(mem, list_file);
	if (catch text) return 3;
	defer free(text);
	Archive* a = null;
	defer if (a) a.close();
	@pool()
	{
		foreach (raw : ((String)text).tsplit("\n"))
		{
			String line = raw.trim();
			if (!line.len) continue;
			if (line[0] == '@')
			{
				if (a) a.close();
				a = formats::open(line[1..]) ?? null;
				continue;
			}
			sz? index = line.to_long();
			if (catch index) continue;
			if (!a || index >= a.len() || @catch(a.extract(index, out_dir)))
			{
				io::print("!");
			}
			else
			{
				io::print("+");
			}
			(void)io::stdout().flush();
		}
	};
	return 0;
}

// ---------------------------------------------------------------- archive build

<*
 Packs the project's included files. `out_path` is the archive the user
 chose. With `split_textures` (BuildOptions), the files are spread over a
 set of archives named after it, as CAO does (split.c3): "<Name>.bsa" and
 "<Name> - Textures.bsa", or "<Name> - Main.ba2" and "<Name> - Textures.ba2",
 numbered when one is full. Without it, everything goes in `out_path`,
 followed by numbered archives only if it is full. With `tex`, the .dds
 files go through the texture processing first (into a temporary folder).
*>
fn Job*? start_build(Project* p, String out_path, TextureSettings* tex = null)
{
	Job* job = mem::new(Job);
	job.init(BUILD);
	job.tex_items.init(mem);
	job.tex_paths.init(mem);
	job.item_tags.init(mem);
	job.sources.init(mem);
	job.outs.init(mem);
	if (tex)
	{
		job.process_textures = true;
		job.tex = *tex;
	}
	job.builder.init(p.options);
	job.window.init(mem);
	@pool()
	{
		List{String} paths;
		paths.init(tmem);
		List{ulong} sizes;
		sizes.init(tmem);
		foreach (&f : p.files)
		{
			if (!f.included) continue;
			String src = p.location(f, tmem);
			long size = file::get_size(src) ?? f.size;
			job.sources.push({ f.path.copy(mem), src.copy(mem), f.tag, (ulong)size });
			paths.push(f.path);
			sizes.push((ulong)size);
		}
		bool split = p.options.split_textures && p.options.target.can_split();
		job.plans = formats::plan_archives(mem, p.options.target, paths.array_view(), sizes.array_view(),
			split, formats::max_archive_size(p.options.target), skip_left_out: false);
		foreach (k, &plan : job.plans)
		{
			job.outs.push(formats::plan_path(mem, out_path, plan, split, k == 0));
		}
	};
	job.out_path = job.outs.len() ? job.outs[0] : "";
	job.total.store(job.sources.len());
	(void)job.thread.create(&build_main, job);
	return job;
}

<* How many archives the build makes. *>
fn sz Job.archive_count(&self) => self.plans.len();

fn void pack_one(void* ctx, sz i) @private
{
	Job* job = ctx;
	sz index = job.window_base + i;
	Packed? p = job.builder.pack(index, mem);
	if (catch err = p)
	{
		job.record_error(err, job.builder.items[index].path);
		job.window[i] = {};
		return;
	}
	job.window[i] = p;
}

fn int build_main(void* arg) @private
{
	int result;
	@pool_init(mem, 1024 * 1024)
	{
		result = build_main_body(arg);
	};
	return result;
}

fn int build_main_body(void* arg) @private
{
	Job* job = arg;
	threading::lower_thread_priority();
	defer diagnostics::set_activity("idle", "");
	defer job.window.free();
	if (!job.plans.len())
	{
		job.record_error(formats::NOTHING_TO_BUILD, "project");
		job.finish(FAILED);
		return 0;
	}
	foreach (k, &plan : job.plans)
	{
		job.part.store((int)k);
		job.out_path = job.outs[k];
		diagnostics::set_activity("building", job.out_path);
		job.done.store(0);
		job.bytes.store(0);
		job.total.store(plan.files.len());
		job.start_part(plan);
		if (!job.errors.load() && job.process_textures)
		{
			job.prepare_textures();
		}
		JobState state = job.batch.is_cancelled() ? CANCELLED : (job.errors.load() ? FAILED : job.pack_all());
		job.end_part();
		if (state != RUNNING)
		{
			// a set is used whole: take back the archives already written
			for (sz i = 0; i < job.written; i++) (void)file::delete(job.outs[i]);
			job.finish(state);
			return 0;
		}
		job.written++;
	}
	job.finish(DONE);
	return 0;
}

<* Loads the builder with the files of one archive of the set. *>
fn void Job.start_part(&self, ArchivePlan* plan) @private
{
	BuildOptions opt = self.builder.opt;
	opt.target = plan.target;
	self.builder.free();
	self.builder.init(opt);
	foreach (i : plan.files)
	{
		BuildSource* src = self.sources.get_ref(i);
		if (catch err = self.builder.add(src.path, src.source))
		{
			self.record_error(err, src.path);
			continue;
		}
		self.item_tags.push(src.tag);
	}
}

<* Forgets the processed textures of the archive just written. *>
fn void Job.end_part(&self) @private
{
	self.remove_texture_dir();
	foreach (p : self.tex_paths) free(p.ptr);
	self.tex_paths.clear();
	self.tex_items.clear();
	self.item_tags.clear();
	if (self.tex_dir.len) free(self.tex_dir.ptr);
	self.tex_dir = "";
}

<* Writes the builder's archive to out_path. RUNNING: written; else how it ended. *>
fn JobState Job.pack_all(&self) @private
{
	Job* job = self;
	Builder* b = &job.builder;
	if (catch err = b.layout())
	{
		job.record_error(err, job.out_path);
		return FAILED;
	}
	if (catch err = b.begin(job.out_path))
	{
		job.record_error(err, job.out_path);
		return FAILED;
	}
	sz n = b.items.len();
	sz window = math::max((sz)4, (sz)threading::pool().worker_count() * 4);
	for (sz base = 0; base < n; base += window)
	{
		if (job.batch.is_cancelled()) break;
		sz count = math::min(window, n - base);
		job.window.clear();
		for (sz i = 0; i < count; i++) job.window.push({});
		job.window_base = base;
		threading::pool().parallel_for(count, &pack_one, job, &job.batch);
		for (sz i = 0; i < count; i++)
		{
			Packed* p = job.window.get_ref(i);
			if (job.errors.load() == 0 && !job.batch.is_cancelled())
			{
				if (catch err = b.commit(base + i, p)) job.record_error(err, b.items[base + i].path);
			}
			if (p.data.ptr) free(p.data.ptr);
			job.bytes.add(p.size);
			job.done.add(1);
		}
		if (job.errors.load()) break;
	}
	if (job.batch.is_cancelled() || job.errors.load())
	{
		b.free();
		(void)file::delete(job.out_path);
		b.init(b.opt); // keep free() in Job.free() valid
		return job.batch.is_cancelled() ? CANCELLED : FAILED;
	}
	if (catch err = b.finish())
	{
		job.record_error(err, job.out_path);
		return FAILED;
	}
	return RUNNING;
}

// ---------------------------------------------------------------- texture processing

<* Runs every .dds of the build through the texture settings; converted ones replace their source. *>
fn void Job.prepare_textures(&self) @private
{
	Builder* b = &self.builder;
	foreach (i, &item : b.items)
	{
		if (item.path.ends_with(".dds")) self.tex_items.push(i);
	}
	if (!self.tex_items.len()) return;
	@pool()
	{
		String tmp = env::tget_var(env::WIN32 ? "TEMP" : "TMPDIR") ?? (env::WIN32 ? "." : "/tmp");
		self.tex_dir = formats::path_join(mem, tmp, string::tformat("bam_textures_%d_%d", (long)(uptr)self, (long)clock::now()));
	};
	if (catch err = path::mkdir(self.tex_dir, true))
	{
		self.record_error(err, self.tex_dir);
		return;
	}
	foreach (k, i : self.tex_items)
	{
		@pool()
		{
			self.tex_paths.push(formats::path_join(mem, self.tex_dir, string::tformat("%d.dds", k)));
		};
	}
	diagnostics::set_activity("processing textures", self.out_path);
	self.phase.store((int)BuildPhase.TEXTURES);
	self.done.store(0);
	self.bytes.store(0);
	self.total.store(self.tex_items.len());
	threading::pool().parallel_for(self.tex_items.len(), &texture_one, self, &self.batch);
	if (self.tex.ai.on) upscale::release_gpu();
	diagnostics::log_info(string::tformat("textures: %d converted, %d already as wanted, %d kept (unsupported)",
		self.tex_converted.load(), self.tex_unchanged.load(), self.tex_skipped.load()));
	self.phase.store((int)BuildPhase.PACKING);
	self.done.store(0);
	self.bytes.store(0);
	self.total.store(b.items.len());
}

fn void texture_one(void* ctx, sz k) @private
{
	Job* job = ctx;
	// an error fails the build: the textures left are not worth processing
	if (job.batch.is_cancelled() || job.errors.load()) return;
	BuildItem* item = job.builder.items.get_ref(job.tex_items[k]);
	@pool()
	{
		char[]? raw = file::load(tmem, item.source);
		if (catch err = raw)
		{
			job.record_error(err, item.path);
			return;
		}
		job.bytes.add(raw.len);
		Processed? r = textures::process(item.path, raw, &job.tex, mem, job.item_tags[job.tex_items[k]], &job.batch);
		if (catch err = r)
		{
			if (err == gpu::CANCELLED) return;
			// no GPU to upscale with: the build stops and says why, rather than packing the originals
			if (upscale::is_gpu_fault(err))
			{
				job.record_error(err, item.path);
				return;
			}
			// a texture that cannot be rebuilt goes in as it is
			diagnostics::log_error(err, item.path);
			job.tex_skipped.add(1);
			job.done.add(1);
			return;
		}
		switch (r.outcome)
		{
			case CONVERTED:
				defer free(r.data.ptr);
				formats::disk_writes.add(1);
				fault err = @catch(file::save(job.tex_paths[k], r.data));
				formats::disk_writes.sub(1);
				if (err)
				{
					job.record_error(err, job.tex_paths[k]);
					return;
				}
				// each worker owns its item: no lock needed
				item.source = job.tex_paths[k];
				item.source_size = r.data.len;
				job.tex_converted.add(1);
			case UNCHANGED:
				job.tex_unchanged.add(1);
			case SKIPPED:
				diagnostics::log_info(string::tformat("texture kept as it is: %s (%s, %s)", item.path, r.reason, dds::format_name(r.dxgi)));
				job.tex_skipped.add(1);
		}
		job.done.add(1);
	};
}

<* Deletes the processed textures (only the files this job wrote) and their folder. *>
fn void Job.remove_texture_dir(&self) @private
{
	if (!self.tex_dir.len) return;
	foreach (p : self.tex_paths) (void)file::delete(p);
	@pool()
	{
		if (try p = path::tnew(self.tex_dir)) (void)path::rmdir(p);
	};
}

// ---------------------------------------------------------------- AI upscale

<*
 Upscales `items` with `tex` (tex.ai on) and writes each as DDS under
 `out_dir` at its path in the archive or project (a Data folder ready to
 use). The archives must stay open until the job is freed. The GPU work
 runs on bam::upscale's own thread; the pool's workers decode, then build
 the mipmaps and compress, while the GPU runs the next texture.
*>
fn Job* start_upscale(UpscaleSource[] items, String out_dir, TextureSettings* tex)
{
	Job* job = mem::new(Job);
	job.init(UPSCALE);
	job.tex = *tex;
	job.tex.ai.on = true;
	job.out_dir = out_dir.copy(mem);
	job.upscale.init(mem);
	foreach (it : items)
	{
		job.upscale.push({ it.archive, it.index, it.file.len ? it.file.copy(mem) : "", it.path.copy(mem), it.tag });
	}
	job.total.store(items.len);
	job.phase.store((int)BuildPhase.TEXTURES);
	(void)job.thread.create(&upscale_main, job);
	return job;
}

fn int upscale_main(void* arg) @private
{
	int result;
	@pool_init(mem, 1024 * 1024)
	{
		Job* job = arg;
		threading::lower_thread_priority();
		diagnostics::set_activity("upscaling textures", job.out_dir);
		threading::pool().parallel_for(job.upscale.len(), &upscale_one, job, &job.batch);
		upscale::release_gpu();
		diagnostics::set_activity("idle", "");
		diagnostics::log_info(string::tformat("upscale: %d upscaled, %d kept out (see above)", job.tex_converted.load(), job.tex_skipped.load()));
		job.finish(job.batch.is_cancelled() ? CANCELLED : (job.errors.load() ? FAILED : DONE));
	};
	return result;
}

fn void upscale_one(void* ctx, sz k) @private
{
	Job* job = ctx;
	if (job.batch.is_cancelled() || job.errors.load()) return;
	UpscaleSource* it = job.upscale.get_ref(k);
	@pool()
	{
		char[]? raw = it.archive ? it.archive.read(tmem, it.index) : file::load(tmem, it.file);
		if (catch err = raw)
		{
			job.record_error(err, it.path);
			return;
		}
		job.bytes.add(raw.len);
		Processed? r = textures::process(it.path, raw, &job.tex, mem, it.tag, &job.batch);
		if (catch err = r)
		{
			if (err == gpu::CANCELLED) return;
			if (upscale::is_gpu_fault(err))
			{
				job.record_error(err, it.path);
				return;
			}
			// this one texture can't be upscaled (too large, damaged): the others go on
			diagnostics::log_error(err, it.path);
			job.tex_skipped.add(1);
			job.done.add(1);
			return;
		}
		if (r.outcome != CONVERTED)
		{
			diagnostics::log_info(string::tformat("texture not upscaled: %s (%s, %s)", it.path, r.reason, dds::format_name(r.dxgi)));
			job.tex_skipped.add(1);
			job.done.add(1);
			return;
		}
		defer free(r.data.ptr);
		String out = formats::path_join(tmem, job.out_dir, it.path);
		String folder = out;
		while (folder.len && folder[^1] != '/' && folder[^1] != '\\') folder = folder[:^1];
		if (folder.len > 1 && !file::is_dir(folder[:^1]))
		{
			if (catch err = path::mkdir(folder[:^1], true))
			{
				job.record_error(err, folder[:^1]);
				return;
			}
		}
		formats::disk_writes.add(1);
		fault err = @catch(file::save(out, r.data));
		formats::disk_writes.sub(1);
		if (err)
		{
			job.record_error(err, out);
			return;
		}
		job.tex_converted.add(1);
		job.done.add(1);
	};
}
