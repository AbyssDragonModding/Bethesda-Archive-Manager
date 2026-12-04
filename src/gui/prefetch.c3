<*
 Opening archives ahead of time. An archive that is selected in the
 explorer (single click), or hovered for a moment, is parsed on a background
 thread while the user decides, so the double click that opens it finds it
 in the cache. Most of a first open is the disk reading the archive's
 directory (seconds on a cold disk, a tenth of that once the system has
 cached it), and that now happens before the open is asked for.

 The thread only parses; the archives it opens join the cache on the UI
 thread (prefetch_drain), where the cache's evictions are safe.
*>
module bam::gui;
import std::thread, std::collections::list, std::math;
import raven;
import bam::formats;

<* Archives queued at most; older wishes are dropped. *>
const int PREFETCH_QUEUE_MAX = 8;

struct Prefetched @private
{
	String path;       // heap copy
	Archive* archive;  // null: it did not open (the real open reports why)
}

struct Prefetcher @private
{
	Thread thread;
	Mutex lock;
	ConditionVariable changed;
	List{String} queue;        // heap copies, the most wanted first
	String current;            // being opened by the thread, "" none
	List{Prefetched} done;     // opened, not yet in the cache
	bool started;
	bool stopping;
}

Prefetcher prefetcher @private;

fn void prefetch_start() @private
{
	if (prefetcher.started) return;
	(void)prefetcher.lock.init();
	(void)prefetcher.changed.init();
	prefetcher.queue.init(mem);
	prefetcher.done.init(mem);
	prefetcher.started = true;
	if (catch prefetcher.thread.create(&prefetch_main, null)) prefetcher.started = false;
}

<* Stops posting results (before the UI shuts down). An open in progress is not waited for. *>
fn void prefetch_stop()
{
	if (!prefetcher.started) return;
	prefetcher.lock.lock();
	prefetcher.stopping = true;
	prefetcher.changed.broadcast();
	prefetcher.lock.unlock();
}

<* Asks for an archive to be opened in the background, before the others waiting. *>
fn void prefetch(String path)
{
	if (!path.len || model.archives.contains(path)) return;
	prefetch_start();
	if (!prefetcher.started) return;
	prefetcher.lock.lock();
	defer prefetcher.lock.unlock();
	if (prefetcher.stopping || prefetcher.current == path) return;
	foreach (d : prefetcher.done) if (d.path == path) return;
	foreach (i, q : prefetcher.queue)
	{
		if (q != path) continue;
		prefetcher.queue.remove_at(i);
		prefetcher.queue.push_front(q);
		return;
	}
	prefetcher.queue.push_front(path.copy(mem));
	while (prefetcher.queue.len() > PREFETCH_QUEUE_MAX) free(prefetcher.queue.pop()!!.ptr);
	prefetcher.changed.signal();
}

<*
 Before opening `path` on the UI thread: takes it out of the queue, waits
 when the thread is opening it right now, and moves what the thread opened
 into the cache.
*>
fn void prefetch_claim(String path)
{
	if (!prefetcher.started) return;
	prefetcher.lock.lock();
	foreach (i, q : prefetcher.queue)
	{
		if (q != path) continue;
		free(q.ptr);
		prefetcher.queue.remove_at(i);
		break;
	}
	while (prefetcher.current == path) prefetcher.changed.wait(&prefetcher.lock);
	prefetcher.lock.unlock();
	prefetch_drain();
}

<* Moves the archives opened in the background into the cache (UI thread). *>
fn void prefetch_drain()
{
	if (!prefetcher.started) return;
	List{Prefetched} ready;
	ready.init(mem);
	defer ready.free();
	prefetcher.lock.lock();
	ready.push_all(prefetcher.done.array_view());
	prefetcher.done.clear();
	prefetcher.lock.unlock();
	foreach (r : ready)
	{
		if (r.archive)
		{
			if (model.archives.contains(r.path))
			{
				r.archive.close();
			}
			else
			{
				model.archives.put(r.path, r.archive, math::max((sz)1, r.archive.len()));
			}
		}
		free(r.path.ptr);
	}
}

fn void prefetch_drain_task(void* user_data) @private => prefetch_drain();

fn int prefetch_main(void* arg) @private
{
	int result;
	@pool_init(mem, 256 * 1024)
	{
		result = prefetch_loop();
	};
	return result;
}

fn int prefetch_loop() @private
{
	while (true)
	{
		prefetcher.lock.lock();
		while (!prefetcher.stopping && !prefetcher.queue.len()) prefetcher.changed.wait(&prefetcher.lock);
		if (prefetcher.stopping)
		{
			prefetcher.lock.unlock();
			return 0;
		}
		String path = prefetcher.queue.pop_first()!!;
		prefetcher.current = path;
		prefetcher.lock.unlock();

		Archive* archive = formats::open(path) ?? null;

		prefetcher.lock.lock();
		prefetcher.current = "";
		if (prefetcher.stopping)
		{
			if (archive) archive.close();
			free(path.ptr);
		}
		else
		{
			prefetcher.done.push({ path, archive });
			raven::task_post(&prefetch_drain_task, null);  // under the lock: never after prefetch_stop()
		}
		prefetcher.changed.broadcast();
		prefetcher.lock.unlock();
	}
}
