<*
 Task pool executor for IO and compression work.

 CPU budget: the pool starts floor(cores * 0.9) workers (at least one) and a
 monitor thread samples the CPU time of the whole process. When usage climbs
 above the cap (90% by default) workers pause between tasks until it drops
 again, so the machine stays responsive during large extractions and builds.

 The workers run below normal priority: on a busy machine the UI thread is
 served first, so the window keeps up while every core extracts. Work the
 UI waits for (submit(), e.g. a texture preview) goes ahead of the bulk
 queued by parallel_for, instead of behind tens of thousands of files.
*>
module bam::core::threading;
import std::thread, std::atomic, std::time, std::os, std::os::env, std::math, std::collections::list, std::io;
import libc;

alias TaskFn = fn void(void* ctx, sz index);

struct Job @private
{
	TaskFn func;
	void* ctx;
	sz index;
	Batch* batch;
}

<* A group of jobs that can be waited for and cancelled together. *>
struct Batch
{
	Atomic{long} remaining;
	Atomic{bool} cancelled;
	Mutex lock;
	ConditionVariable done;
}

fn void Batch.init(&self)
{
	self.remaining.store(0);
	self.cancelled.store(false);
	(void)self.lock.init();
	(void)self.done.init();
}

fn void Batch.destroy(&self)
{
	self.lock.destroy();
	self.done.destroy();
}

fn bool Batch.is_cancelled(&self) => self.cancelled.load();
fn void Batch.cancel(&self) => self.cancelled.store(true);

fn void Batch.wait(&self)
{
	self.lock.lock();
	while (self.remaining.load() > 0) self.done.wait(&self.lock);
	self.lock.unlock();
}

fn void Batch.finish_one(&self)
{
	if (self.remaining.sub(1) == 1)
	{
		self.lock.lock();
		self.done.broadcast();
		self.lock.unlock();
	}
}

struct TaskPool
{
	Thread[] workers;
	Thread monitor;
	Mutex lock;
	ConditionVariable has_work;
	List{Job} queue;
	sz head;
	List{Job} urgent;             // submit(): served before the queue
	bool stopping;
	float cap;
	int cores;
	Atomic{int} usage_permille;   // CPU usage of the process, 0..1000
	Atomic{int} throttle_ms;      // pause between tasks while over the cap
	Atomic{int} active;
}

TaskPool* global_pool;

<* The application's pool, created on first use. *>
fn TaskPool* pool()
{
	if (!global_pool)
	{
		global_pool = mem::new(TaskPool);
		global_pool.init(0.90);
	}
	return global_pool;
}

fn void TaskPool.init(&self, float cap = 0.90)
{
	self.cap = cap;
	self.cores = math::max(1, os::num_cpu());
	int count = math::max(1, (int)math::floor(self.cores * cap));
	// BAM_THREADS: a fixed number of workers (benchmarks, slow disks)
	@pool()
	{
		int? forced = env::tget_var("BAM_THREADS").to_int();
		if (try forced && forced > 0) count = forced;
	};
	(void)self.lock.init();
	(void)self.has_work.init();
	self.queue.init(mem, 256);
	self.urgent.init(mem, 16);
	self.workers = mem::new_array(Thread, count);
	foreach (&t : self.workers) (void)t.create(&worker_main, self);
	(void)self.monitor.create(&monitor_main, self);
}

fn void TaskPool.destroy(&self)
{
	self.lock.lock();
	self.stopping = true;
	self.has_work.broadcast();
	self.lock.unlock();
	foreach (t : self.workers) (void)t.join();
	(void)self.monitor.join();
	free(self.workers);
	self.queue.free();
	self.urgent.free();
	self.lock.destroy();
	self.has_work.destroy();
}

fn int TaskPool.worker_count(&self) => (int)self.workers.len;

<* CPU usage of this process, 0..100, as measured by the monitor. *>
fn float TaskPool.cpu_usage(&self) => self.usage_permille.load() / 10.0f;

fn bool TaskPool.is_throttling(&self) => self.throttle_ms.load() > 0;

<* Runs one task as soon as a worker is free, ahead of the work queued by parallel_for. *>
fn void TaskPool.submit(&self, TaskFn func, void* ctx, sz index = 0, Batch* batch = null)
{
	if (batch) batch.remaining.add(1);
	self.lock.lock();
	self.urgent.push({ func, ctx, index, batch });
	self.has_work.signal();
	self.lock.unlock();
}

<*
 Runs func(ctx, i) for i in [0, count) on the pool and returns when all are
 done. The batch may be cancelled from another thread; jobs not yet started
 are then skipped.
*>
fn void TaskPool.parallel_for(&self, sz count, TaskFn func, void* ctx, Batch* batch)
{
	batch.remaining.add(count);
	self.lock.lock();
	for (sz i = 0; i < count; i++) self.queue.push({ func, ctx, i, batch });
	self.has_work.broadcast();
	self.lock.unlock();
	batch.wait();
}

fn int worker_main(void* arg) @private
{
	int result;
	@pool_init(mem, 1024 * 1024)
	{
		result = worker_main_body(arg);
	};
	return result;
}

fn int worker_main_body(void* arg) @private
{
	TaskPool* self = arg;
	lower_thread_priority();
	while (true)
	{
		Job job;
		bool urgent;
		self.lock.lock();
		while (!self.stopping && self.head >= self.queue.len() && !self.urgent.len()) self.has_work.wait(&self.lock);
		if (self.stopping)
		{
			self.lock.unlock();
			return 0;
		}
		if (self.urgent.len())
		{
			job = self.urgent.pop_first()!!;
			urgent = true;
		}
		else
		{
			job = self.queue[self.head++];
			if (self.head == self.queue.len())
			{
				self.queue.clear();
				self.head = 0;
			}
		}
		self.lock.unlock();

		int pause = urgent ? 0 : self.throttle_ms.load();
		if (pause > 0) (void)thread::sleep_ms(pause);

		if (!job.batch || !job.batch.is_cancelled())
		{
			self.active.add(1);
			job.func(job.ctx, job.index);
			self.active.sub(1);
		}
		if (job.batch) job.batch.finish_one();
	}
}

