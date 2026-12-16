<*
 Bethesda Archive Manager — entry point.

   bam                                         start the GUI
   bam <archive>                               start the GUI and open an archive
   bam --list <archive>                        print the contents
   bam --extract <archive>... <out-dir> [--workers]  extract everything (in worker processes)
   bam --build <folder> <out-file> <TARGET>    pack a folder (TARGET: SKYRIM_SE, FO4_GENERAL, ...)
   bam --games                                 print the detected games
   bam --export-model <file.nif> <out-dir> <obj|fbx>
   bam --export-model <archive> <part of a path> <out-dir> <obj|fbx>
                                               write models as OBJ or FBX with their textures (PNG)
   bam --convert-texture <in> <out> <GAME> [--downscale 50|25|12.5] [--resample FILTER] [--ai fast|quality] [--as <path>]
                                               run one .dds through the texture processing
   bam --worker-extract <out> <list>           (internal: worker process)
*>
module bam;
import std::io, std::time, std::thread, std::collections::list;
import bam::formats, bam::core::jobs, bam::core::threading, bam::core::detection, bam::core::settings, bam::core::project;
import bam::diagnostics, bam::gui, bam::platform, bam::textures, bam::meshes;
import std::io::file, std::time::clock;
import bam::formats::dds;

excuse BAD_OPTION;

<*
 The winmain attribute links the app as a Windows GUI program (no console window). On
 Windows the arguments are read again from the full command line, program
 name included, so that args[0] / args[1] mean the same everywhere (see
 platform::command_line_args). Everywhere args[0] becomes the exe's full path.
*>
fn int main(String[] args) @winmain
{
	return start(platform::command_line_args(mem, args));
}

fn int start(String[] args) @private
{
	if (args.len >= 4 && args[1] == "--worker-extract")
	{
		return jobs::run_worker(args[2], args[3]);
	}
	if (args.len >= 2 && args[1].starts_with("--")) platform::use_parent_console();
	diagnostics::install_crash_handler();
	if (args.len >= 2 && args[1] == "--check-ui") return gui::check_ui();
	if (args.len >= 2 && args[1].starts_with("--"))
	{
		return run_cli(args);
	}
	return gui::run(args);
}

fn void print_usage() @private
{
	io::printn("Bethesda Archive Manager " +++ diagnostics::APP_VERSION);
	io::printn("  bam                                       start the GUI");
	io::printn("  bam --list <archive>                      list the files of an archive");
	io::printn("  bam --extract <archive>... <out-dir> [--workers]  extract every file (in worker processes)");
	io::printn("  bam --build <folder> <out-file> <TARGET> [--one-archive]  pack a folder, split like CAO (textures in their own archive)");
	io::printn("  bam --games                               show the detected games");
	io::printn("  bam --convert-texture <in.dds> <out.dds> <GAME> [texture options] [--as <archive path>]");
	io::printn("      texture options: --downscale 50|25|12.5  --resample FILTER  --filter FILTER  --rule KIND=FORMAT  --no-separate-alpha  --convert-all");
	io::printn("      --resample is the downscale's filter, --filter the mipmaps' (default MITCHELL for both)");
	io::printn("      --ai fast|quality  --ai-scale 2|4  --ai-alpha ai|lanczos  upscale with AI on the GPU (NVIDIA RTX) instead of downscaling");
	io::print("  FILTER:");
	foreach (f : Filter::values) io::printf(" %s", f.key);
	io::printn();
	io::printn("  bam --build <folder> <out-file> <TARGET> --textures [GAME] [texture options]  process the .dds files first");
	io::print("  GAME:");
	foreach (g : TexGame::values) io::printf(" %s", g.description);
	io::printn();
	io::print("  TARGET:");
	foreach (t : Target::values) io::printf(" %s", t.description);
	io::printn();
}

fn int report(fault err, String subject) @private
{
	ErrorReport r = diagnostics::describe(err, subject, $$FILE, $$FUNC, $$LINE);
	io::eprintfn("%s: %s\n  %s\n%s", r.title, subject, r.summary, r.remediation);
	return 1;
}

