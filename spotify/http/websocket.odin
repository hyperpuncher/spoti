// Loopback RFC 6455 WebSocket client for Spotify Soloist (ws://127.0.0.1:<port>).
// Uses Odin core:net directly so libcurl never needs WebSocket support.
package http

import "core:bytes"
import "core:crypto"
import "core:crypto/legacy/sha1"
import "core:encoding/base64"
import "core:encoding/endian"
import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

WS_LIMIT :: 4 * 1024 * 1024
@(private = "file")
WS_HANDSHAKE_LIMIT :: 8 * 1024
@(private = "file")
WS_GUID :: "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

WebSocket :: struct {
	sock:       net.TCP_Socket,
	open:       bool,
	rx:         [dynamic]u8,
	rx_pos:     int,
	needs_read: bool,
	message:    [dynamic]u8,
	in_msg:     bool,
}

@(private)
ws_has_buffered :: proc(socket: ^WebSocket) -> bool {
	return socket != nil && socket.open && !socket.needs_read && socket.rx_pos < len(socket.rx)
}

@(private = "file")
parse_ws_loopback :: proc(
	address: string,
) -> (
	endpoint: net.Endpoint,
	host_header, path: string,
	ok: bool,
) {
	if !strings.has_prefix(address, "ws://") {return}
	for b in transmute([]u8)address {if b <= 0x20 || b == 0x7f {return}}
	rest := address[len("ws://"):]
	host_port, slash, _ := strings.partition(rest, "/")
	path = slash != "" ? rest[len(host_port):] : "/"
	host, colon, port_str := strings.partition(host_port, ":")
	if host == "" || colon == "" || port_str == "" {return}
	port, port_ok := strconv.parse_int(port_str)
	if !port_ok || port < 1 || port > 65535 {return}
	if host != "127.0.0.1" && host != "localhost" {return}
	return net.Endpoint{address = net.IP4_Loopback, port = port}, host_port, path, true
}

@(private)
expected_ws_accept :: proc(key: string, out: ^[28]u8) -> string {
	ctx: sha1.Context
	sha1.init(&ctx)
	sha1.update(&ctx, transmute([]u8)key)
	sha1.update(&ctx, transmute([]u8)string(WS_GUID))
	digest: [sha1.DIGEST_SIZE]u8
	sha1.final(&ctx, digest[:])
	encoded, _ := base64.encode_into_buf(out[:], digest[:])
	return string(encoded)
}

@(private = "file")
valid_ws_handshake :: proc(header_bytes: []u8, expected_accept: string) -> bool {
	status, crlf, rest := strings.partition(string(header_bytes), "\r\n")
	if crlf == "" || !(status == "HTTP/1.1 101" || strings.has_prefix(status, "HTTP/1.1 101 ")) {
		return false
	}
	has_upgrade, has_conn, has_accept := false, false, false
	for line in strings.split_iterator(&rest, "\r\n") {
		name, colon, raw_value := strings.partition(line, ":")
		if colon == "" {continue}
		key := strings.trim_space(name)
		val := strings.trim_space(raw_value)
		if strings.equal_fold(key, "Upgrade") {
			has_upgrade = strings.equal_fold(val, "websocket")
		} else if strings.equal_fold(key, "Connection") {
			for tok in strings.split_iterator(&val, ",") {
				if strings.equal_fold(strings.trim_space(tok), "upgrade") {
					has_conn = true
					break
				}
			}
		} else if strings.equal_fold(key, "Sec-WebSocket-Accept") {
			has_accept = val == expected_accept
		} else if strings.equal_fold(key, "Sec-WebSocket-Extensions") && len(val) > 0 {
			return false
		}
	}
	return has_upgrade && has_conn && has_accept
}

@(private = "file")
send_all :: proc(sock: net.TCP_Socket, data: []u8, cancel: ^bool, timeout: time.Duration) -> bool {
	deadline := time.tick_add(time.tick_now(), timeout)
	offset := 0
	for offset < len(data) {
		if cancel != nil && sync.atomic_load(cancel) {return false}
		if time.tick_diff(time.tick_now(), deadline) <= 0 {return false}
		n, err := net.send_tcp(sock, data[offset:])
		if n > 0 {offset += n}
		if err == nil {continue}
		if err == .Would_Block || err == .Timeout || err == .Interrupted {
			time.sleep(5 * time.Millisecond)
			continue
		}
		return false
	}
	return true
}

// Opens a non-blocking RFC 6455 WebSocket to a loopback ws:// endpoint.
ws_open :: proc(address: string, cancel: ^bool) -> (socket: WebSocket, ok: bool) {
	if cancel != nil && sync.atomic_load(cancel) {return}
	endpoint, host_port, path, valid := parse_ws_loopback(address)
	if !valid {return}
	sock, dial_err := net.dial_tcp(endpoint)
	if dial_err != nil {return}
	socket.sock = sock
	socket.open = true
	defer if !ok {ws_close(&socket)}

	_ = net.set_option(sock, .Receive_Timeout, 500 * time.Millisecond)
	_ = net.set_option(sock, .Send_Timeout, 500 * time.Millisecond)

	nonce: [16]u8
	crypto.rand_bytes(nonce[:])
	key_buf: [24]u8
	key_bytes, _ := base64.encode_into_buf(key_buf[:], nonce[:])
	key := string(key_bytes)

	req := fmt.tprintf(
		"GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n",
		path,
		host_port,
		key,
	)
	if !send_all(sock, transmute([]u8)req, cancel, 5 * time.Second) {return}

	deadline := time.tick_add(time.tick_now(), 5 * time.Second)
	buf: [1024]u8
	hdr_end := -1
	for hdr_end < 0 {
		if cancel != nil && sync.atomic_load(cancel) {return}
		if time.tick_diff(time.tick_now(), deadline) <= 0 {return}
		n, err := net.recv_tcp(sock, buf[:])
		if err == .Timeout || err == .Interrupted {continue}
		if err != nil || n == 0 {return}
		if len(socket.rx) + n > WS_HANDSHAKE_LIMIT {return}
		append(&socket.rx, ..buf[:n])
		hdr_end = bytes.index(socket.rx[:], []u8{'\r', '\n', '\r', '\n'})
	}

	accept_buf: [28]u8
	expected := expected_ws_accept(key, &accept_buf)
	if !valid_ws_handshake(socket.rx[:hdr_end], expected) {return}
	socket.rx_pos = hdr_end + 4

	if net.set_blocking(sock, false) != nil {return}
	ok = true
	return
}

