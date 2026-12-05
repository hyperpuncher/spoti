#+build linux, darwin
package connect

import "core:c"
import posix "core:sys/posix"
import "core:time"

Wake_Pipe :: struct {
	fds:   [2]posix.FD,
	ready: bool,
}

wake_open :: proc(p: ^Wake_Pipe) {
	if posix.pipe(&p.fds) != .OK {return}
	for fd in p.fds {
		_ = posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC))
		flags := posix.fcntl(fd, .GETFL)
		if flags >= 0 {
			_ = posix.fcntl(fd, .SETFL, c.int(flags | c.int(posix.O_NONBLOCK)))
		}
	}
	p.ready = true
}

wake_signal :: proc(p: ^Wake_Pipe) {
	if !p.ready {return}
	b := [1]u8{1}
	_ = posix.write(p.fds[1], raw_data(b[:]), 1)
}

wake_wait :: proc(p: ^Wake_Pipe, sock_fd: i64, timeout_ms: i32) {
	if !p.ready {
		if timeout_ms > 0 {time.sleep(time.Duration(min(timeout_ms, 20)) * time.Millisecond)}
		return
	}
	fds: [2]posix.pollfd
	count: posix.nfds_t = 1
	fds[0] = {
		fd     = p.fds[0],
		events = {.IN},
	}
	if sock_fd >= 0 {
		fds[1] = {
			fd     = posix.FD(sock_fd),
			events = {.IN},
		}
		count = 2
	}
	if posix.poll(raw_data(fds[:]), count, c.int(timeout_ms)) > 0 && .IN in fds[0].revents {
		buf: [64]u8
		for posix.read(p.fds[0], raw_data(buf[:]), len(buf)) > 0 {}
	}
}

wake_close :: proc(p: ^Wake_Pipe) {
	if !p.ready {return}
	_ = posix.close(p.fds[0])
	_ = posix.close(p.fds[1])
	p^ = {}
}
