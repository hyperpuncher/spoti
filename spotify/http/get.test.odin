package http

import "core:bytes"
import c "core:c/libc"
import "core:encoding/endian"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import curl "vendor:curl"

@(test)
linked_curl_supports_https :: proc(t: ^testing.T) {
	handle := open_handle()
	if !testing.expect(t, handle != nil) {return}
	defer close_handle(handle)
	info := curl.version_info(curl.VERSION_NOW)
	found := false
	for index := 0; info.protocols[index] != nil; index += 1 {
		if string(info.protocols[index]) == "https" {found = true; break}
	}
	testing.expect(t, found, "linked libcurl must support https")
}

@(test)
get_rejects_invalid_or_non_https_addresses :: proc(t: ^testing.T) {
	_, _, ok := get("http://127.0.0.1/", {})
	testing.expect(t, !ok)
	_, _, ok = get("https://example.test/\x00http://127.0.0.1", {})
	testing.expect(t, !ok)
	_, _, ok = get("https://example.test/", {bearer = "bad\r\nInjected: header"})
	testing.expect(t, !ok)
	for method in ([]string{"POST", "PUT", "DELETE"}) {
		_, _, ok = json_request(method, "http://example.test/", "{}")
		testing.expect(t, !ok)
		_, _, ok = json_request(method, "https://example.test/", "")
		testing.expect(t, !ok)
	}
	_, _, ok = json_request("GET", "https://example.test/", "{}")
	testing.expect(t, !ok)
	for method in ([]string{"POST", "PUT", "DELETE"}) {
		_, _, ok = protobuf_request(method, "http://example.test/", []u8{0, 1})
		testing.expect(t, !ok)
	}
}

@(test)
header_capture_reads_retry_after_and_resets_per_response :: proc(t: ^testing.T) {
	retry_after := 7
	capture := Header_Capture {
		retry_after = &retry_after,
	}
	feed_header(&capture, "HTTP/1.1 429 Too Many Requests\r\n")
	testing.expect_value(t, retry_after, 0)
	feed_header(&capture, "Retry-After: 121\r\n")
	testing.expect_value(t, retry_after, 121)
	// A new response clears Retry-After, and a malformed value leaves it reset.
	feed_header(&capture, "HTTP/1.1 200 OK\r\n")
	testing.expect_value(t, retry_after, 0)
	feed_header(&capture, "Retry-After: soon\r\n")
	testing.expect_value(t, retry_after, 0)
	// A shared cooldown rejects a different Web API request without network I/O.
	previous := sync.atomic_load(&web_api_resume_ns)
	defer sync.atomic_store(&web_api_resume_ns, previous)
	deadline := time.time_add(time.now(), time.Minute)
	web_api_defer_until(deadline)
	web_api_defer_until(time.time_add(deadline, -time.Second))
	testing.expect_value(t, web_api_resume_at(), deadline)
	body, status, ok := get("https://api.spotify.com/v1/me", {retry_after = &retry_after})
	defer delete(body)
	testing.expect(t, ok && status == 429 && len(body) == 0 && retry_after > 0)
	extended := time.time_add(deadline, time.Minute)
	web_api_defer_until(extended)
	web_api_defer_until(deadline)
	testing.expect_value(t, web_api_resume_at(), extended)
}

@(test)
web_api_limit_reason_never_returns_server_text :: proc(t: ^testing.T) {
	quota := `{"error":{"status":429,"message":"private server text","reason":"QUOTA_EXCEEDED"}}`
	testing.expect_value(t, web_api_limit_reason(transmute([]u8)quota), "quota-exceeded")
	for body in ([]string{"", "not JSON", "[]", "null", `{"error":{"message":"private server text"}}`, `{"error":{"reason":"UNRECOGNISED"}}`, `{"error":{"reason":123}}`}) {
		testing.expect_value(t, web_api_limit_reason(transmute([]u8)body), "unknown")
	}
}

