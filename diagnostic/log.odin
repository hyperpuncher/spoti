// Rotating core:log sink plus privacy-preserving HTTP and performance helpers.
// Callers must never log credentials, tokens, API keys, raw URLs, Spotify IDs,
// redirect URLs, or response bodies.
package diagnostic

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

LOG_MAX_BYTES :: i64(2 * 1024 * 1024) // 2 MiB per file; 4 MiB max with .1 backup.
LOG_BUFFER_SIZE :: 4096
LOG_FLUSH_INTERVAL :: 2 * time.Second

Rotating_Log :: struct {
	mutex:         sync.Mutex,
	path:          string,
	backup_path:   string,
	file:          ^os.File,
	written:       i64,
	max_bytes:     i64,
	buf:           [LOG_BUFFER_SIZE]u8,
	buf_len:       int,
	last_flush:    time.Time,
	mirror_stderr: bool,
}

@(private = "file")
app_sink: Rotating_Log

@(private = "file")
app_logger: log.Logger

@(private = "file")
cover_hits, cover_misses, cover_decoded, cover_failed: int

@(private = "file")
parse_log_level :: proc(verbose: bool) -> log.Level {
	if verbose {return .Debug}
	raw := os.get_env("SPOTI_LOG", context.temp_allocator)
	switch strings.to_lower(strings.trim_space(raw), context.temp_allocator) {
	case "debug":
		return .Debug
	case "info":
		return .Info
	case "warn", "warning":
		return .Warning
	case "error":
		return .Error
	}
	return .Info
}

@(private = "file")
log_level_tag :: proc(level: log.Level) -> string {
	switch {
	case level >= .Fatal:
		return "FATAL"
	case level >= .Error:
		return "ERROR"
	case level >= .Warning:
		return "WARN "
	case level >= .Info:
		return "INFO "
	case:
		return "DEBUG"
	}
}

@(private = "file")
rotating_log_open_file :: proc(s: ^Rotating_Log) {
	if s.path == "" {return}
	f, err := os.open(s.path, {.Create, .Write, .Append}, os.Permissions{.Read_User, .Write_User})
	if err != nil {return}
	s.file = f
	if sz, sz_err := os.file_size(f); sz_err == nil {
		s.written = sz
	} else {
		s.written = 0
	}
}

@(private = "file")
rotating_log_rotate_locked :: proc(s: ^Rotating_Log) {
	if s.file != nil {
		_ = os.close(s.file)
		s.file = nil
	}
	if s.path != "" && s.backup_path != "" {
		_ = os.rename(s.path, s.backup_path)
	}
	s.written = 0
	if s.path != "" {
		f, err := os.open(
			s.path,
			{.Create, .Write, .Trunc},
			os.Permissions{.Read_User, .Write_User},
		)
		if err == nil {s.file = f}
	}
}

@(private = "file")
rotating_log_write_bytes_locked :: proc(s: ^Rotating_Log, data: []u8) {
	if s.file == nil || len(data) == 0 {return}
	if s.max_bytes > 0 && s.written + i64(len(data)) > s.max_bytes {
		rotating_log_rotate_locked(s)
	}
	if s.file != nil {
		if n, err := os.write(s.file, data); err == nil {
			s.written += i64(n)
		}
	}
}

@(private = "file")
rotating_log_flush_locked :: proc(s: ^Rotating_Log, now: time.Time) {
	if s.buf_len == 0 {return}
	rotating_log_write_bytes_locked(s, s.buf[:s.buf_len])
	s.buf_len = 0
	s.last_flush = now
}

