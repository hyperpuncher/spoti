package diagnostic

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
rootlist_logging_never_keeps_an_account_name :: proc(t: ^testing.T) {
	endpoint, paging := sanitize_endpoint(
		"https://spclient.wg.spotify.com/playlist/v2/user/alice/rootlist?from=36&length=36",
	)
	defer {delete(endpoint); delete(paging)}
	testing.expect_value(t, endpoint, "spclient playlist-v2-user-rootlist")
	testing.expect_value(t, paging, " offset=36")
}

@(test)
http_logging_includes_curl_error_and_received_bytes :: proc(t: ^testing.T) {
	failed := format_http(
		"https://api.spotify.com/v1/me/albums?limit=36&offset=0",
		-1,
		524288,
		912,
		curl_error = 23,
	)
	defer delete(failed)
	testing.expect_value(
		t,
		failed,
		"http api v1-me-albums offset=0 status=-1 bytes=524288 ms=912 curl=23",
	)
	ok := format_http("https://api.spotify.com/v1/me/albums?limit=36&offset=0", 200, 1200, 45)
	defer delete(ok)
	testing.expect_value(t, ok, "http api v1-me-albums offset=0 status=200 bytes=1200 ms=45")
}

@(test)
rotating_log_buffers_info_flushes_warnings_and_rotates :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "spoti-log-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer _ = os.remove_all(dir)

	path := fmt.tprintf("%s/spoti.log", dir)
	backup := fmt.tprintf("%s/spoti.log.1", dir)

	sink: Rotating_Log
	prev_logger := context.logger
	context.logger = rotating_log_init(&sink, path, 160, false, .Info)
	defer {
		context.logger = prev_logger
		rotating_log_close(&sink)
	}

	// Info stays buffered until the flush interval or a warning arrives.
	log.info("buffered info line")
	if data, read_err := os.read_entire_file(path, context.temp_allocator);
	   testing.expect(t, read_err == nil) {
		testing.expect_value(t, len(data), 0)
	}

	// Warning flushes immediately (including the buffered info line).
	log.warn("stall detected")
	if data, read_err := os.read_entire_file(path, context.temp_allocator);
	   testing.expect(t, read_err == nil) {
		txt := string(data)
		testing.expect(t, strings.contains(txt, "[INFO ] buffered info line"))
		testing.expect(t, strings.contains(txt, "[WARN ] stall detected"))
	}

	// Exceeding max_bytes rotates current file to .1 and bounds active file size.
	for i in 0 ..< 6 {
		log.warnf("rotation entry %d with padding payload", i)
	}
	testing.expect(t, os.exists(backup))
	if data, read_err := os.read_entire_file(path, context.temp_allocator);
	   testing.expect(t, read_err == nil) {
		testing.expect(t, len(data) > 0 && i64(len(data)) <= 160)
	}
}
