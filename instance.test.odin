#+build linux, darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"

@(test)
single_instance_raises_running_instance_and_recovers_stale_socket :: proc(t: ^testing.T) {
	dir, dir_err := os.make_directory_temp("", "spoti-inst-*", context.temp_allocator)
	if !testing.expect(t, dir_err == nil) {return}
	defer _ = os.remove_all(dir)
	sock_path := fmt.tprintf("%s/spoti.sock", dir)

	// Stale socket file from a previous crash must be unlinked and replaced.
	testing.expect(t, os.write_entire_file(sock_path, "") == nil)

	first: Single_Instance
	testing.expect(t, instance_acquire_at(&first, sock_path, ""))
	defer instance_release(&first)

	// Second launch sees the fcntl lock, forwards XDG_ACTIVATION_TOKEN over AF_UNIX, and exits.
	second: Single_Instance
	testing.expect(t, !instance_acquire_at(&second, sock_path, "xdg-token-abc123"))

	token, raised := instance_take_raise(&first)
	testing.expect(t, raised)
	testing.expect_value(t, token, "xdg-token-abc123")

	_, again := instance_take_raise(&first)
	testing.expect(t, !again)
}
