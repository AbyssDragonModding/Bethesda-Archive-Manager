<*
 Rich, human friendly error reports.

 Every fault the application shows to the user goes through describe(),
 which captures where it was raised (File / Function / Line), classifies the
 fault, and suggests what the user can do about it. Errors are also appended
 to the session log.
*>
module bam::diagnostics;
import std::io, std::io::file, std::io::path, std::os::env, std::thread, std::time, std::time::datetime;
import bam::formats, bam::formats::codec, bam::formats::dds, bam::core::project;

enum ErrorClass : char
{
	FILE_ACCESS,
	DISK,
	ARCHIVE_FORMAT,
	COMPRESSION,
	TEXTURE,
	BUILD,
	MEMORY,
	INTERNAL,
}

struct ErrorReport
{
	fault code;
	ErrorClass class;
	String title;
	String summary;      // what happened, in plain words
	String subject;      // the file / archive concerned
	String remediation;  // what to try
	String file;
	String func;
	int line;
}

fn ErrorClass classify(fault f)
{
	switch (f)
	{
		case io::FILE_NOT_FOUND:
		case io::PATH_COULD_NOT_BE_FOUND:
		case io::NO_PERMISSION:
		case io::FILE_IS_DIR:
		case io::FILE_NOT_DIR:
		case io::READ_ONLY:
		case io::BUSY:
		case io::FILE_CANNOT_DELETE:
		case io::NAME_TOO_LONG:
		case io::PARENT_DIR_MISSING:
			return FILE_ACCESS;
		case io::OUT_OF_SPACE:
		case io::INCOMPLETE_WRITE:
			return DISK;
		case formats::NOT_AN_ARCHIVE:
		case formats::UNSUPPORTED_VERSION:
		case formats::CORRUPT_ARCHIVE:
		case formats::ENTRY_OUT_OF_RANGE:
		case formats::EMPTY_ARCHIVE:
			return ARCHIVE_FORMAT;
		case codec::CORRUPT_STREAM:
		case codec::UNSUPPORTED_STREAM:
		case codec::SIZE_MISMATCH:
			return COMPRESSION;
		case dds::NOT_A_DDS:
		case dds::UNSUPPORTED_DDS:
			return TEXTURE;
		case formats::ARCHIVE_TOO_LARGE:
		case formats::NOTHING_TO_BUILD:
		case formats::WRONG_FILE_TYPE:
		case formats::NAME_TOO_LONG:
		case project::BAD_PROJECT:
			return BUILD;
		case mem::OUT_OF_MEMORY:
			return MEMORY;
		default:
			return INTERNAL;
	}
}

fn String describe_fault(fault f)
{
	switch (f)
	{
		case io::FILE_NOT_FOUND: return "The file or folder could not be found.";
		case io::PATH_COULD_NOT_BE_FOUND: return "Part of the path does not exist.";
		case io::NO_PERMISSION: return "Access was denied by the operating system.";
		case io::READ_ONLY: return "The destination is read-only.";
		case io::BUSY: return "The file is in use by another program.";
		case io::OUT_OF_SPACE: return "The disk is full.";
		case io::NAME_TOO_LONG: return "A path is longer than the system allows.";
		case formats::NOT_AN_ARCHIVE: return "This file is not a Bethesda archive (no BSA or BTDX signature).";
		case formats::UNSUPPORTED_VERSION: return "The archive uses a version or variant this tool does not read.";
		case formats::CORRUPT_ARCHIVE: return "The archive's directory points outside the file: it is truncated or damaged.";
		case formats::ARCHIVE_TOO_LARGE: return "The archive would be larger than its format allows (4 GB for BSA).";
		case formats::NOTHING_TO_BUILD: return "No files are selected for the archive.";
		case formats::WRONG_FILE_TYPE: return "Texture archives can only contain .dds files.";
		case formats::NAME_TOO_LONG: return "A file or folder name is longer than 255 characters.";
		case codec::CORRUPT_STREAM: return "Compressed data could not be decoded.";
		case codec::UNSUPPORTED_STREAM: return "The compressed data uses an option this tool does not support.";
		case codec::SIZE_MISMATCH: return "Decompressed data does not have the size recorded in the archive.";
		case dds::NOT_A_DDS: return "The texture is not a valid DDS file.";
		case dds::UNSUPPORTED_DDS: return "The DDS pixel format is not supported in BA2 texture archives.";
		case project::BAD_PROJECT: return "The project file could not be understood.";
		case mem::OUT_OF_MEMORY: return "The system ran out of memory.";
		default: return "An unexpected error occurred.";
	}
}

