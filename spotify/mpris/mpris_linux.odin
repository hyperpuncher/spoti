#+build linux
// MPRIS 2.0 over sd-bus. The vtable and marshalling live in mpris_sd_bus.c;
// this file owns the worker thread, change detection and the command queue.
package mpris

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"

foreign import sd_bus {"../../build/mpris_sd_bus.a", "system:systemd"}

foreign sd_bus {
	spoti_mpris_start :: proc() -> i32 ---
	spoti_mpris_set_wake :: proc(wake: proc "c" (userdata: rawptr), userdata: rawptr) ---
	spoti_mpris_stop :: proc() ---
	spoti_mpris_notify :: proc() ---
	spoti_mpris_service :: proc() ---
	spoti_mpris_wait :: proc(timeout_us: i64) -> i32 ---
	spoti_mpris_take_command :: proc(command: ^i32, value: ^i64) -> i32 ---
	spoti_mpris_set_track :: proc(title, artist, album, art_url: cstring, duration_us: i64) ---
	spoti_mpris_set_status :: proc(playing, shuffle, repeat, can_seek, can_next, can_previous: i32, volume: f64) ---
	spoti_mpris_set_position :: proc(position_us: i64) ---
	spoti_mpris_seeked :: proc(position_us: i64) ---
}

worker: ^thread.Thread
quit: bool

// sd-bus messages arrive on the bus fd, which SDL does not watch. This thread
// services them and the C handler wakes the UI through the SDL event.
@(private = "file")
service :: proc() {
	for !sync.atomic_load(&quit) {
		spoti_mpris_service()
		if sync.atomic_load(&quit) {break}
		spoti_mpris_wait(-1)
	}
}

start :: proc(wake: Wake) -> (ok: bool) {
	if worker != nil {return true}
	defer if !ok {close()}
	if spoti_mpris_start() < 0 {return false}
	if wake != nil {spoti_mpris_set_wake(wake, nil)}
	sync.atomic_store(&quit, false)
	worker = thread.create_and_start(service)
	return worker != nil
}

poll :: proc() -> (command: Command, position_ms: int, ok: bool) {
	numeric_command: i32
	numeric_value: i64
	if spoti_mpris_take_command(&numeric_command, &numeric_value) == 0 {return}
	return Command(numeric_command), int(numeric_value / 1000), true
}

last_track: string // title, artist, album, art URL and length, joined
last_status: Status
have_last: bool

update :: proc(now: Now_Playing) {
	track := fmt.tprintf(
		"%s\x00%s\x00%s\x00%s\x00%d",
		now.title,
		now.artist,
		now.album,
		now.art_url,
		now.duration_ms,
	)
	if !have_last || track != last_track {
		spoti_mpris_set_track(
			strings.clone_to_cstring(now.title, context.temp_allocator),
			strings.clone_to_cstring(now.artist, context.temp_allocator),
			strings.clone_to_cstring(now.album, context.temp_allocator),
			strings.clone_to_cstring(now.art_url, context.temp_allocator),
			i64(now.duration_ms) * 1000,
		)
		delete(last_track)
		last_track = strings.clone(track)
	}
	if !have_last || now.status != last_status {
		spoti_mpris_set_status(
			i32(now.playing),
			i32(now.shuffle),
			i32(now.repeat),
			i32(now.can_seek),
			i32(now.can_next),
			i32(now.can_previous),
			f64(now.volume),
		)
		last_status = now.status
	}
	spoti_mpris_set_position(i64(now.position_ms) * 1000)
	have_last = true
}

seeked :: proc(position_ms: int) {
	spoti_mpris_seeked(i64(position_ms) * 1000)
}

close :: proc() {
	sync.atomic_store(&quit, true)
	spoti_mpris_notify()
	if worker != nil {
		thread.destroy(worker)
		worker = nil
	}
	spoti_mpris_stop()
	delete(last_track)
	last_track = ""
	have_last = false
}