feed_header :: proc(capture: ^Header_Capture, line: string) {
	_ = read_headers(raw_data(line), 1, c.size_t(len(line)), capture)
}

@(test)
response_buffer_rejects_overflow_and_excess_data :: proc(t: ^testing.T) {
	buffer := Response_Buffer {
		bytes = make([dynamic]u8),
		limit = 8,
	}
	defer delete(buffer.bytes)
	input := []u8{1, 2, 3, 4, 5, 6, 7, 8}
	// Reject the multiplication before an overflowing length can bypass the bound.
	testing.expect_value(t, write_response(raw_data(input), max(c.size_t), 2, &buffer), 0)
	testing.expect_value(t, len(buffer.bytes), 0)
	testing.expect_value(t, write_response(raw_data(input), 1, 8, &buffer), 8)
	testing.expect_value(t, write_response(raw_data(input), 1, 1, &buffer), 0)
	testing.expect_value(t, len(buffer.bytes), 8)
	testing.expect_value(t, buffer.bytes[7], u8(8))
}

@(test)
waiter_wakes_and_respects_timeout :: proc(t: ^testing.T) {
	waiter := waiter_open()
	defer waiter_close(&waiter)

	// A wake before waiting must not be lost.
	waiter_wake(&waiter)
	started := time.now()
	waiter_wait(&waiter, nil, 5_000)
	testing.expect(t, time.since(started) < time.Second)

	// A cross-thread wake interrupts a sleeping wait promptly.
	waker := thread.create_and_start_with_data(&waiter, proc(data: rawptr) {
		time.sleep(20 * time.Millisecond)
		waiter_wake((^Waiter)(data))
	})
	started = time.now()
	waiter_wait(&waiter, nil, 5_000)
	elapsed := time.since(started)
	thread.destroy(waker)
	testing.expect(t, elapsed < time.Second)

	// Without a wake or socket, the full timeout elapses.
	started = time.now()
	waiter_wait(&waiter, nil, 30)
	testing.expect(t, time.since(started) >= 20 * time.Millisecond)
}

@(private = "file")
test_ws_read_masked :: proc(
	sock: net.TCP_Socket,
	dst: []u8,
) -> (
	opcode: u8,
	payload: []u8,
	ok: bool,
) {
	buf: [512]u8
	n := 0
	for n < 6 {
		r, err := net.recv_tcp(sock, buf[n:])
		if err != nil || r == 0 {return}
		n += r
	}
	opcode = buf[0] & 0x0f
	if (buf[1] & 0x80) == 0 {return}
	plen := int(buf[1] & 0x7f)
	need := 6 + plen
	for n < need {
		r, err := net.recv_tcp(sock, buf[n:])
		if err != nil || r == 0 {return}
		n += r
	}
	mask := buf[2:6]
	for i in 0 ..< plen {dst[i] = buf[6 + i] ~ mask[i & 3]}
	return opcode, dst[:plen], true
}