@(private = "file")
rotating_log_write :: proc(
	data: rawptr,
	level: log.Level,
	text: string,
	options: log.Options,
	location := #caller_location,
) {
	_ = options
	_ = location
	s := cast(^Rotating_Log)data
	if s == nil {return}

	now := time.now()
	y, m, d := time.date(now)
	h, min, sec := time.clock_from_time(now)
	trimmed := strings.trim_right(text, "\r\n")

	line_buf: [1024]u8
	line := fmt.bprintf(
		line_buf[:],
		"%04d-%02d-%02d %02d:%02d:%02d [%s] %s\n",
		y,
		int(m),
		d,
		h,
		min,
		sec,
		log_level_tag(level),
		trimmed,
	)
	if len(line) > 0 && line[len(line) - 1] != '\n' {line_buf[len(line) - 1] = '\n'}

	sync.guard(&s.mutex)

	if s.mirror_stderr {
		_, _ = os.write(os.stderr, transmute([]u8)line)
	}
	if s.file == nil {return}

	if s.buf_len + len(line) > len(s.buf) {
		rotating_log_flush_locked(s, now)
	}
	if len(line) >= len(s.buf) {
		rotating_log_write_bytes_locked(s, transmute([]u8)line)
		s.last_flush = now
		return
	}
	copy(s.buf[s.buf_len:], transmute([]u8)line)
	s.buf_len += len(line)
	if level >= .Warning || time.diff(s.last_flush, now) >= LOG_FLUSH_INTERVAL {
		rotating_log_flush_locked(s, now)
	}
}

rotating_log_init :: proc(
	s: ^Rotating_Log,
	path: string,
	max_bytes: i64,
	mirror_stderr: bool,
	lowest: log.Level,
) -> log.Logger {
	s^ = {
		max_bytes     = max_bytes,
		mirror_stderr = mirror_stderr,
		last_flush    = time.now(),
	}
	if path != "" {
		s.path = strings.clone(path)
		s.backup_path = strings.concatenate({path, ".1"})
		rotating_log_open_file(s)
	}
	return log.Logger{procedure = rotating_log_write, data = s, lowest_level = lowest}
}

rotating_log_close :: proc(s: ^Rotating_Log) {
	sync.guard(&s.mutex)
	rotating_log_flush_locked(s, time.now())
	if s.file != nil {
		_ = os.close(s.file)
		s.file = nil
	}
	delete(s.path)
	delete(s.backup_path)
	s.path = ""
	s.backup_path = ""
}

@(private = "file")
default_log_path :: proc(allocator := context.temp_allocator) -> string {
	base, err := os.user_log_dir(context.temp_allocator)
	if err != nil || base == "" {return ""}
	dir := fmt.tprintf("%s/spoti", base)
	if dir_err := os.make_directory_all(dir); dir_err != nil && dir_err != .Exist {return ""}
	return fmt.aprintf("%s/spoti.log", dir, allocator = allocator)
}

init :: proc(enabled_verbose: bool = false) -> log.Logger {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	level := parse_log_level(enabled_verbose)
	path := default_log_path(context.temp_allocator)
	app_logger = rotating_log_init(&app_sink, path, LOG_MAX_BYTES, os.is_tty(os.stderr), level)
	return app_logger
}

logger :: proc() -> log.Logger {
	return app_logger.procedure != nil ? app_logger : log.nil_logger()
}

close :: proc() {
	if app_logger.procedure != nil {
		context.logger = app_logger
		log.infof(
			"cover totals: %d cache hits, %d misses, %d decoded, %d failed",
			sync.atomic_load(&cover_hits),
			sync.atomic_load(&cover_misses),
			sync.atomic_load(&cover_decoded),
			sync.atomic_load(&cover_failed),
		)
	}
	rotating_log_close(&app_sink)
	app_logger = {}
}

cover_cache_result :: proc(hit: bool) {
	hits, misses: int
	if hit {
		hits = sync.atomic_add(&cover_hits, 1) + 1
		misses = sync.atomic_load(&cover_misses)
	} else {
		misses = sync.atomic_add(&cover_misses, 1) + 1
		hits = sync.atomic_load(&cover_hits)
	}
	if (hits + misses) % 16 == 0 {
		log.debugf("cover cache: %d hits, %d misses", hits, misses)
	}
}

cover_decode_result :: proc(ok: bool) {
	if ok {
		sync.atomic_add(&cover_decoded, 1)
	} else {
		sync.atomic_add(&cover_failed, 1)
	}
}

