package soloist

import "core:c"
import "core:fmt"
import "core:sys/posix"

foreign import system_lib "system:System"

@(private = "file")
foreign system_lib {
	flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

@(private = "file")
DARWIN_LOCK_EX :: c.int(2)
@(private = "file")
DARWIN_LOCK_NB :: c.int(4)

set_child_die_with_parent :: proc(parent_pid: posix.pid_t) {
	_ = parent_pid
}

// macOS has no PR_SET_PDEATHSIG: spawn a tiny /bin/sh watcher that blocks on a
// pipe read and kills Soloist if spoti crashes.
start_parent_watcher :: proc(child_pid: posix.pid_t) -> (fd: posix.FD, watcher: posix.pid_t) {
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK {return -1, 0}
	_ = posix.fcntl(fds[1], .SETFD, posix.FD_CLOEXEC)
	wpid := posix.fork()
	if wpid == 0 {
		_ = posix.close(fds[1])
		_ = posix.dup2(fds[0], posix.STDIN_FILENO)
		if fds[0] != posix.STDIN_FILENO {_ = posix.close(fds[0])}
		pid_str := fmt.ctprintf("%d", int(child_pid))
		wargv := [5]cstring {
			"/bin/sh",
			"-c",
			`read _ || true; kill -9 "$1" 2>/dev/null || true`,
			"spoti-soloist-watch",
			pid_str,
		}
		_ = posix.execv(wargv[0], &wargv[0])
		posix._exit(127)
	}
	_ = posix.close(fds[0])
	if wpid > 0 {return fds[1], wpid}
	_ = posix.close(fds[1])
	return -1, 0
}

try_lock_fd :: proc(fd: posix.FD) -> bool {
	return flock(fd, DARWIN_LOCK_EX | DARWIN_LOCK_NB) == 0
}
