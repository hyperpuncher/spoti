#+build linux, darwin, freebsd, openbsd, netbsd
package http

import "core:c"
import "core:sys/posix"
import "core:time"

// Cross-thread wait handle backed by a non-blocking pipe and poll(2).
Waiter :: struct {
	fds:  [2]posix.FD,
	open: bool,
}

waiter_open :: proc() -> Waiter {
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK {return {}}
	for fd in fds {
		_ = posix.fcntl(fd, .SETFL, c.int(posix.O_NONBLOCK))
		_ = posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC))
	}
	return {fds = fds, open = true}
}

waiter_wake :: proc(waiter: ^Waiter) {
	if !waiter.open {return}
	b: u8 = 1
	_ = posix.write(waiter.fds[1], &b, 1)
}

waiter_close :: proc(waiter: ^Waiter) {
	if !waiter.open {return}
	_ = posix.close(waiter.fds[0])
	_ = posix.close(waiter.fds[1])
	waiter^ = {}
}

// Wait up to timeout_ms for incoming data on socket (if non-nil) or a wake.
waiter_wait :: proc(waiter: ^Waiter, socket: ^WebSocket, timeout_ms: i32) {
	if timeout_ms <= 0 || ws_has_buffered(socket) {return}
	if !waiter.open {
		cap_ms: i32 = socket != nil ? 20 : 100
		time.sleep(time.Duration(min(timeout_ms, cap_ms)) * time.Millisecond)
		return
	}
	pfds: [2]posix.pollfd
	pfds[0] = {
		fd     = waiter.fds[0],
		events = {.IN},
	}
	nfds: posix.nfds_t = 1
	if socket != nil && socket.open {
		pfds[1] = {
			fd     = posix.FD(socket.sock),
			events = {.IN},
		}
		nfds = 2
	}
	if posix.poll(&pfds[0], nfds, c.int(timeout_ms)) > 0 && (.IN in pfds[0].revents) {
		drain: [64]u8
		for posix.read(waiter.fds[0], raw_data(drain[:]), len(drain)) > 0 {}
	}
}