fn int run_cli(String[] args) @private
{
	switch (args[1])
	{
		case "--list":
			if (args.len < 3) break;
			Archive*? a = formats::open(args[2]);
			if (catch err = a) return report(err, args[2]);
			defer a.close();
			io::printfn("%s  %s  %s  %d files  codec %s", args[2], a.kind.label(), a.version_label(), a.len(), a.codec);
			foreach (&e : a.entries)
			{
				io::printfn("%10d %10d %s %s", e.size, e.packed_size, e.compressed ? "z" : " ", e.path);
			}
			return 0;
		case "--extract":
			// --extract <archive>... <out-dir> [--workers]
			bool workers = args[^1] == "--workers";
			String[] names = args[2 .. ^(workers ? 2 : 1)];
			if (names.len < 2) break;
			String out_dir = names[^1];
			names = names[:^1];
			List{Archive*} archives;
			archives.init(mem);
			defer
			{
				foreach (a : archives) a.close();
				archives.free();
			}
			List{ExtractItem} all;
			all.init(mem);
			defer all.free();
			foreach (name : names)
			{
				Archive*? a = formats::open(name);
				if (catch err = a) return report(err, name);
				archives.push(a);
				@pool()
				{
					all.push_all(jobs::all_items(a, tmem));
				};
			}
			Job* job = jobs::start_extract(all.array_view(), out_dir, workers, args[0]);
			return wait_job(job);
		case "--build":
			if (args.len < 5) break;
			Project p;
			p.init();
			defer p.free();
			bool found;
			foreach (t : Target::values)
			{
				if (t.description == args[4])
				{
					p.options.target = t;
					found = true;
				}
			}
			if (!found) break;
			p.options.embed_names = false;
			// [--one-archive]: everything in <out-file>, flags as given (the 1.2.2 way)
			if (args.len > 5 && args[5] == "--one-archive")
			{
				p.options.split_textures = false;
				p.options.auto_flags = false;
				String[] rest = mem::talloc_array(String, args.len - 1);
				rest[:5] = args[:5];
				rest[5..] = args[6..];
				args = rest;
			}
			if (catch err = p.stage_folder(args[2])) return report(err, args[2]);
			// [--textures [GAME] [texture options]]
			TextureSettings tex;
			bool with_textures = args.len > 5 && args[5] == "--textures";
			if (with_textures)
			{
				String[] rest = args[6..];
				String game = textures::game_for_target(p.options.target).description;
				if (rest.len && !rest[0].starts_with("--"))
				{
					game = rest[0];
					rest = rest[1..];
				}
				TextureSettings? ts = texture_options(game, rest);
				if (catch ts) break;
				tex = ts;
			}
			Job*? job = jobs::start_build(&p, args[3], with_textures ? &tex : null);
			if (catch err = job) return report(err, args[3]);
			return wait_job(job);
		case "--convert-texture":
			if (args.len < 5) break;
			TextureSettings? ts = texture_options(args[4], args[5..]);
			if (catch ts) break;
			String as_path = args[2];
			for (sz i = 5; i + 1 < args.len; i++) if (args[i] == "--as") as_path = args[i + 1];
			char[]? raw = file::load(mem, args[2]);
			if (catch err = raw) return report(err, args[2]);
			defer free(raw.ptr);
			Clock started = clock::now();
			Processed? r = textures::process(formats::normalize_path(tmem, as_path), raw, &ts, mem);
			if (catch err = r) return report(err, args[2]);
			double ms = (double)(long)started.to_now() / 1e6;
			switch (r.outcome)
			{
				case CONVERTED:
					if (catch err = file::save(args[3], r.data)) return report(err, args[3]);
					DdsInfo info = dds::parse(r.data)!!;
					io::printfn("%s: %s → %s %dx%d, %d mips, %d bytes (%.0f ms)", args[2], r.kind.label(), dds::format_name(info.dxgi), info.width, info.height, info.mips, r.data.len, ms);
					free(r.data.ptr);
				case UNCHANGED:
					if (catch err = file::save(args[3], raw)) return report(err, args[3]);
					io::printfn("%s: %s, already as wanted (copied)", args[2], r.kind.label());
				case SKIPPED:
					io::printfn("%s: skipped, %s", args[2], r.reason);
			}
			return 0;
		case "--export-model":
			// --export-model <file.nif> <out-dir> <obj|fbx>
			// --export-model <archive> <part of a path> <out-dir> <obj|fbx>: every .nif whose path holds it
			if (args.len < 5) break;
			ModelFormat format = args[^1].to_lower_tcopy() == "fbx" ? FBX : OBJ;
			String out_dir = args[^2];
			ExportNames names;
			names.init(mem);
			defer names.free();
			if (args[2].to_lower_tcopy().ends_with(".nif"))
			{
				char[]? nif = file::load(mem, args[2]);
				if (catch err = nif) return report(err, args[2]);
				defer free(nif.ptr);
				// the Data folder: what comes before "meshes\"
				String lower = args[2].to_lower_tcopy();
				char[] c = (char[])lower;
				foreach (&ch : c) if (*ch == '/') *ch = '\\';
				sz? at = lower.rindex_of("\\meshes\\");
				String data_dir = "";
				if (try at) data_dir = args[2][:at];
				uint? found = meshes::export_file(nif, meshes::export_name(args[2]), data_dir, null, out_dir, format, &names);
				if (catch err = found) return report(err, args[2]);
				io::printfn("%s: %d textures", args[2], found);
				return 0;
			}
			if (args.len < 6) break;
			Archive*? a = formats::open(args[2]);
			if (catch err = a) return report(err, args[2]);
			defer a.close();
			String data_dir = args[2];
			for (sz i = data_dir.len; i > 0; i--)
			{
				if (data_dir[i - 1] != '\\' && data_dir[i - 1] != '/') continue;
				data_dir = data_dir[:i - 1];
				break;
			}
			String want = args[3].to_lower_tcopy();
			int done;
			int failed;
			foreach (i, &e : a.entries)
			{
				String lower = e.path.to_lower_tcopy();
				if (!lower.ends_with(".nif") || !lower.contains(want)) continue;
				@pool()
				{
					char[]? nif = a.read(tmem, i);
					uint? found;
					if (try nif) found = meshes::export_file(nif, meshes::export_name(e.path), data_dir, a, out_dir, format, &names);
					if (catch err = nif) found = err~;
					if (catch err = found)
					{
						io::printfn("%s: failed, %s", e.path, meshes::describe(err));
						failed++;
					}
					else
					{
						io::printfn("%s: %d textures", e.path, found);
						done++;
					}
				};
			}
			io::printfn("%d exported, %d failed, %d textures written", done, failed, names.written);
			return failed ? 1 : 0;
		case "--decode-texture":
			// (tests) the first level of a .dds as raw RGBA8, to compare with other decoders
			if (args.len < 4) break;
			char[]? raw = file::load(mem, args[2]);
			if (catch err = raw) return report(err, args[2]);
			DdsInfo? info = dds::parse(raw);
			if (catch err = info) return report(err, args[2]);
			Image? img = textures::decode(info.dxgi, raw[info.header_size..], info.width, info.height, mem);
			if (catch err = img) return report(err, args[2]);
			if (catch err = file::save(args[3], img.px)) return report(err, args[3]);
			io::printfn("%s %dx%d", dds::format_name(info.dxgi), info.width, info.height);
			return 0;
		case "--games":
			// the list the app shows (settings.toml), with what detection finds when the app would look
			UserSettings user = settings::load(mem, settings::folder(mem, args[0]));
			List{DetectedGame} games;
			games.init(mem);
			detection::open_saved_games(mem, &games, user.games.array_view());
			if (!user.exists || user.auto_detect)
			{
				List{DetectedGame} found = detection::detect_all(mem);
				detection::merge_games(&games, &found);
			}
			foreach (&g : games)
			{
				io::printfn("%s  [%s]  (%s)  %d archives", g.def.title, detection::STORE_NAMES[g.store.ordinal], g.data_dir, g.archives.len());
				foreach (&r : g.archives) io::printfn("    %s  %d MB", r.name, r.size / (1024 * 1024));
			}
			if (!games.len()) io::printn("No supported game found.");
			return 0;
		default:
			break;
	}
	print_usage();
	return 2;
}

