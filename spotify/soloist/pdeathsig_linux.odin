package soloist

import "core:sys/linux"
import "core:sys/posix"

PR_SET_PDEATHSIG :: i32(1)

set_child_die_with_parent :: proc(parent_pid: posix.pid_t) {
	_ = linux.prctl(PR_SET_PDEATHSIG, uint(posix.Signal.SIGKILL), 0, 0, 0)
	if posix.getppid() != parent_pid {posix._exit(127)}
}

start_parent_watcher :: proc(child_pid: posix.pid_t) -> (fd: posix.FD, watcher: posix.pid_t) {
	_ = child_pid
	return -1, 0
}

try_lock_fd :: proc(fd: posix.FD) -> bool {
	return linux.flock(linux.Fd(fd), {.EX, .NB}) == .NONE
}