// Failed HTTPS requests log at Warning; successes log at Debug. Lines carry a
// sanitized endpoint shape, status code, byte count, and duration.
http :: proc(
	address: string,
	status, bytes: int,
	ms: f64,
	retry_after: int = 0,
	curl_error: int = 0,
) {
	failed := status < 200 || status >= 300
	level := failed ? log.Level.Warning : log.Level.Debug
	l := context.logger
	if l.procedure == nil || l.procedure == log.nil_logger_proc || level < l.lowest_level {return}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	line := format_http(
		address,
		status,
		bytes,
		ms,
		retry_after,
		curl_error,
		context.temp_allocator,
	)
	log.log(level, line)
}

@(private)
format_http :: proc(
	address: string,
	status, bytes: int,
	ms: f64,
	retry_after: int = 0,
	curl_error: int = 0,
	allocator := context.allocator,
) -> string {
	endpoint, paging := sanitize_endpoint(address, context.temp_allocator)
	retry := retry_after > 0 ? fmt.tprintf(" retry-after=%ds", retry_after) : ""
	curl_text := curl_error > 0 ? fmt.tprintf(" curl=%d", curl_error) : ""
	return fmt.aprintf(
		"http %s%s status=%d bytes=%d ms=%.0f%s%s",
		endpoint,
		paging,
		status,
		bytes,
		ms,
		retry,
		curl_text,
		allocator = allocator,
	)
}

result :: proc(kind: string, ok: bool, status, rows, total: int, more: bool) {
	log.debugf(
		"library result=%s ok=%v status=%d rows=%d total=%d more=%v",
		kind,
		ok,
		status,
		rows,
		total,
		more,
	)
}

// Frame-stage averages and maxima over the last window, for scroll hitches.
frame :: proc(events, layout, render: f64, max_events, max_layout, max_render: f64) {
	log.debugf(
		"frame ms avg/max events+poll=%.1f/%.1f layout=%.1f/%.1f render+present=%.1f/%.1f",
		events,
		max_events,
		layout,
		max_layout,
		render,
		max_render,
	)
}

// Host plus alphabetic path segments; IDs, hashes and query dropped, except
// numeric paging offsets, which show how far pagination has reached.
sanitize_endpoint :: proc(
	address: string,
	allocator := context.allocator,
) -> (
	endpoint, paging: string,
) {
	rest := address
	if index := strings.index(rest, "://"); index >= 0 {rest = rest[index + 3:]}
	host, path := rest, ""
	if slash := strings.index_byte(rest, '/'); slash >= 0 {
		host = rest[:slash]
		path = rest[slash:]
	}
	if dot := strings.index_byte(host, '.'); dot >= 0 {host = host[:dot]}
	parts: [8]string
	count := 0
	if index := strings.index_byte(path, '?'); index >= 0 {
		paging = paging_offset(path[index:], allocator)
		path = path[:index]
	}
	skip_account := false
	rem := path
	for segment in strings.split_iterator(&rem, "/") {
		if skip_account {skip_account = false; continue}
		if segment == "user" || segment == "users" || segment == "profile" {skip_account = true}
		if count >= len(parts) {break}
		if keep_segment(segment) {parts[count] = segment; count += 1}
	}
	joined := strings.join(parts[:count], "-", allocator)
	defer delete(joined, allocator)
	return fmt.aprintf("%s %s", host, joined, allocator = allocator), paging
}

keep_segment :: proc(segment: string) -> bool {
	if len(segment) == 0 || len(segment) > 16 {return false}
	for ch in transmute([]u8)segment {
		if ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' || ch == '-' || ch == '.' {continue}
		return false
	}
	return true
}

paging_offset :: proc(query: string, allocator := context.allocator) -> string {
	for prefix in ([2]string{"offset=", "from="}) {
		start := strings.index(query, prefix)
		if start < 0 {continue}
		digits := query[start + len(prefix):]
		end := 0
		for end < len(digits) && digits[end] >= '0' && digits[end] <= '9' {end += 1}
		if value, ok := strconv.parse_int(digits[:end]); ok {
			return fmt.aprintf(" offset=%d", value, allocator = allocator)
		}
	}
	return ""
}
