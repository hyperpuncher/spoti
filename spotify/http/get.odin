package http

import diagnostic "../../diagnostic"
import "base:runtime"
import c "core:c/libc"
import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import curl "vendor:curl"

Options :: struct {
	bearer:      string, // empty for unauthenticated reads; never forward account tokens
	accept:      string, // optional Accept header, e.g. "application/json"
	method:      string, // PUT or DELETE with an empty body; empty keeps GET/POST
	limit:       int,
	retry_after: ^int, // optional Retry-After seconds from a 429
	cancel:      ^bool, // optional worker cancellation, observed by curl during transfer
}

// Header metadata one curl header callback collects (Retry-After on 429, ETag on downloads).
Header_Capture :: struct {
	retry_after: ^int,
	etag:        ^string,
}

read_headers :: proc "c" (input: [^]u8, size, count: c.size_t, user: rawptr) -> c.size_t {
	context = runtime.default_context()
	if count > 0 && size > 8192 / count {return 0}
	length := size * count
	capture := (^Header_Capture)(user)
	line := strings.trim_space(string(input[:length]))
	if strings.has_prefix(line, "HTTP/") {
		if capture.retry_after != nil {capture.retry_after^ = 0}
		if capture.etag != nil {
			delete(capture.etag^)
			capture.etag^ = ""
		}
		return length
	}
	if capture.retry_after != nil &&
	   len(line) >= 12 &&
	   strings.equal_fold(line[:12], "Retry-After:") {
		if seconds, valid := range_number(strings.trim_space(line[12:])); valid {
			capture.retry_after^ = seconds
		}
	}
	if capture.etag != nil && len(line) >= 5 && strings.equal_fold(line[:5], "ETag:") {
		value := strings.trim_space(line[5:])
		if len(value) > 0 && len(value) <= 128 {
			delete(capture.etag^)
			capture.etag^ = strings.clone(value)
		}
	}
	return length
}

range_number :: proc(value: string) -> (number: int, ok: bool) {
	if len(value) == 0 {return}
	for char in value {
		if char < '0' || char > '9' {return 0, false}
		digit := int(char - '0')
		if number > (max(int) - digit) / 10 {return 0, false}
		number = number * 10 + digit
	}
	return number, true
}

Response_Buffer :: struct {
	bytes: [dynamic]u8,
	limit: int,
}

transfer_progress :: proc "c" (
	user: rawptr,
	download_total, downloaded, upload_total, uploaded: i64,
) -> c.int {
	return sync.atomic_load((^bool)(user)) ? 1 : 0
}

curl_once: sync.Once
curl_ready: bool
web_api_resume_ns: i64

// The Web API quota is shared by reads and writes, not by covers or AP calls.
// Keep the deadline atomic because the worker writes it and the UI reads it.
web_api_resume_at :: proc() -> time.Time {
	return time.from_nanoseconds(sync.atomic_load(&web_api_resume_ns))
}

// Restore saved deadlines before workers start; later responses can only extend them.
web_api_defer_until :: proc(at: time.Time) {
	deadline := time.time_to_unix_nano(at)
	current := sync.atomic_load(&web_api_resume_ns)
	for current < deadline {
		previous, changed := sync.atomic_compare_exchange_weak(
			&web_api_resume_ns,
			current,
			deadline,
		)
		if changed {return}
		current = previous
	}
}

// Only a documented, recognised reason may reach diagnostics. Never log body text.
web_api_limit_reason :: proc(body: []u8) -> string {
	response: struct {
		error: struct {
			reason: string,
		},
	}
	if json.unmarshal(body, &response, allocator = context.temp_allocator) == nil &&
	   response.error.reason == "QUOTA_EXCEEDED" {return "quota-exceeded"}
	return "unknown"
}

init_curl :: proc() {
	curl_ready = curl.global_init(curl.GLOBAL_DEFAULT) == .E_OK
}

write_response :: proc "c" (input: [^]u8, size, count: c.size_t, user: rawptr) -> c.size_t {
	context = runtime.default_context()
	state := (^Response_Buffer)(user)
	if count > 0 && size > c.size_t(state.limit - len(state.bytes)) / count {return 0}
	length := size * count
	append(&state.bytes, ..input[:length])
	return length
}

