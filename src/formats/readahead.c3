<*
 Read-ahead for scattered reads of a memory-mapped archive.

 Opening a compressed BSA reads 4 bytes (the original size) at the start of
 every file's data, a page per file spread over a file of a gigabyte or more.
 Faulted in one by one, those pages cost a disk round trip each when the
 archive is not in the system's file cache: Skyrim SE's Textures0–8 took
 20–30 s. Asking for all of them at once lets the disk serve them in
 parallel.
*>
module bam::formats;
import std::collections::list;

const usz READAHEAD_PAGE @private = 4096;

<*
 The page-aligned ranges covering `span` bytes at each of `offsets` in
 `data`, neighbours merged. Offsets past the end are skipped.
*>
fn void readahead_ranges(char[] data, ulong[] offsets, sz span, List{MemoryRange}* out)
{
	usz base = (usz)data.ptr;
	foreach (o : offsets)
	{
		if (o >= data.len) continue;
		usz start = (base + (usz)o) & ~(READAHEAD_PAGE - 1);
		ulong stop = o + (ulong)span;
		usz end = base + (usz)(stop < data.len ? stop : data.len);
		if (out.len())
		{
			MemoryRange* last = out.get_ref(out.len() - 1);
			usz last_end = (usz)last.address + last.bytes;
			if (start >= (usz)last.address && start <= last_end)
			{
				if (end > last_end) last.bytes = end - (usz)last.address;
				continue;
			}
		}
		out.push({ (void*)start, end - start });
	}
}

struct MemoryRange
{
	void* address;
	usz bytes;
}

module bam::formats @feat(WIN32);
import std::collections::list;

extern fn CInt prefetch_virtual_memory(void* process, usz count, MemoryRange* ranges, uint flags) @cname("PrefetchVirtualMemory") @private;
extern fn void* readahead_process() @cname("GetCurrentProcess") @private;

<* Starts reading the pages that hold `span` bytes at each of `offsets` in the mapped `data`. *>
fn void readahead(char[] data, ulong[] offsets, sz span)
{
	if (!offsets.len || !data.len) return;
	@pool()
	{
		List{MemoryRange} ranges;
		ranges.init(tmem, offsets.len);
		readahead_ranges(data, offsets, span, &ranges);
		if (ranges.len()) (void)prefetch_virtual_memory(readahead_process(), (usz)ranges.len(), ranges.array_view().ptr, 0);
	};
}

module bam::formats @feat(!WIN32);
import std::collections::list;

extern fn CInt posix_madvise_raw(void* address, usz length, CInt advice) @cname("madvise") @private;
extern fn CInt posix_page_size() @cname("getpagesize") @private;

const CInt MADV_WILLNEED @private = 3;   // the same on Linux and macOS

<*
 Linux, macOS: madvise(MADV_WILLNEED) on each range, which starts reading
 its pages without waiting for them. madvise wants page-aligned addresses,
 and pages are 16 KiB on Apple silicon: each range is widened to the
 system's page size.
*>
fn void readahead(char[] data, ulong[] offsets, sz span)
{
	if (!offsets.len || !data.len) return;
	usz page = (usz)posix_page_size();
	if (page == 0 || (page & (page - 1)) != 0) page = READAHEAD_PAGE;
	@pool()
	{
		List{MemoryRange} ranges;
		ranges.init(tmem, offsets.len);
		readahead_ranges(data, offsets, span, &ranges);
		foreach (r : ranges)
		{
			// widened ranges may overlap: asking twice for a page is harmless
			usz start = (usz)r.address & ~(page - 1);
			usz end = (usz)r.address + r.bytes;
			(void)posix_madvise_raw((void*)start, end - start, MADV_WILLNEED);
		}
	};
}