fn String remediation_for(ErrorClass c)
{
	switch (c)
	{
		case FILE_ACCESS:
			return "• Check that the path exists and is spelled correctly.\n• Close programs that may lock the file (the game, a mod manager).\n• For folders under Program Files, run as administrator or extract elsewhere.";
		case DISK:
			return "• Free disk space on the destination drive.\n• Choose another output folder.";
		case ARCHIVE_FORMAT:
			return "• Verify the game files (Steam: Properties › Installed Files › Verify).\n• Re-download the mod that installed this archive.\n• Make sure the file is a .bsa or .ba2 from a supported game.";
		case COMPRESSION:
			return "• The archive data is damaged: verify or re-download it.\n• Try extracting other files: only this entry may be affected.";
		case TEXTURE:
			return "• Re-save the texture with a DDS exporter (BC1/BC3/BC5/BC7 or BGRA8).\n• Use a General (GNRL) archive for non-texture files.";
		case BUILD:
			return "• Check the files included in the project.\n• Split very large content across several archives.\n• Use a General archive for files that are not textures.";
		case MEMORY:
			return "• Close other programs and retry.\n• Extract fewer files at once.";
		case INTERNAL:
			return "• Retry the operation.\n• If it keeps failing, send the log file (Help › Open Log Folder) with a bug report.";
	}
}

fn String title_for(ErrorClass c)
{
	switch (c)
	{
		case FILE_ACCESS: return "File Access Error";
		case DISK: return "Disk Error";
		case ARCHIVE_FORMAT: return "Archive Format Error";
		case COMPRESSION: return "Decompression Error";
		case TEXTURE: return "Texture Error";
		case BUILD: return "Archive Build Error";
		case MEMORY: return "Out of Memory";
		case INTERNAL: return "Unexpected Error";
	}
}

<* Builds a report for a fault, capturing the location of the caller. *>
macro ErrorReport @report(fault f, String subject)
{
	return describe(f, subject, $$FILE, $$FUNC, $$LINE);
}

fn ErrorReport describe(fault f, String subject, String file, String func, int line)
{
	ErrorClass c = classify(f);
	return {
		.code = f,
		.class = c,
		.title = title_for(c),
		.summary = describe_fault(f),
		.subject = subject,
		.remediation = remediation_for(c),
		.file = file,
		.func = func,
		.line = line,
	};
}

<* The text of the debugging section of the error dialog. *>
fn String ErrorReport.debug_text(&self, Allocator allocator)
{
	return string::format(allocator, "Code: %s\nFile: %s\nFunction: %s\nLine: %d", self.code, self.file, self.func, self.line);
}

fn String ErrorReport.to_text(&self, Allocator allocator)
{
	return string::format(allocator, "%s\n\n%s\n%s\n\nSuggested fixes:\n%s\n\n%s",
		self.title, self.summary, self.subject, self.remediation, self.debug_text(tmem));
}

// ---------------------------------------------------------------- session log

Mutex log_lock @private;
bool log_ready @private;
String log_dir_path @private;

<* Folder of the logs and crash reports, created on demand. *>
fn String log_dir()
{
	if (log_dir_path.len) return log_dir_path;
	String base;
	$switch:
		$case env::WIN32:
			base = env::get_var(mem, "LOCALAPPDATA") ?? ".";
			log_dir_path = formats::path_join(mem, base, "BethesdaArchiveManager/logs");
		$case env::DARWIN:
			base = env::get_var(mem, "HOME") ?? ".";
			log_dir_path = formats::path_join(mem, base, "Library/Logs/BethesdaArchiveManager");
		$default:
			base = env::get_var(mem, "XDG_STATE_HOME") ?? string::format(mem, "%s/.local/state", env::get_var(mem, "HOME") ?? ".");
			log_dir_path = formats::path_join(mem, base, "bethesda-archive-manager");
	$endswitch
	(void)path::mkdir(log_dir_path, true);
	return log_dir_path;
}

fn void init_log()
{
	if (log_ready) return;
	(void)log_lock.init();
	log_ready = true;
	log_info("session started");
}

fn void write_log(String level, String text) @private
{
	if (!log_ready) return;
	log_lock.lock();
	defer log_lock.unlock();
	@pool()
	{
		String p = formats::path_join(tmem, log_dir(), "bam.log");
		File? f = file::open(p, "ab");
		if (catch f) return;
		defer (void)f.close();
		DateTime now = datetime::now();
		(void)io::fprintfn(&f, "%04d-%02d-%02d %02d:%02d:%02d [%s] %s", now.year, (int)now.month + 1, now.day, now.hour, now.min, now.sec, level, text);
	};
}

fn void log_info(String text) => write_log("info", text);

fn void log_error(fault f, String subject, String file = $$FILE, String func = $$FUNC, int line = $$LINE)
{
	@pool()
	{
		write_log("error", string::tformat("%s: %s (%s) at %s:%d %s", f, subject, describe_fault(f), file, line, func));
	};
}