// One bounded HTTPS GET. Responses are returned even for non-2xx status so
// callers can diagnose a rejected grant without ever printing response bodies.
// Caller must delete the returned bytes; URLs can contain signed CDN secrets.
get :: proc(
	address: string,
	options: Options = {},
	reuse: rawptr = nil,
) -> (
	body: [dynamic]u8,
	status: int,
	ok: bool,
) {
	return request(address, options, reuse = reuse)
}

// Authenticated player and library writes: PUT, POST and DELETE with an
// empty body. The method is restricted to the verbs the app needs.
write :: proc(
	method, address: string,
	options: Options = {},
	reuse: rawptr = nil,
) -> (
	status: int,
	ok: bool,
) {
	if method != "PUT" && method != "POST" && method != "DELETE" {return 0, false}
	opts := options
	opts.method = method
	body, code, sent := request(address, opts, reuse = reuse)
	delete(body)
	return code, sent
}

// OAuth uses the same curl lifetime and bounded response handling as GETs.
post_form :: proc(
	address, form: string,
	reuse: rawptr = nil,
) -> (
	body: [dynamic]u8,
	status: int,
	ok: bool,
) {
	if len(form) == 0 {return nil, 0, false}
	return request(address, {limit = 64 * 1024}, form, 20, reuse = reuse)
}

// Upload sizes are explicit, including NUL bytes in protobuf payloads.
protobuf_request :: proc(
	method, address: string,
	body: []u8,
	options: Options = {},
	reuse: rawptr = nil,
) -> (
	response: [dynamic]u8,
	status: int,
	ok: bool,
) {
	if method != "POST" && method != "PUT" || method == "POST" && len(body) == 0 {return}
	opts := options
	opts.method = method
	return request(
		address,
		opts,
		transmute(string)body,
		content_type = "Content-Type: application/x-protobuf",
		reuse = reuse,
	)
}

// JSON writes share validation and response ownership.
json_request :: proc(
	method, address, body: string,
	options: Options = {},
	reuse: rawptr = nil,
) -> (
	response: [dynamic]u8,
	status: int,
	ok: bool,
) {
	if len(body) == 0 || method != "POST" && method != "PUT" && method != "DELETE" {return}
	opts := options
	opts.method = method
	return request(
		address,
		opts,
		body,
		content_type = "Content-Type: application/json",
		reuse = reuse,
	)
}

