module bam_readahead_tests;
import std::collections::list;
import bam::formats;

<* The pages asked for ahead of opening a BSA: aligned, neighbours merged, nothing past the end. *>
fn void readahead_ranges_merge_and_clip() @test
{
	char[] buf = mem::new_array(char, 6 * 4096);
	defer free(buf);
	// a page-aligned window, like the start of a mapped file
	usz pad = (4096 - (usz)buf.ptr % 4096) % 4096;
	char[] data = buf[(sz)pad:20000];
	usz base = (usz)data.ptr;

	ulong[*] offsets = { 10, 20, 4094, 5000, 9000, 4100, 19998, 100000 };
	List{MemoryRange} ranges;
	ranges.init(mem);
	defer ranges.free();
	formats::readahead_ranges(data, &offsets, 4, &ranges);

	assert(ranges.len() == 4, "%d ranges", ranges.len());
	// 10, 20, 4094 and 5000 touch the first two pages: one range
	assert((usz)ranges[0].address == base && ranges[0].bytes == 5004, "first: %d bytes", ranges[0].bytes);
	assert((usz)ranges[1].address == base + 8192 && ranges[1].bytes == 812);
	// out of order: a new range, not merged backwards
	assert((usz)ranges[2].address == base + 4096 && ranges[2].bytes == 8);
	// clipped to the end of the data; the offset past the end is skipped
	assert((usz)ranges[3].address == base + 16384 && ranges[3].bytes == 20000 - 16384);
}

<* No offsets, no ranges. *>
fn void readahead_ranges_empty() @test
{
	char[64] data;
	List{MemoryRange} ranges;
	ranges.init(mem);
	defer ranges.free();
	formats::readahead_ranges(&data, {}, 4, &ranges);
	assert(ranges.len() == 0);
	// and the read-ahead itself takes empty input
	formats::readahead(&data, {}, 4);
}
