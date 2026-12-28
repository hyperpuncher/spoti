#+build linux, darwin
// Single-instance guard using flock + an AF_UNIX socket.
// A second launch forwards Wayland's XDG_ACTIVATION_TOKEN over the socket
// and exits before creating a window.
package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

INSTANCE_TOKEN_MAX :: 256

@(private)
LOCK_EX :: c.int(2)
@(private)
LOCK_NB :: c.int(4)
@(private)
SEND_FLAGS :: posix.Msg_Flags{.NOSIGNAL} when ODIN_OS == .Linux else posix.Msg_Flags{}

when ODIN_OS == .Darwin {
	foreign import flock_libc "system:System"
} else {
	foreign import flock_libc "system:c"
}

foreign flock_libc {
	@(link_name = "flock")
	os_flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

Single_Instance :: struct {
	lock_fd:       posix.FD,
	sock_fd:       posix.FD,
	sock_path:     string,
	worker:        ^thread.Thread,
	stopping:      bool,
	mutex:         sync.Mutex,
	wake:          proc "c" (_: rawptr),
	raise_pending: bool,
	token_buf:     [INSTANCE_TOKEN_MAX]u8,
	token_len:     int,
}

// Acquire the single-instance lock for this user. Returns false when an
// existing spoti instance is already running and accepted the raise request.
instance_acquire :: proc(inst: ^Single_Instance) -> bool {
	sock_path := instance_socket_path()
	token := ""
	when ODIN_OS == .Linux {
		token = os.get_env("XDG_ACTIVATION_TOKEN", context.temp_allocator)
	}
	return instance_acquire_at(inst, sock_path, token)
}

instance_acquire_at :: proc(inst: ^Single_Instance, sock_path, activation_token: string) -> bool {
	inst.lock_fd = -1
	inst.sock_fd = -1
	addr, addr_ok := unix_sockaddr(sock_path)
	if !addr_ok {return true}

	lock_path := fmt.tprintf("%s.lock", sock_path)
	c_lock := strings.clone_to_cstring(lock_path, context.temp_allocator)
	lock_fd := posix.open(c_lock, {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
	if lock_fd < 0 {return true}

	if os_flock(lock_fd, LOCK_EX | LOCK_NB) != 0 {
		posix.close(lock_fd)
		// Another instance holds the lock. Retry briefly in case it is still
		// between acquiring the lock and calling listen().
		for _ in 0 ..< 10 {
			if unix_ping(&addr, activation_token) {return false}
			time.sleep(20 * time.Millisecond)
		}
		return false
	}

	sock_fd := posix.socket(.UNIX, .STREAM)
	if sock_fd < 0 {
		posix.close(lock_fd)
		return true
	}
	set_cloexec(sock_fd)

	c_sock := strings.clone_to_cstring(sock_path, context.temp_allocator)
	posix.unlink(c_sock)
	if posix.bind(sock_fd, (^posix.sockaddr)(&addr), size_of(addr)) != .OK ||
	   posix.listen(sock_fd, 8) != .OK {
		posix.close(sock_fd)
		posix.close(lock_fd)
		return true
	}
	_ = posix.chmod(c_sock, {.IRUSR, .IWUSR})

	inst.lock_fd = lock_fd
	inst.sock_fd = sock_fd
	inst.sock_path = strings.clone(sock_path)
	inst.worker = thread.create_and_start_with_poly_data(inst, instance_worker)
	return true
}

instance_set_wake :: proc(inst: ^Single_Instance, wake: proc "c" (_: rawptr)) {
	sync.guard(&inst.mutex)
	inst.wake = wake
	if inst.raise_pending && wake != nil {wake(nil)}
}

// Consume a pending raise request from another launch.
instance_take_raise :: proc(
	inst: ^Single_Instance,
	allocator := context.temp_allocator,
) -> (
	token: string,
	raised: bool,
) {
	sync.guard(&inst.mutex)
	if !inst.raise_pending {return "", false}
	inst.raise_pending = false
	if inst.token_len > 0 {
		token = strings.clone(string(inst.token_buf[:inst.token_len]), allocator)
		inst.token_len = 0
	}
	return token, true
}

instance_release :: proc(inst: ^Single_Instance) {
	if inst.worker != nil {
		sync.atomic_store(&inst.stopping, true)
		if addr, ok := unix_sockaddr(inst.sock_path); ok {
			if fd := posix.socket(.UNIX, .STREAM); fd >= 0 {
				set_socket_timeout(fd)
				_ = posix.connect(fd, (^posix.sockaddr)(&addr), size_of(addr))
				posix.close(fd)
			}
		}
		thread.destroy(inst.worker)
		inst.worker = nil
	}
	if inst.sock_fd >= 0 {
		posix.close(inst.sock_fd)
		inst.sock_fd = -1
	}
	if inst.sock_path != "" {
		c_sock := strings.clone_to_cstring(inst.sock_path, context.temp_allocator)
		posix.unlink(c_sock)
		delete(inst.sock_path)
		inst.sock_path = ""
	}
	// Keep the 0-byte lock file on disk so concurrent openers always lock the same inode.
	if inst.lock_fd >= 0 {
		posix.close(inst.lock_fd)
		inst.lock_fd = -1
	}
	sync.guard(&inst.mutex)
	inst.token_len = 0
	inst.raise_pending = false
	inst.wake = nil
}

@(private)
instance_socket_path :: proc() -> string {
	when ODIN_OS == .Linux {
		if runtime_dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator);
		   runtime_dir != "" {
			path := fmt.tprintf("%s/spoti.sock", runtime_dir)
			if _, ok := unix_sockaddr(path); ok {return path}
		}
	}
	if dir, ok := state_directory(); ok {
		defer delete(dir)
		path := fmt.tprintf("%s/spoti.sock", dir)
		if _, fit := unix_sockaddr(path); fit {return path}
	}
	return fmt.tprintf("/tmp/spoti-%d.sock", posix.getuid())
}

@(private)
unix_sockaddr :: proc(path: string) -> (addr: posix.sockaddr_un, ok: bool) {
	if len(path) == 0 || len(path) >= len(addr.sun_path) {return}
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	when ODIN_OS == .Darwin {
		addr.sun_len = c.uchar(size_of(addr))
	}
	return addr, true
}

@(private)
set_cloexec :: proc(fd: posix.FD) {
	flags := posix.fcntl(fd, .GETFD)
	if flags >= 0 {
		_ = posix.fcntl(fd, .SETFD, flags | c.int(posix.FD_CLOEXEC))
	}
}

@(private)
set_socket_timeout :: proc(fd: posix.FD) {
	tv := posix.timeval {
		tv_usec = 250_000,
	}
	_ = posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &tv, size_of(tv))
	_ = posix.setsockopt(fd, posix.SOL_SOCKET, .SNDTIMEO, &tv, size_of(tv))
}

@(private)
sanitize_activation_token :: proc(token: string) -> string {
	trimmed := strings.trim_space(token)
	if len(trimmed) == 0 || len(trimmed) > INSTANCE_TOKEN_MAX {return ""}
	for ch in transmute([]u8)trimmed {
		if ch < 0x21 || ch > 0x7e {return ""}
	}
	return trimmed
}

@(private)
unix_ping :: proc(addr: ^posix.sockaddr_un, activation_token: string) -> bool {
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 {return false}
	defer posix.close(fd)
	set_socket_timeout(fd)
	if posix.connect(fd, (^posix.sockaddr)(addr), size_of(addr^)) != .OK {return false}
	clean := sanitize_activation_token(activation_token)
	msg := clean != "" ? fmt.tprintf("raise %s\n", clean) : "raise\n"
	if posix.send(fd, raw_data(msg), len(msg), SEND_FLAGS) < 0 {return false}
	reply: [16]u8
	n := posix.recv(fd, raw_data(reply[:]), len(reply), {})
	return n >= 2 && strings.has_prefix(string(reply[:n]), "ok")
}

@(private)
instance_worker :: proc(inst: ^Single_Instance) {
	for !sync.atomic_load(&inst.stopping) {
		client := posix.accept(inst.sock_fd, nil, nil)
		if client < 0 {
			if sync.atomic_load(&inst.stopping) {break}
			continue
		}
		if sync.atomic_load(&inst.stopping) {
			posix.close(client)
			break
		}
		handle_instance_client(inst, client)
		posix.close(client)
		free_all(context.temp_allocator)
	}
}

@(private)
handle_instance_client :: proc(inst: ^Single_Instance, client: posix.FD) {
	set_socket_timeout(client)
	buf: [512]u8
	n := posix.recv(client, raw_data(buf[:]), len(buf), {})
	if n <= 0 {return}
	line := strings.trim_space(string(buf[:n]))
	if line != "raise" && !strings.has_prefix(line, "raise ") {return}
	token := ""
	if strings.has_prefix(line, "raise ") {
		token = sanitize_activation_token(line[len("raise "):])
	}
	wake: proc "c" (_: rawptr)
	{
		sync.guard(&inst.mutex)
		inst.raise_pending = true
		inst.token_len = copy(inst.token_buf[:], token)
		wake = inst.wake
	}
	ok_msg := "ok\n"
	_ = posix.send(client, raw_data(ok_msg), len(ok_msg), SEND_FLAGS)
	if wake != nil {wake(nil)}
}