// A reused easy handle keeps its TCP/TLS session alive across sequential
// requests on one worker thread. Handles must never cross threads; callers
// pass nil for one-off requests outside the workers.
@(private)
request :: proc(
	address: string,
	options: Options,
	form: string = "",
	timeout: c.long = 15,
	content_type: cstring = nil,
	reuse: rawptr = nil,
) -> (
	body: [dynamic]u8,
	status: int,
	ok: bool,
) {
	limit := options.limit
	if limit == 0 {limit = 64 * 1024}
	if !strings.has_prefix(address, "https://") ||
	   strings.contains(address, "\x00") ||
	   strings.contains_any(options.bearer, "\r\n\x00") ||
	   strings.contains_any(options.accept, "\r\n\x00") ||
	   limit < 0 ||
	   limit > 32 * 1024 * 1024 {
		return nil, 0, false
	}
	web_api := strings.has_prefix(address, "https://api.spotify.com/")
	if web_api {
		if delay := -time.since(web_api_resume_at()); delay > 0 {
			seconds := int((delay + time.Second - 1) / time.Second)
			if options.retry_after != nil {options.retry_after^ = seconds}
			log.warnf("web api request deferred retry-after=%ds", seconds)
			return nil, 429, true
		}
	}
	client := (^curl.CURL)(reuse)
	if client == nil {
		client = open_handle()
		if client == nil {return nil, 0, false}
	} else {curl.easy_reset(client)}
	// Owned handles are cleaned up here; reused worker handles outlive the call.
	defer if reuse == nil {
		curl.easy_cleanup(client)
	}
	received := Response_Buffer {
		bytes = make([dynamic]u8),
		limit = limit,
	}
	defer if !ok {
		if len(form) > 0 {crypto.zero_explicit(raw_data(received.bytes), len(received.bytes))}
		delete(received.bytes)
	}
	c_address := strings.clone_to_cstring(address)
	defer delete(c_address)
	if curl.easy_setopt(client, .URL, c_address) != .E_OK ||
	   curl.easy_setopt(client, .TIMEOUT, timeout) != .E_OK ||
	   curl.easy_setopt(client, .WRITEFUNCTION, write_response) != .E_OK ||
	   curl.easy_setopt(client, .WRITEDATA, &received) != .E_OK {
		return nil, 0, false
	}
	if options.cancel != nil {
		if sync.atomic_load(options.cancel) {return nil, 0, false}
		if curl.easy_setopt(client, .NOPROGRESS, c.long(0)) != .E_OK ||
		   curl.easy_setopt(client, .XFERINFOFUNCTION, transfer_progress) != .E_OK ||
		   curl.easy_setopt(client, .XFERINFODATA, options.cancel) != .E_OK {return nil, 0, false}
	}
	// curl keeps this pointer until perform completes, not just until setopt.
	retry_after := 0
	capture := Header_Capture {
		retry_after = web_api ? &retry_after : options.retry_after,
	}
	if options.retry_after != nil || web_api {
		if options.retry_after != nil {options.retry_after^ = 0}
		if curl.easy_setopt(client, .HEADERFUNCTION, read_headers) != .E_OK ||
		   curl.easy_setopt(client, .HEADERDATA, &capture) != .E_OK {return nil, 0, false}
	}
	if len(form) > 0 {
		if curl.easy_setopt(client, .POSTFIELDSIZE, c.long(len(form))) != .E_OK ||
		   curl.easy_setopt(client, .POSTFIELDS, raw_data(form)) != .E_OK {return nil, 0, false}
	}
	if options.method != "" {
		c_method := strings.clone_to_cstring(options.method)
		defer delete(c_method)
		if curl.easy_setopt(client, .CUSTOMREQUEST, c_method) != .E_OK {return nil, 0, false}
		// An explicit empty body so a bodyless write carries Content-Length: 0.
		// A JSON body was already installed above and must not be cleared.
		if len(form) == 0 {
			if curl.easy_setopt(client, .POSTFIELDS, "") != .E_OK ||
			   curl.easy_setopt(client, .POSTFIELDSIZE, c.long(0)) != .E_OK {return nil, 0, false}
		}
	}
	// JSON compresses several times over; curl offers every built-in
	// decoder and inflates before write_response applies the limit.
	if curl.easy_setopt(client, .ACCEPT_ENCODING, cstring("")) != .E_OK {return nil, 0, false}
	headers: ^curl.slist
	defer {
		for node := headers; node != nil; node = node.next {
			text := string(cstring(node.data))
			crypto.zero_explicit(raw_data(text), len(text))
		}
		curl.slist_free_all(headers)
	}
	if content_type != nil {
		headers = curl.slist_append(nil, content_type)
		if headers == nil {return nil, 0, false}
	}
	if options.bearer != "" {
		line := fmt.caprintf("Authorization: Bearer %s", options.bearer)
		defer {
			crypto.zero_explicit(rawptr(line), len(string(line)))
			delete(line)
		}
		extended := curl.slist_append(headers, line)
		if extended == nil {return nil, 0, false}
		headers = extended
	}
	if options.accept != "" {
		line := fmt.caprintf("Accept: %s", options.accept, allocator = context.temp_allocator)
		extended := curl.slist_append(headers, line)
		if extended == nil {return nil, 0, false}
		headers = extended
	}
	if headers != nil &&
	   curl.easy_setopt(client, .HTTPHEADER, headers) != .E_OK {return nil, 0, false}
	started := time.now()
	if err := curl.easy_perform(client); err != .E_OK {
		diagnostic.http(
			address,
			-1,
			len(received.bytes),
			elapsed_ms(started),
			curl_error = int(err),
		)
		return nil, 0, false
	}
	code: c.long
	if curl.easy_getinfo(client, .RESPONSE_CODE, &code) != .E_OK {return nil, 0, false}
	if web_api {
		if options.retry_after != nil {options.retry_after^ = retry_after}
		if code == 429 {
			// Use a minute when the server omits its delay. Bound the conversion
			// to nanoseconds so an invalid header cannot overflow the deadline.
			seconds := retry_after > 0 ? min(retry_after, int(max(i32))) : 60
			resume := time.time_add(time.now(), time.Duration(seconds) * time.Second)
			web_api_defer_until(resume)
			log.warnf(
				"web api paused seconds=%d reason=%s",
				seconds,
				web_api_limit_reason(received.bytes[:]),
			)
		}
	}
	diagnostic.http(address, int(code), len(received.bytes), elapsed_ms(started), retry_after)
	return received.bytes, int(code), true
}