@(test)
loopback_websocket_roundtrip_fragmentation_and_ping :: proc(t: ^testing.T) {
	cancel := false
	_, bad_ok := ws_open("ws://example.com:9090", &cancel)
	testing.expect(t, !bad_ok)
	_, bad_ok = ws_open("wss://127.0.0.1:9090", &cancel)
	testing.expect(t, !bad_ok)

	listener, listen_err := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, listen_err == nil) {return}
	defer net.close(listener)
	ep, ep_err := net.bound_endpoint(listener)
	if !testing.expect(t, ep_err == nil) {return}

	Server_Ctx :: struct {
		listener:  net.TCP_Socket,
		client_ok: bool,
		pong_ok:   bool,
	}
	ctx := Server_Ctx {
		listener = listener,
	}
	server := thread.create_and_start_with_data(
	&ctx,
	proc(raw: rawptr) {
		defer free_all(context.temp_allocator)
		c := (^Server_Ctx)(raw)
		sock, _, err := net.accept_tcp(c.listener)
		if err != nil {return}
		defer net.close(sock)
		req: [2048]u8
		n := 0
		for bytes.index(req[:n], []u8{'\r', '\n', '\r', '\n'}) < 0 && n < len(req) {
			r, rerr := net.recv_tcp(sock, req[n:])
			if rerr != nil || r == 0 {return}
			n += r
		}
		key := ""
		lines := string(req[:n])
		for line in strings.split_iterator(&lines, "\r\n") {
			if strings.has_prefix(line, "Sec-WebSocket-Key:") {
				key = strings.trim_space(line[len("Sec-WebSocket-Key:"):])
				break
			}
		}
		accept_buf: [28]u8
		accept := expected_ws_accept(key, &accept_buf)
		first := "{\"type\":\"auth_state\"}"
		resp := fmt.tprintf(
			"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n",
			accept,
		)
		packet := make([dynamic]u8, 0, len(resp) + 2 + len(first), context.temp_allocator)
		append(&packet, ..transmute([]u8)resp)
		append(&packet, 0x81, u8(len(first)))
		append(&packet, ..transmute([]u8)first)
		_, _ = net.send_tcp(sock, packet[:])

		decoded: [128]u8
		op, got, ok := test_ws_read_masked(sock, decoded[:])
		c.client_ok = ok && op == 0x1 && string(got) == "{\"command\":\"get_state\"}"

		ping_frame := []u8{0x89, 4, 'p', 'i', 'n', 'g'}
		_, _ = net.send_tcp(sock, ping_frame)

		part1: [134]u8
		part1[0] = 0x01
		part1[1] = 126
		_ = endian.put_u16(part1[2:4], .Big, 130)
		for i in 0 ..< 130 {part1[4 + i] = 'a'}
		_, _ = net.send_tcp(sock, part1[:])

		part2: [22]u8
		part2[0] = 0x80
		part2[1] = 20
		for i in 0 ..< 20 {part2[2 + i] = 'b'}
		// Split the second frame across two TCP writes to exercise partial-frame waiting.
		_, _ = net.send_tcp(sock, part2[:5])
		time.sleep(15 * time.Millisecond)
		_, _ = net.send_tcp(sock, part2[5:])

		op, got, ok = test_ws_read_masked(sock, decoded[:])
		c.pong_ok = ok && op == 0xA && string(got) == "ping"

		close_frame := []u8{0x88, 0}
		_, _ = net.send_tcp(sock, close_frame)
	},
	)

	ws, opened := ws_open(fmt.tprintf("ws://127.0.0.1:%d", ep.port), &cancel)
	if !testing.expect(t, opened) {
		thread.destroy(server)
		return
	}
	defer ws_close(&ws)
	waiter := waiter_open()
	defer waiter_close(&waiter)

	body, ready, alive := ws_read(&ws)
	testing.expect(t, alive && ready)
	testing.expect_value(t, string(body), "{\"type\":\"auth_state\"}")

	cmd := "{\"command\":\"get_state\"}"
	testing.expect(t, ws_write(&ws, transmute([]u8)cmd, &cancel))

	got_frag := false
	for _ in 0 ..< 20 {
		body, ready, alive = ws_read(&ws)
		if !alive {break}
		if ready {
			got_frag =
				len(body) == 150 &&
				body[0] == 'a' &&
				body[129] == 'a' &&
				body[130] == 'b' &&
				body[149] == 'b'
			break
		}
		// Partial unread bytes in rx must not bypass poll and busy-spin.
		testing.expect(t, !ws_has_buffered(&ws))
		waiter_wait(&waiter, &ws, 200)
	}
	testing.expect(t, got_frag)

	for _ in 0 ..< 20 {
		_, _, alive = ws_read(&ws)
		if !alive {break}
		waiter_wait(&waiter, &ws, 200)
	}
	testing.expect(t, !alive)
	thread.destroy(server)
	testing.expect(t, ctx.client_ok)
	testing.expect(t, ctx.pong_ok)
}
