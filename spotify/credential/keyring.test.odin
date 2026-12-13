#+build darwin
package credential

import "core:fmt"
import "core:os"
import "core:testing"

@(test)
file_fallback_round_trip_and_permissions :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "spoti-cred-file-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer _ = os.remove_all(dir)

	path := fmt.tprintf("%s/nested/%s", dir, CREDENTIALS_FILE)
	_, missing := file_load_at(path, .Library)
	testing.expect(t, !missing)

	testing.expect(t, file_save_at(path, .Library, "lib-refresh-token"))
	testing.expect(t, file_save_at(path, .Soloist_Key, "soloist-api-key"))

	info, stat_err := os.lstat(path, context.temp_allocator)
	if testing.expect(t, stat_err == nil) {
		testing.expect_value(t, info.mode, os.Permissions{.Read_User, .Write_User})
	}

	lib, lib_ok := file_load_at(path, .Library)
	defer delete(lib)
	testing.expect(t, lib_ok)
	testing.expect_value(t, lib, "lib-refresh-token")

	key, key_ok := file_load_at(path, .Soloist_Key)
	defer delete(key)
	testing.expect(t, key_ok)
	testing.expect_value(t, key, "soloist-api-key")

	testing.expect(t, file_clear_at(path, .Library))
	cleared_val, cleared := file_load_at(path, .Library)
	defer delete(cleared_val)
	testing.expect(t, !cleared)
	// Clearing one slot leaves the remaining slots intact and keeps the file
	// on disk so the fallback preference persists across restarts.
	testing.expect(t, os.exists(path))
	still_key, still_ok := file_load_at(path, .Soloist_Key)
	defer delete(still_key)
	testing.expect(t, still_ok)
	testing.expect_value(t, still_key, "soloist-api-key")
}

@(test)
file_fallback_recovers_from_corrupt_json :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "spoti-cred-corrupt-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer _ = os.remove_all(dir)

	path := fmt.tprintf("%s/%s", dir, CREDENTIALS_FILE)
	_ = os.write_entire_file(
		path,
		transmute([]u8)string("{not-json"),
		{.Read_User, .Write_User},
	)

	_, found := file_load_at(path, .Playback)
	testing.expect(t, !found)
	testing.expect(t, file_save_at(path, .Playback, "fresh-playback-token"))

	loaded, ok := file_load_at(path, .Playback)
	defer delete(loaded)
	testing.expect(t, ok)
	testing.expect_value(t, loaded, "fresh-playback-token")
}

@(test)
file_fallback_rejects_nul_bytes_and_clears_missing_file :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "spoti-cred-edge-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer _ = os.remove_all(dir)

	path := fmt.tprintf("%s/%s", dir, CREDENTIALS_FILE)
	testing.expect(t, file_clear_at(path, .Playback))
	testing.expect(t, os.exists(path))

	_ = os.write_entire_file(
		path,
		transmute([]u8)string(`{"library":"bad\u0000token"}`),
		{.Read_User, .Write_User},
	)
	_, found := file_load_at(path, .Library)
	testing.expect(t, !found)
}