elapsed_ms :: proc(start: time.Time) -> f64 {
	return f64(time.since(start)) / f64(time.Millisecond)
}

// A worker-owned easy handle for connection reuse. Thread-confined: create
// and use on one thread, close it there too.
open_handle :: proc() -> ^curl.CURL {
	sync.once_do(&curl_once, init_curl)
	if !curl_ready {return nil}
	return curl.easy_init()
}

close_handle :: proc(handle: rawptr) {
	if handle != nil {curl.easy_cleanup((^curl.CURL)(handle))}
}

Download_Progress :: proc(downloaded, total: i64, user: rawptr)

Download_State :: struct {
	file:          ^os.File,
	written:       i64,
	limit:         i64,
	cancel:        ^bool,
	progress:      Download_Progress,
	progress_user: rawptr,
}

write_download :: proc "c" (input: [^]u8, size, count: c.size_t, user: rawptr) -> c.size_t {
	context = runtime.default_context()
	state := (^Download_State)(user)
	if count > 0 && size > c.size_t(max(int)) / count {return 0}
	length := int(size * count)
	if state.limit > 0 && state.written + i64(length) > state.limit {return 0}
	chunk := input[:length]
	for len(chunk) > 0 {
		n, err := os.write(state.file, chunk)
		if err != nil || n <= 0 {return 0}
		state.written += i64(n)
		chunk = chunk[n:]
	}
	return c.size_t(length)
}

download_progress :: proc "c" (
	user: rawptr,
	download_total, downloaded, upload_total, uploaded: i64,
) -> c.int {
	context = runtime.default_context()
	state := (^Download_State)(user)
	if state.cancel != nil && sync.atomic_load(state.cancel) {return 1}
	if state.limit > 0 && download_total > state.limit {return 1}
	if state.progress != nil {state.progress(downloaded, download_total, state.progress_user)}
	return 0
}

@(private)
open_pinned_https :: proc(
	address, allowed_host: string,
	timeout_s: c.long,
) -> (
	client: ^curl.CURL,
	allowed_prefix: string,
	ok: bool,
) {
	if !strings.has_prefix(address, "https://") || strings.contains(address, "\x00") {return}
	allowed_prefix = allowed_host != "" ? fmt.tprintf("https://%s/", allowed_host) : ""
	if allowed_prefix != "" && !strings.has_prefix(address, allowed_prefix) {return}
	client = open_handle()
	if client == nil {return}
	defer if !ok {curl.easy_cleanup(client)}
	c_address := strings.clone_to_cstring(address, context.temp_allocator)
	if curl.easy_setopt(client, .URL, c_address) != .E_OK ||
	   curl.easy_setopt(client, .FOLLOWLOCATION, c.long(1)) != .E_OK ||
	   curl.easy_setopt(client, .REDIR_PROTOCOLS_STR, cstring("https")) != .E_OK ||
	   curl.easy_setopt(client, .MAXREDIRS, c.long(5)) != .E_OK ||
	   curl.easy_setopt(client, .TIMEOUT, timeout_s) != .E_OK {return}
	return client, allowed_prefix, true
}