<* Texture settings from the command line: a GAME, then the texture options of print_usage. *>
fn TextureSettings? texture_options(String game, String[] rest) @private
{
	TextureSettings? s = BAD_OPTION~;
	foreach (g : TexGame::values)
	{
		if (g.description == game) s = textures::defaults_for(g);
	}
	TextureSettings ts = s!;
	for (sz i = 0; i < rest.len; i++)
	{
		String opt = rest[i];
		if (opt == "--no-separate-alpha")
		{
			ts.separate_alpha = false;
			continue;
		}
		if (opt == "--convert-all")
		{
			ts.keep_compatible = false;
			continue;
		}
		if (i + 1 >= rest.len) break;
		i++;
		switch (opt)
		{
			case "--downscale":
				switch (rest[i])
				{
					case "50": ts.downscale = 1;
					case "25": ts.downscale = 2;
					case "12.5": ts.downscale = 3;
					default: return BAD_OPTION~;
				}
			case "--rule":
				// KIND=FORMAT, e.g. DIFFUSE=BC7
				String[] kv = rest[i].tsplit("=");
				if (kv.len != 2) return BAD_OPTION~;
				bool found;
				foreach (k : MapKind::values)
				{
					if (k.description != kv[0]) continue;
					foreach (f : TexFormat::values)
					{
						if (f.description != kv[1]) continue;
						ts.rules[k.ordinal].format = f;
						found = true;
					}
				}
				if (!found) return BAD_OPTION~;
			case "--filter":
				Filter? f = textures::filter_from_name(rest[i]);
				if (catch f) return BAD_OPTION~;
				ts.filter = f;
			case "--resample":
				Filter? f = textures::filter_from_name(rest[i]);
				if (catch f) return BAD_OPTION~;
				ts.downscale_filter = f;
			case "--ai":
				switch (rest[i])
				{
					case "fast": ts.ai.model = FAST;
					case "quality": ts.ai.model = QUALITY;
					default: return BAD_OPTION~;
				}
				ts.ai.on = true;
			case "--ai-scale":
				switch (rest[i])
				{
					case "2": ts.ai.scale = 2;
					case "4": ts.ai.scale = 4;
					default: return BAD_OPTION~;
				}
			case "--ai-alpha":
				switch (rest[i])
				{
					case "ai": ts.ai.alpha = AI;
					case "lanczos": ts.ai.alpha = LANCZOS;
					default: return BAD_OPTION~;
				}
			default:
				break;
		}
	}
	return ts;
}

fn int wait_job(Job* job) @private
{
	defer job.free();
	long last = -1;
	while (job.is_running())
	{
		(void)thread::sleep_ms(200);
		long done = job.done.load();
		if (done != last)
		{
			bool textures = job.phase.load() == (int)BuildPhase.TEXTURES;
			io::printf("\r%s%d / %d  (%.0f%% CPU)   ", textures ? "textures " : "", done, job.total.load(), threading::pool().cpu_usage());
			last = done;
		}
	}
	io::printfn("\r%d / %d done in %.2fs, %d errors          ", job.done.load(), job.total.load(), job.seconds, job.errors.load());
	if (job.process_textures)
	{
		io::printfn("textures: %d converted, %d already as wanted, %d kept as they are (see the log)",
			job.tex_converted.load(), job.tex_unchanged.load(), job.tex_skipped.load());
	}
	if (job.first_error)
	{
		ErrorReport r = diagnostics::describe(job.first_error, job.first_error_item, job.first_error_file, job.first_error_func, job.first_error_line);
		io::eprintfn("%s: %s\n  %s\n%s", r.title, r.subject, r.summary, r.remediation);
	}
	return job.get_state() == DONE ? 0 : 1;
}
