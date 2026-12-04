module bam_archive_roundtrip_tests;
import std::io, std::io::file, std::io::path;
import bam::formats;

<* Builds an archive for every general (non texture) target, reopens it and checks every file. *>
fn void every_target_round_trips() @test
{
	String dir = "build/roundtrip_test";
	(void)path::mkdir(dir, true);
	String[3] names = { "meshes\\armor\\iron.nif", "sound\\fx\\hit.wav", "readme.txt" };
	String[3] sources = { "build/roundtrip_test/a.nif", "build/roundtrip_test/b.wav", "build/roundtrip_test/c.txt" };
	char[4000] text;
	foreach (i, &c : text) *c = (char)('a' + i % 7);
	foreach (s : sources) file::save(s, &text)!!;

	Target[7] targets = { MORROWIND, OBLIVION, FALLOUT3_SKYRIM_LE, SKYRIM_SE, FO4_GENERAL, FO4NG_GENERAL, STARFIELD_GENERAL };
	foreach (t : targets)
	{
		foreach (bool embed : { false, true })
		{
			@pool()
			{
				String out = string::tformat("build/roundtrip_test/out_%d_%d.%s", (int)t, (int)embed, t.extension());
				Builder b;
				b.init({ .target = t, .compress = true, .level = 6, .embed_names = embed });
				defer b.free();
				foreach (i, n : names) b.add(n, sources[i])!!;
				b.layout()!!;
				b.begin(out)!!;
				for (sz i = 0; i < b.items.len(); i++)
				{
					Packed p = b.pack(i, tmem)!!;
					b.commit(i, &p)!!;
				}
				b.finish()!!;

				Archive* a = formats::open(out)!!;
				defer a.close();
				assert(a.len() == 3, "%s: %d entries", t.label(), a.len());
				foreach (i, &e : a.entries)
				{
					bool known = false;
					foreach (n : names) if (n == e.path) known = true;
					assert(known, "%s: unexpected path %s", t.label(), e.path);
					char[] data = a.read(tmem, i)!!;
					assert(data == &text, "%s: %s does not round trip", t.label(), e.path);
				}
			};
		}
	}
}