fn int monitor_main(void* arg) @private
{
	int result;
	@pool_init(mem, 1024 * 1024)
	{
		result = monitor_main_body(arg);
	};
	return result;
}

fn int monitor_main_body(void* arg) @private
{
	TaskPool* self = arg;
	ulong last_cpu = process_cpu_ns();
	Clock last_wall = clock::now();
	while (true)
	{
		(void)thread::sleep_ms(250);
		self.lock.lock();
		bool stop = self.stopping;
		self.lock.unlock();
		if (stop) return 0;
		ulong cpu = process_cpu_ns();
		NanoDuration wall = last_wall.to_now();
		last_wall = clock::now();
		double used = (double)(cpu - last_cpu) / ((double)(long)wall * self.cores);
		last_cpu = cpu;
		int permille = math::clamp((int)(used * 1000), 0, 1000);
		self.usage_permille.store(permille);
		int t = self.throttle_ms.load();
		if (used > self.cap)
		{
			t = math::min(t + 4, 50);
		}
		else if (used < self.cap - 0.05)
		{
			t = math::max(t - 2, 0);
		}
		self.throttle_ms.store(t);
	}
}

// ---------------------------------------------------------------- process CPU time

module bam::core::threading @feat(WIN32);
import std::thread;

struct Win32FileTime @private
{
	uint low;
	uint high;
}

extern fn void* get_current_process() @cname("GetCurrentProcess") @private;
extern fn void* get_current_thread() @cname("GetCurrentThread") @private;
extern fn CInt set_thread_priority(void* thread, CInt priority) @cname("SetThreadPriority") @private;

const CInt THREAD_PRIORITY_BELOW_NORMAL @private = -1;

extern fn void* create_waitable_timer_ex(void* attributes, void* name, uint flags, uint access) @cname("CreateWaitableTimerExW") @private;
extern fn CInt set_waitable_timer(void* timer, long* due, CInt period, void* completion, void* arg, CInt resume) @cname("SetWaitableTimer") @private;
extern fn uint wait_for_single_object(void* handle, uint milliseconds) @cname("WaitForSingleObject") @private;
extern fn uint msg_wait_for_multiple_objects_ex(uint count, void** handles, uint milliseconds, uint wake_mask, uint flags) @cname("MsgWaitForMultipleObjectsEx") @private;

const uint CREATE_WAITABLE_TIMER_HIGH_RESOLUTION @private = 0x2;
const uint TIMER_ALL_ACCESS @private = 0x1F0003;
const uint INFINITE @private = 0xFFFFFFFF;
const uint QS_INPUT @private = 0x0407;          // mouse, keys, raw input
const uint MWMO_INPUTAVAILABLE @private = 0x4;  // input already queued counts too

void* precise_timer @private;
bool precise_timer_tried @private;

<*
 Sleeps for `seconds` to within a fraction of a millisecond: Sleep() rounds
 up to the system tick (15.6 ms by default), too coarse to pace frames.
 Uses a high-resolution waitable timer (Windows 10 1803+), else Sleep().
 With `wake_on_input`, mouse or keyboard input for the windows of this
 thread ends the sleep early, so pacing never delays a reaction to the user.
 One timer, made on first use: call it from one thread only (the UI thread).
*>
fn void sleep_precise(double seconds, bool wake_on_input = false)
{
	if (seconds <= 0) return;
	if (!precise_timer_tried)
	{
		precise_timer_tried = true;
		precise_timer = create_waitable_timer_ex(null, null, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
	}
	long due = -(long)(seconds * 1e7);   // relative, in 100 ns units
	if (precise_timer && due < 0 && set_waitable_timer(precise_timer, &due, 0, null, null, 0))
	{
		if (wake_on_input)
		{
			(void)msg_wait_for_multiple_objects_ex(1, &precise_timer, INFINITE, QS_INPUT, MWMO_INPUTAVAILABLE);
		}
		else
		{
			(void)wait_for_single_object(precise_timer, INFINITE);
		}
		return;
	}
	(void)thread::sleep_ms((long)(seconds * 1000) + 1);
}

<* Background work yields to the UI thread when the cores are all busy. *>
fn void lower_thread_priority() => (void)set_thread_priority(get_current_thread(), THREAD_PRIORITY_BELOW_NORMAL);
extern fn CInt get_process_times(void* process, Win32FileTime* creation, Win32FileTime* exit, Win32FileTime* kernel, Win32FileTime* user) @cname("GetProcessTimes") @private;

fn ulong process_cpu_ns()
{
	Win32FileTime c, e, k, u;
	if (!get_process_times(get_current_process(), &c, &e, &k, &u)) return 0;
	ulong kernel = (ulong)k.high << 32 | k.low;
	ulong user = (ulong)u.high << 32 | u.low;
	return (kernel + user) * 100; // 100ns units
}

module bam::core::threading @feat(!WIN32);
import libc, std::thread, std::time;

fn void lower_thread_priority() {}

fn void sleep_precise(double seconds, bool wake_on_input = false)
{
	if (seconds > 0) (void)thread::sleep_ns((NanoDuration)(long)(seconds * 1e9));
}

fn ulong process_cpu_ns()
{
	return (ulong)libc::clock() * 1000; // CLOCKS_PER_SEC is 1_000_000 on POSIX
}
