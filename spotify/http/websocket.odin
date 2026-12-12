// Worker-owned TLS WebSocket. libcurl verifies the server certificate and
// handles protocol ping replies. Addresses can carry tokens: never log them.
package http

import "core:c"
import "core:crypto"
import "core:strings"
import "core:sync"
import "core:time"
import curl "vendor:curl"

WS_LIMIT :: 1024 * 1024

WebSocket :: struct {
	handle:    ^curl.CURL,
	message:   [dynamic]u8,
	last_pong: time.Time,
}

ws_open :: proc(address: string, cancel: ^bool) -> (socket: WebSocket, ok: bool) {
	if (!strings.has_prefix(address, "wss://") &&
		   !strings.has_prefix(address, "ws://127.0.0.1:")) ||
	   strings.contains(address, "\x00") {return}
	socket.handle = open_handle()
	if socket.handle == nil {return}
	defer if !ok {ws_close(&socket)}
	url := strings.clone_to_cstring(address)
	defer {crypto.zero_explicit(rawptr(url), len(address)); delete(url)}
	response := Response_Buffer {
		limit = 16384,
	}
	defer delete(response.bytes)
	socket.last_pong = time.now()
	if curl.easy_setopt(socket.handle, .URL, url) != .E_OK ||
	   curl.easy_setopt(socket.handle, .CONNECT_ONLY, c.long(2)) != .E_OK ||
	   curl.easy_setopt(socket.handle, .WRITEFUNCTION, write_response) != .E_OK ||
	   curl.easy_setopt(socket.handle, .WRITEDATA, &response) != .E_OK ||
	   curl.easy_setopt(socket.handle, .TIMEOUT, c.long(15)) != .E_OK ||
	   curl.easy_setopt(socket.handle, .NOPROGRESS, c.long(0)) != .E_OK ||
	   curl.easy_setopt(socket.handle, .XFERINFOFUNCTION, transfer_progress) != .E_OK ||
	   curl.easy_setopt(socket.handle, .XFERINFODATA, cancel) != .E_OK {return socket, false}
	ok = curl.easy_perform(socket.handle) == .E_OK
	return
}

ws_close :: proc(socket: ^WebSocket) {
	close_handle(socket.handle)
	delete(socket.message)
	socket^ = {}
}

// Cross-platform wait handle backed by curl_multi_poll/wakeup so Linux, macOS,
// and Windows all block on both the WebSocket socket and cross-thread wakes.
Waiter :: struct {
	multi: ^curl.CURLM,
}

waiter_open :: proc() -> Waiter {
	sync.once_do(&curl_once, init_curl)
	if !curl_ready {return {}}
	return {multi = curl.multi_init()}
}

waiter_wake :: proc(waiter: ^Waiter) {
	if waiter.multi != nil {curl.multi_wakeup(waiter.multi)}
}

waiter_close :: proc(waiter: ^Waiter) {
	if waiter.multi != nil {curl.multi_cleanup(waiter.multi)}
	waiter^ = {}
}

// Wait up to timeout_ms for incoming data on socket (if non-nil) or a wake.
waiter_wait :: proc(waiter: ^Waiter, socket: ^WebSocket, timeout_ms: i32) {
	if timeout_ms <= 0 {return}
	if waiter.multi == nil {
		cap_ms: i32 = socket != nil ? 20 : 100
		time.sleep(time.Duration(min(timeout_ms, cap_ms)) * time.Millisecond)
		return
	}
	fd := curl.waitfd {
		events = curl.WAIT_POLLIN,
	}
	fds: [^]curl.waitfd
	nfds: c.uint
	if socket != nil && socket.handle != nil {
		sock: curl.socket_t = curl.SOCKET_BAD
		if curl.easy_getinfo(socket.handle, .ACTIVESOCKET, &sock) == .E_OK &&
		   sock != curl.SOCKET_BAD {
			fd.fd = sock
			fds = &fd
			nfds = 1
		}
	}
	_ = curl.multi_poll(waiter.multi, fds, nfds, c.int(timeout_ms), nil)
}

// ready=false means the socket drained to E_AGAIN; ok=false means reconnect.
// A message remains valid until the next receive. Control frames never enter it.
ws_read :: proc(socket: ^WebSocket) -> (body: []u8, ready, ok: bool) {
	buffer: [16384]u8
	for {
		count: uint
		frame: ^curl.ws_frame
		code := curl.ws_recv(socket.handle, raw_data(buffer[:]), uint(len(buffer)), &count, &frame)
		if code == .E_AGAIN {return nil, false, true}
		if code != .E_OK || frame == nil {return nil, false, false}
		if .CLOSE in frame.flags {return nil, false, false}
		if .PONG in frame.flags {socket.last_pong = time.now()}
		if .PING in frame.flags || .PONG in frame.flags {continue}
		if .TEXT not_in frame.flags ||
		   count > uint(WS_LIMIT - len(socket.message)) ||
		   frame.bytesleft >
			   i64(WS_LIMIT - len(socket.message) - int(count)) {return nil, false, false}
		append(&socket.message, ..buffer[:int(count)])
		if frame.bytesleft != 0 || .CONT in frame.flags {continue}
		body = socket.message[:]
		// Retain the bytes for the caller, but overwrite them on the next read.
		clear(&socket.message)
		return body, true, true
	}
}

ws_write :: proc(socket: ^WebSocket, body: []u8, cancel: ^bool, ping: bool = false) -> bool {
	deadline := time.tick_add(time.tick_now(), 3 * time.Second)
	offset := 0
	for {
		if sync.atomic_load(cancel) ||
		   time.tick_diff(time.tick_now(), deadline) <= 0 {return false}
		sent: uint
		remaining := len(body) - offset
		code := curl.ws_send(
			socket.handle,
			raw_data(body[offset:]),
			uint(remaining),
			&sent,
			0,
			ping ? curl.WS_PING : curl.WS_TEXT,
		)
		if code != .E_OK && code != .E_AGAIN {return false}
		offset += int(sent)
		if offset == len(body) && code == .E_OK {return true}
		time.sleep(10 * time.Millisecond)
	}
}
