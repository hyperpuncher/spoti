#+build linux, darwin
package soloist

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"


Process :: struct {
	pid:         posix.pid_t,
	watch_pipe:  posix.FD, // macOS pipe-guarded watcher; -1 on Linux
	watcher_pid: posix.pid_t,
	running:     bool,
}

Daemon_Lock :: struct {
	fd: posix.FD,
}

// Acquire an exclusive, non-blocking lock on <data_dir>/spoti.lock so only one
// spoti instance owns the Soloist daemon lifecycle. CLOEXEC prevents the child
// from inheriting the lock; the kernel releases it automatically on crash/exit.
try_acquire_lock :: proc(data_dir: string) -> (lock: Daemon_Lock, ok: bool) {
	path := strings.clone_to_cstring(
		fmt.tprintf("%s/spoti.lock", data_dir),
		context.temp_allocator,
	)
	fd := posix.open(path, {.WRONLY, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 {return {-1}, false}
	if !try_lock_fd(fd) {
		_ = posix.close(fd)
		return {-1}, false
	}
	return {fd = fd}, true
}

release_lock :: proc(lock: ^Daemon_Lock) {
	if lock.fd >= 0 {
		_ = posix.close(lock.fd)
		lock.fd = -1
	}
}

start_process :: proc(exe: string, args: []string) -> (proc_handle: Process, ok: bool) {
	proc_handle.watch_pipe = -1
	parent_pid := posix.getpid()

	argv := make([]cstring, len(args) + 2, context.temp_allocator)
	argv[0] = strings.clone_to_cstring(exe, context.temp_allocator)
	for arg, i in args {
		argv[i + 1] = strings.clone_to_cstring(arg, context.temp_allocator)
	}
	argv[len(args) + 1] = nil

	pid := posix.fork()
	if pid < 0 {return {}, false}
	if pid == 0 {
		set_child_die_with_parent(parent_pid)
		devnull := posix.open("/dev/null", {.RDWR})
		if devnull >= 0 {
			_ = posix.dup2(devnull, posix.STDIN_FILENO)
			_ = posix.dup2(devnull, posix.STDOUT_FILENO)
			_ = posix.dup2(devnull, posix.STDERR_FILENO)
			if devnull > posix.STDERR_FILENO {_ = posix.close(devnull)}
		}
		_ = posix.execv(argv[0], raw_data(argv))
		posix._exit(127)
	}

	proc_handle.pid = pid
	proc_handle.running = true

	proc_handle.watch_pipe, proc_handle.watcher_pid = start_parent_watcher(pid)

	return proc_handle, true
}

poll_process :: proc(p: ^Process) -> (exited: bool, code: int) {
	if !p.running || p.pid <= 0 {return true, 0}
	status: c.int
	res := posix.waitpid(p.pid, &status, {.NOHANG})
	if res == 0 {return false, 0}
	p.running = false
	close_watcher(p)
	if res < 0 {return true, -1}
	if posix.WIFEXITED(status) {return true, int(posix.WEXITSTATUS(status))}
	return true, -1
}

// If a previous Soloist instance left soloist.pid behind, terminate it before
// starting a fresh child so Soloist does not exit with lock contention (code 1).
cleanup_stale_pid :: proc(data_dir: string) {
	path := fmt.tprintf("%s/soloist.pid", data_dir)
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {return}
	n, parsed := strconv.parse_int(strings.trim_space(string(bytes)))
	if !parsed || n <= 1 {
		_ = os.remove(path)
		return
	}
	pid := posix.pid_t(n)
	if posix.kill(pid, .SIGTERM) == .OK {
		for _ in 0 ..< 15 {
			time.sleep(20 * time.Millisecond)
			if posix.kill(pid, {}) != .OK {break}
		}
		if posix.kill(pid, {}) == .OK {
			_ = posix.kill(pid, .SIGKILL)
		}
	}
	_ = os.remove(path)
}

stop_process :: proc(p: ^Process) {
	if !p.running || p.pid <= 0 {return}
	_ = posix.kill(p.pid, .SIGTERM)
	deadline := time.tick_add(time.tick_now(), 1500 * time.Millisecond)
	for {
		exited, _ := poll_process(p)
		if exited {return}
		if time.tick_diff(time.tick_now(), deadline) <= 0 {break}
		time.sleep(20 * time.Millisecond)
	}
	_ = posix.kill(p.pid, .SIGKILL)
	status: c.int
	_ = posix.waitpid(p.pid, &status, {})
	p.running = false
	close_watcher(p)
}

@(private)
close_watcher :: proc(p: ^Process) {
	if p.watch_pipe >= 0 {
		_ = posix.close(p.watch_pipe)
		p.watch_pipe = -1
	}
	if p.watcher_pid > 0 {
		wstatus: c.int
		_ = posix.waitpid(p.watcher_pid, &wstatus, {})
		p.watcher_pid = 0
	}
}
