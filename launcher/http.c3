<*
 HTTP GET: the GitHub API answer as text, and a file download with progress.
 Redirects (GitHub sends downloads on to its storage host) are followed.

 Windows: WinHTTP (part of Windows). Linux and macOS: the curl command, which
 macOS ships and nearly every Linux has, so the launcher needs no TLS library
 of its own.
*>
module bam::launcher::http;
import std::io, std::io::file, std::atomic;

faultdef BAD_URL, OFFLINE, RATE_LIMITED, NOT_FOUND, HTTP_ERROR, CANCELLED, TOO_LARGE, NO_CURL;

const String USER_AGENT = "Bethesda-Archive-Manager-Launcher";

<* Progress of a download, read by the window while a worker thread writes it. *>
struct Progress
{
	Atomic{long} received;
	Atomic{long} total;     // 0 until known
	Atomic{bool} cancel;
}

struct Url
{
	bool secure;
	String host;
	ushort port;
	String path;
}

<* https://host[:port]/path, or http:// (only for testing against a local server). *>
fn Url? parse_url(String url)
{
	Url u;
	String rest;
	if (url.starts_with("https://"))
	{
		u.secure = true;
		u.port = 443;
		rest = url[8..];
	}
	else if (url.starts_with("http://"))
	{
		u.port = 80;
		rest = url[7..];
	}
	else
	{
		return BAD_URL~;
	}
	sz slash = rest.index_of_char('/') ?? rest.len;
	String authority = rest[:slash];
	u.path = slash < rest.len ? rest[slash..] : "/";
	sz? colon = authority.index_of_char(':');
	if (try colon)
	{
		u.host = authority[:colon];
		u.port = authority[colon + 1..].to_ushort() ?? BAD_URL~!;
	}
	else
	{
		u.host = authority;
	}
	if (u.host.len == 0) return BAD_URL~;
	return u;
}


// ---------------------------------------------------------------- Windows: WinHTTP

module bam::launcher::http @feat(WIN32);
import std::io, std::io::file, std::atomic;

alias HInternet = void*;

extern fn HInternet win_http_open(WString agent, uint access_type, WString proxy, WString bypass, uint flags) @cname("WinHttpOpen");
extern fn HInternet win_http_connect(HInternet session, WString host, ushort port, uint reserved) @cname("WinHttpConnect");
extern fn HInternet win_http_open_request(HInternet connect, WString verb, WString object, WString version, WString referrer, WString* accept, uint flags) @cname("WinHttpOpenRequest");
extern fn CInt win_http_add_request_headers(HInternet request, WString headers, uint length, uint modifiers) @cname("WinHttpAddRequestHeaders");
extern fn CInt win_http_send_request(HInternet request, WString headers, uint length, void* optional, uint optional_length, uint total_length, uptr context) @cname("WinHttpSendRequest");
extern fn CInt win_http_receive_response(HInternet request, void* reserved) @cname("WinHttpReceiveResponse");
extern fn CInt win_http_query_headers(HInternet request, uint info_level, WString name, void* buffer, uint* buffer_length, uint* index) @cname("WinHttpQueryHeaders");
extern fn CInt win_http_read_data(HInternet request, void* buffer, uint to_read, uint* read) @cname("WinHttpReadData");
extern fn CInt win_http_set_timeouts(HInternet handle, CInt resolve, CInt connect, CInt send, CInt receive) @cname("WinHttpSetTimeouts");
extern fn CInt win_http_close_handle(HInternet handle) @cname("WinHttpCloseHandle");
extern fn uint get_last_error() @cname("GetLastError");

const uint ACCESS_TYPE_AUTOMATIC_PROXY = 4;   // the system's proxy settings (Windows 8.1+)
const uint FLAG_SECURE = 0x0080_0000;
const uint ADDREQ_FLAG_ADD = 0x2000_0000;
const uint QUERY_STATUS_CODE = 19;
const uint QUERY_CONTENT_LENGTH = 5;
const uint QUERY_FLAG_NUMBER = 0x2000_0000;
const uint QUERY_FLAG_NUMBER64 = 0x0800_0000;

struct Request
{
	HInternet session, connect, request;
}

fn void Request.close(&self)
{
	if (self.request) win_http_close_handle(self.request);
	if (self.connect) win_http_close_handle(self.connect);
	if (self.session) win_http_close_handle(self.session);
	*self = {};
}