ws_close :: proc(socket: ^WebSocket) {
	if socket.open {net.close(socket.sock)}
	delete(socket.rx)
	delete(socket.message)
	socket^ = {}
}

@(private = "file")
compact_rx :: proc(socket: ^WebSocket) {
	if socket.rx_pos == 0 {return}
	remaining := len(socket.rx) - socket.rx_pos
	if remaining > 0 {
		copy(socket.rx[:remaining], socket.rx[socket.rx_pos:])
	}
	resize(&socket.rx, remaining)
	socket.rx_pos = 0
}

@(private = "file")
ws_send_frame :: proc(socket: ^WebSocket, opcode: u8, body: []u8, cancel: ^bool) -> bool {
	if !socket.open {return false}
	hdr: [14]u8
	hdr[0] = 0x80 | (opcode & 0x0f)
	hdr_len := 2
	n := len(body)
	if n < 126 {
		hdr[1] = 0x80 | u8(n)
	} else if n <= 65535 {
		hdr[1] = 0x80 | 126
		_ = endian.put_u16(hdr[2:4], .Big, u16(n))
		hdr_len = 4
	} else {
		hdr[1] = 0x80 | 127
		_ = endian.put_u64(hdr[2:10], .Big, u64(n))
		hdr_len = 10
	}
	mask: [4]u8
	crypto.rand_bytes(mask[:])
	copy(hdr[hdr_len:hdr_len + 4], mask[:])
	hdr_len += 4

	stack_buf: [4096]u8
	total := hdr_len + n
	frame: []u8
	if total <= len(stack_buf) {
		frame = stack_buf[:total]
	} else {
		frame = make([]u8, total, context.temp_allocator)
	}
	copy(frame[:hdr_len], hdr[:hdr_len])
	for b, i in body {
		frame[hdr_len + i] = b ~ mask[i & 3]
	}
	return send_all(socket.sock, frame, cancel, 3 * time.Second)
}

// ready=false means the socket drained to Would_Block; ok=false means reconnect.
// A message remains valid until the next receive. Control frames never enter it.
ws_read :: proc(socket: ^WebSocket) -> (body: []u8, ready, ok: bool) {
	if !socket.open {return nil, false, false}
	buf: [16384]u8
	for {
		avail := socket.rx[socket.rx_pos:]
		if len(avail) >= 2 {
			b0, b1 := avail[0], avail[1]
			if (b0 & 0x70) != 0 {return nil, false, false}
			// RFC 6455 §5.1: server-to-client frames must not be masked.
			if (b1 & 0x80) != 0 {return nil, false, false}
			fin := (b0 & 0x80) != 0
			opcode := b0 & 0x0f
			plen := u64(b1 & 0x7f)
			hdr := 2
			if plen == 126 {
				hdr = 4
			} else if plen == 127 {
				hdr = 10
			}
			if len(avail) >= hdr {
				if plen == 126 {
					v, _ := endian.get_u16(avail[2:4], .Big)
					plen = u64(v)
				} else if plen == 127 {
					if (avail[2] & 0x80) != 0 {return nil, false, false}
					v, _ := endian.get_u64(avail[2:10], .Big)
					plen = v
				}
				if plen > WS_LIMIT {return nil, false, false}
				if u64(len(avail) - hdr) >= plen {
					payload := avail[hdr:hdr + int(plen)]
					socket.rx_pos += hdr + int(plen)
					switch opcode {
					case 0x8:
						return nil, false, false
					case 0x9:
						if !fin || plen > 125 {return nil, false, false}
						_ = ws_send_frame(socket, 0xA, payload, nil)
						continue
					case 0xA:
						if !fin || plen > 125 {return nil, false, false}
						continue
					case 0x1:
						if socket.in_msg {return nil, false, false}
						clear(&socket.message)
						append(&socket.message, ..payload)
						if fin {return socket.message[:], true, true}
						socket.in_msg = true
						continue
					case 0x0:
						if !socket.in_msg || len(socket.message) + len(payload) > WS_LIMIT {
							return nil, false, false
						}
						append(&socket.message, ..payload)
						if fin {
							socket.in_msg = false
							return socket.message[:], true, true
						}
						continue
					case:
						return nil, false, false
					}
				}
			}
		}

		compact_rx(socket)
		if len(socket.rx) >= WS_LIMIT + 16 {return nil, false, false}
		n, err := net.recv_tcp(socket.sock, buf[:])
		if err == .Would_Block {
			socket.needs_read = true
			return nil, false, true
		}
		if err == .Interrupted {continue}
		if err != nil || n == 0 {return nil, false, false}
		socket.needs_read = false
		append(&socket.rx, ..buf[:n])
	}
}

ws_write :: proc(socket: ^WebSocket, body: []u8, cancel: ^bool) -> bool {
	return ws_send_frame(socket, 0x1, body, cancel)
}