@(private)
check_effective_host :: proc(client: ^curl.CURL, allowed_prefix: string) -> bool {
	if allowed_prefix == "" {return true}
	effective: cstring
	if curl.easy_getinfo(client, .EFFECTIVE_URL, &effective) != .E_OK || effective == nil {
		return false
	}
	return strings.has_prefix(string(effective), allowed_prefix)
}

// Fetches the ETag header of an HTTPS resource via a zero-body HEAD request.
head_etag :: proc(address, allowed_host: string, cancel: ^bool = nil) -> (etag: string, ok: bool) {
	client, allowed_prefix := open_pinned_https(address, allowed_host, 15) or_return
	defer curl.easy_cleanup(client)
	capture := Header_Capture {
		etag = &etag,
	}
	defer if !ok {
		delete(etag)
		etag = ""
	}
	if curl.easy_setopt(client, .NOBODY, c.long(1)) != .E_OK ||
	   curl.easy_setopt(client, .HEADERFUNCTION, read_headers) != .E_OK ||
	   curl.easy_setopt(client, .HEADERDATA, &capture) != .E_OK {return}
	if cancel != nil {
		if curl.easy_setopt(client, .NOPROGRESS, c.long(0)) != .E_OK ||
		   curl.easy_setopt(client, .XFERINFOFUNCTION, transfer_progress) != .E_OK ||
		   curl.easy_setopt(client, .XFERINFODATA, cancel) != .E_OK {return}
	}
	started := time.now()
	if err := curl.easy_perform(client); err != .E_OK {
		diagnostic.http(address, -1, 0, elapsed_ms(started), curl_error = int(err))
		return
	}
	code: c.long
	if curl.easy_getinfo(client, .RESPONSE_CODE, &code) != .E_OK {return}
	if !check_effective_host(client, allowed_prefix) {return}
	diagnostic.http(address, int(code), 0, elapsed_ms(started))
	return etag, code == 200 && len(etag) > 0
}

// Streams an HTTPS download straight to disk with bounded size and progress.
download_file :: proc(
	address, dest_path, allowed_host: string,
	limit: i64,
	cancel: ^bool = nil,
	progress: Download_Progress = nil,
	progress_user: rawptr = nil,
	etag: ^string = nil,
) -> (
	status: int,
	ok: bool,
) {
	client, allowed_prefix := open_pinned_https(address, allowed_host, 180) or_return
	defer curl.easy_cleanup(client)
	file, open_err := os.open(dest_path, {.Write, .Create, .Trunc})
	if open_err != nil {return}
	defer {
		_ = os.close(file)
		if !ok {_ = os.remove(dest_path)}
	}
	state := Download_State {
		file          = file,
		limit         = limit,
		cancel        = cancel,
		progress      = progress,
		progress_user = progress_user,
	}
	if curl.easy_setopt(client, .WRITEFUNCTION, write_download) != .E_OK ||
	   curl.easy_setopt(client, .WRITEDATA, &state) != .E_OK ||
	   curl.easy_setopt(client, .NOPROGRESS, c.long(0)) != .E_OK ||
	   curl.easy_setopt(client, .XFERINFOFUNCTION, download_progress) != .E_OK ||
	   curl.easy_setopt(client, .XFERINFODATA, &state) != .E_OK {return}
	capture := Header_Capture {
		etag = etag,
	}
	if etag != nil {
		if curl.easy_setopt(client, .HEADERFUNCTION, read_headers) != .E_OK ||
		   curl.easy_setopt(client, .HEADERDATA, &capture) != .E_OK {return}
	}
	started := time.now()
	if err := curl.easy_perform(client); err != .E_OK {
		diagnostic.http(
			address,
			-1,
			int(state.written),
			elapsed_ms(started),
			curl_error = int(err),
		)
		return 0, false
	}
	code: c.long
	if curl.easy_getinfo(client, .RESPONSE_CODE, &code) != .E_OK {return 0, false}
	if !check_effective_host(client, allowed_prefix) {return int(code), false}
	diagnostic.http(address, int(code), int(state.written), elapsed_ms(started))
	return int(code), code == 200
}