<* What a WinHTTP failure means to the user: no connection, or something else. *>
fn fault last_failure()
{
	switch (get_last_error())
	{
		case 12002: // ERROR_WINHTTP_TIMEOUT
		case 12007: // ERROR_WINHTTP_NAME_NOT_RESOLVED
		case 12029: // ERROR_WINHTTP_CANNOT_CONNECT
		case 12030: // ERROR_WINHTTP_CONNECTION_ERROR
			return OFFLINE;
		default:
			return HTTP_ERROR;
	}
}

<* Sends a GET and waits for the status line; fails on anything but 200. *>
fn Request? get(String url, String accept, int receive_timeout_ms) => @pool()
{
	Url u = parse_url(url)!;
	Request r;
	defer catch r.close();
	r.session = win_http_open(USER_AGENT.to_temp_wstring()!, ACCESS_TYPE_AUTOMATIC_PROXY, null, null, 0);
	if (!r.session) return last_failure()~;
	win_http_set_timeouts(r.session, 5000, 5000, 5000, receive_timeout_ms);
	r.connect = win_http_connect(r.session, u.host.to_temp_wstring()!, u.port, 0);
	if (!r.connect) return last_failure()~;
	r.request = win_http_open_request(r.connect, "GET".to_temp_wstring()!, u.path.to_temp_wstring()!, null, null, null, u.secure ? FLAG_SECURE : 0);
	if (!r.request) return last_failure()~;
	String headers = string::tformat("Accept: %s\r\nX-GitHub-Api-Version: 2022-11-28\r\n", accept);
	win_http_add_request_headers(r.request, headers.to_temp_wstring()!, uint::max, ADDREQ_FLAG_ADD);
	if (!win_http_send_request(r.request, null, 0, null, 0, 0, 0)) return last_failure()~;
	if (!win_http_receive_response(r.request, null)) return last_failure()~;
	uint status;
	uint size = 4;
	if (!win_http_query_headers(r.request, QUERY_STATUS_CODE | QUERY_FLAG_NUMBER, null, &status, &size, null)) return last_failure()~;
	switch (status)
	{
		case 200: return r;
		case 403:
		case 429: return RATE_LIMITED~;   // GitHub's limit for API calls without a token: 60 an hour
		case 404: return NOT_FOUND~;
		default: return HTTP_ERROR~;
	}
}

fn long Request.content_length(&self)
{
	ulong n;
	uint size = 8;
	if (!win_http_query_headers(self.request, QUERY_CONTENT_LENGTH | QUERY_FLAG_NUMBER64, null, &n, &size, null)) return 0;
	return (long)n;
}

<* The body of a GET, as text (at most `limit` bytes). *>
fn String? get_text(Allocator allocator, String url, sz limit = 4 << 20) => @pool()
{
	Request r = get(url, "application/vnd.github+json", 10_000)!;
	defer r.close();
	DString out;
	out.init(tmem, 16 << 10);
	char[16 << 10] buf;
	while (true)
	{
		uint n;
		if (!win_http_read_data(r.request, &buf, buf.len, &n)) return last_failure()~;
		if (n == 0) break;
		out.append((String)buf[:n]);
		if (out.len() > limit) return TOO_LARGE~;
	}
	return out.copy_str(allocator);
}

<* Downloads `url` to `out_path`, reporting progress; a partial file is deleted. *>
fn void? download(String url, String out_path, Progress* progress)
{
	Request r = get(url, "application/octet-stream", 30_000)!;
	defer r.close();
	progress.total.store(r.content_length());
	File f = file::open(out_path, "wb")!;
	bool closed;
	defer catch
	{
		if (!closed) (void)f.close();
		(void)file::delete(out_path);
	}
	char[] buf = mem::alloc_array(char, 256 << 10);
	defer free(buf);
	while (true)
	{
		if (progress.cancel.load()) return CANCELLED~;
		uint n;
		if (!win_http_read_data(r.request, buf.ptr, (uint)buf.len, &n)) return last_failure()~;
		if (n == 0) break;
		f.write(buf[:n])!;
		progress.received.add((long)n);
	}
	closed = true;
	f.close()!;
}

// ---------------------------------------------------------------- Linux, macOS: curl

module bam::launcher::http @feat(!WIN32);
import std::io, std::io::file, std::atomic, std::os::process, std::collections::list, std::thread;

<* What a curl exit code means to the user: no connection, or something else. *>
fn fault curl_failure(CInt code)
{
	switch (code)
	{
		case 5:  // couldn't resolve the proxy
		case 6:  // couldn't resolve the host
		case 7:  // couldn't connect
		case 28: // timed out
		case 35: // TLS handshake failed
		case 52: // empty reply
		case 56: // connection reset
			return OFFLINE;
		default:
			return HTTP_ERROR;
	}
}

fn fault status_failure(int status)
{
	switch (status)
	{
		case 403:
		case 429: return RATE_LIMITED;   // GitHub's limit for API calls without a token: 60 an hour
		case 404: return NOT_FOUND;
		default: return HTTP_ERROR;
	}
}

<*
 The curl command for a GET of `url`: silent but for errors, following
 redirects, the HTTP status written last (-w) on a line of its own.
*>
fn String[] curl_command(String url, String accept, int max_seconds, String out_path) => @pool()
{
	List{String} cmd;
	cmd.init(mem);
	String[*] fixed = { "curl", "--silent", "--show-error", "--location", "--proto", "=https,http", "--connect-timeout", "10" };
	foreach (a : fixed) cmd.push(a.copy(mem));
	cmd.push("--max-time".copy(mem));
	cmd.push(string::format(mem, "%d", max_seconds));
	cmd.push("--user-agent".copy(mem));
	cmd.push(USER_AGENT.copy(mem));
	cmd.push("--header".copy(mem));
	cmd.push(string::format(mem, "Accept: %s", accept));
	cmd.push("--header".copy(mem));
	cmd.push("X-GitHub-Api-Version: 2022-11-28".copy(mem));
	cmd.push("--write-out".copy(mem));
	cmd.push("\n%{http_code}".copy(mem));
	if (out_path.len)
	{
		cmd.push("--output".copy(mem));
		cmd.push(out_path.copy(mem));
	}
	cmd.push(url.copy(mem));
	return cmd.to_array(mem);
}

fn void free_command(String[] cmd)
{
	foreach (a : cmd) free(a.ptr);
	free(cmd.ptr);
}

<* The HTTP status curl wrote last (-w), and the text before it: the body when no --output. *>
fn int split_status(String text, String* body)
{
	sz? nl = text.rindex_of_char('\n');
	if (catch nl)
	{
		*body = "";
		return text.trim().to_int() ?? 0;
	}
	*body = text[:nl];
	return text[nl + 1..].trim().to_int() ?? 0;
}

<* Runs curl to its end, its output kept (at most `limit` bytes); fails on anything but 200. *>
fn String? run_curl(Allocator allocator, String[] cmd, sz limit) => @pool()
{
	Process? p = process::spawn(cmd, SpawnOptions.INHERIT_ENV);
	if (catch p) return NO_CURL~;
	defer (void)p.destroy();
	DString out;
	out.init(tmem, 16 << 10);
	char[16 << 10] buf;
	while (true)
	{
		sz? n = p.read_stdout(&buf, buf.len);
		if (catch n) break;
		if (n == 0) break;
		if (out.len() <= limit) out.append((String)buf[:n]);   // read on to the end, so curl isn't left blocked
	}
	CInt code = p.join() ?? 1;
	if (code == 127) return NO_CURL~;   // the shell's "command not found" (posix_spawnp gives it too)
	if (code != 0) return curl_failure(code)~;
	if (out.len() > limit + 8) return TOO_LARGE~;
	String body;
	int status = split_status(out.str_view(), &body);
	if (status != 200) return status_failure(status)~;
	return body.copy(allocator);
}

<* The body of a GET, as text (at most `limit` bytes). *>
fn String? get_text(Allocator allocator, String url, sz limit = 4 << 20)
{
	parse_url(url)!;
	String[] cmd = curl_command(url, "application/vnd.github+json", 20, "");
	defer free_command(cmd);
	return run_curl(allocator, cmd, limit);
}

<*
 Downloads `url` to `out_path`, reporting progress (the size of the file so
 far: curl writes it as it comes); a partial file is deleted.
*>
fn void? download(String url, String out_path, Progress* progress)
{
	parse_url(url)!;
	String[] cmd = curl_command(url, "application/octet-stream", 3600, out_path);
	defer free_command(cmd);
	Process? p = process::spawn(cmd, SpawnOptions.INHERIT_ENV);
	if (catch p) return NO_CURL~;
	defer (void)p.destroy();
	defer catch (void)file::delete(out_path);
	while (p.is_running() ?? false)
	{
		if (progress.cancel.load())
		{
			(void)p.terminate();
			(void)p.join();
			return CANCELLED~;
		}
		progress.received.store(file::get_size(out_path) ?? 0);
		(void)thread::sleep_ms(100);
	}
	CInt code = p.join() ?? 1;
	if (code == 127) return NO_CURL~;
	if (code != 0) return curl_failure(code)~;
	char[64] buf;
	sz n = p.read_stdout(&buf, buf.len) ?? 0;
	String body;
	int status = split_status((String)buf[:n], &body);
	if (status != 200) return status_failure(status)~;
	progress.received.store(file::get_size(out_path) ?? 0);
}
