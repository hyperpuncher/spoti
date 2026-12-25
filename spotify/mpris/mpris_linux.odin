#+build linux
// MPRIS 2.0 over sd-bus. All sd-bus calls happen on one worker thread; the main
// thread only touches the guarded state below. Remote commands are queued here
// and wake the UI through the registered callback.
package mpris

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"

foreign import libsystemd "system:systemd"

@(private)
Sd_Bus :: struct {}
@(private = "file")
Sd_Bus_Slot :: struct {}
@(private = "file")
Sd_Bus_Message :: struct {}
@(private = "file")
Sd_Bus_Error :: struct {
	name:       cstring,
	message:    cstring,
	_need_free: c.int,
}

@(private = "file")
Sd_Bus_Message_Handler :: proc "c" (
	m: ^Sd_Bus_Message,
	userdata: rawptr,
	ret_error: ^Sd_Bus_Error,
) -> c.int

@(private = "file")
Sd_Bus_Property_Get :: proc "c" (
	bus: ^Sd_Bus,
	path, iface, property: cstring,
	reply: ^Sd_Bus_Message,
	userdata: rawptr,
	ret_error: ^Sd_Bus_Error,
) -> c.int

@(private = "file")
Sd_Bus_Property_Set :: proc "c" (
	bus: ^Sd_Bus,
	path, iface, property: cstring,
	value: ^Sd_Bus_Message,
	userdata: rawptr,
	ret_error: ^Sd_Bus_Error,
) -> c.int

@(private = "file")
Sd_Bus_Vtable_Header :: bit_field u64 {
	type:  u8  | 8,
	flags: u64 | 56,
}

@(private)
Sd_Bus_Vtable :: struct {
	using header: Sd_Bus_Vtable_Header,
	x:            struct #raw_union {
		start:    struct {
			element_size:            uint,
			features:                u64,
			vtable_format_reference: ^c.uint,
		},
		end:      struct {
			_reserved: uint,
		},
		method:   struct {
			member, signature, result: cstring,
			handler:                   Sd_Bus_Message_Handler,
			offset:                    uint,
			names:                     cstring,
		},
		signal:   struct {
			member, signature, names: cstring,
		},
		property: struct {
			member, signature: cstring,
			get:               Sd_Bus_Property_Get,
			set:               Sd_Bus_Property_Set,
			offset:            uint,
		},
	},
}

#assert(size_of(Sd_Bus_Vtable) == 56)
#assert(offset_of(Sd_Bus_Vtable, x) == 8)

@(private = "file")
VTABLE_START :: u8('<')
@(private = "file")
VTABLE_END :: u8('>')
@(private = "file")
VTABLE_METHOD :: u8('M')
@(private = "file")
VTABLE_PROPERTY :: u8('P')

@(private = "file")
VTABLE_UNPRIVILEGED :: u64(1) << 2
@(private = "file")
VTABLE_PROPERTY_CONST :: u64(1) << 4
@(private = "file")
VTABLE_PROPERTY_EMITS_CHANGE :: u64(1) << 5
@(private = "file")
VTABLE_PARAM_NAMES :: u64(1) << 0

@(default_calling_convention = "c")
foreign libsystemd {
	sd_bus_object_vtable_format: c.uint
	sd_bus_default_user :: proc(ret: ^^Sd_Bus) -> c.int ---
	sd_bus_flush_close_unref :: proc(bus: ^Sd_Bus) -> ^Sd_Bus ---
	sd_bus_get_fd :: proc(bus: ^Sd_Bus) -> c.int ---
	sd_bus_get_events :: proc(bus: ^Sd_Bus) -> c.int ---
	sd_bus_get_timeout :: proc(bus: ^Sd_Bus, ret: ^u64) -> c.int ---
	sd_bus_process :: proc(bus: ^Sd_Bus, ret: ^^Sd_Bus_Message) -> c.int ---
	sd_bus_wait :: proc(bus: ^Sd_Bus, timeout_usec: u64) -> c.int ---
	sd_bus_add_object_vtable :: proc(bus: ^Sd_Bus, ret_slot: ^^Sd_Bus_Slot, path, iface: cstring, vtable: ^Sd_Bus_Vtable, userdata: rawptr) -> c.int ---
	sd_bus_request_name :: proc(bus: ^Sd_Bus, name: cstring, flags: u64) -> c.int ---
	sd_bus_message_get_member :: proc(m: ^Sd_Bus_Message) -> cstring ---
	sd_bus_message_append :: proc(m: ^Sd_Bus_Message, types: cstring, #c_vararg args: ..any) -> c.int ---
	sd_bus_message_open_container :: proc(m: ^Sd_Bus_Message, type: c.char, contents: cstring) -> c.int ---
	sd_bus_message_close_container :: proc(m: ^Sd_Bus_Message) -> c.int ---
	sd_bus_message_read :: proc(m: ^Sd_Bus_Message, types: cstring, #c_vararg args: ..any) -> c.int ---
	sd_bus_reply_method_return :: proc(call: ^Sd_Bus_Message, types: cstring, #c_vararg args: ..any) -> c.int ---
	sd_bus_emit_signal :: proc(bus: ^Sd_Bus, path, iface, member, types: cstring, #c_vararg args: ..any) -> c.int ---
	sd_bus_emit_properties_changed :: proc(bus: ^Sd_Bus, path, iface, name: cstring, #c_vararg args: ..any) -> c.int ---
}

@(private = "file")
MPRIS_NAME :: cstring("org.mpris.MediaPlayer2.spoti")
@(private)
MPRIS_PATH :: cstring("/org/mpris/MediaPlayer2")
@(private)
MPRIS_ROOT :: cstring("org.mpris.MediaPlayer2")
@(private)
MPRIS_PLAYER :: cstring("org.mpris.MediaPlayer2.Player")
@(private = "file")
MPRIS_QUEUE :: 16

@(private = "file")
mpris_bus: ^Sd_Bus
@(private = "file")
mpris_wake_fd: linux.Fd = -1
@(private = "file")
mpris_wake: Wake
@(private = "file")
mpris_lock: sync.Mutex

@(private = "file")
Bus_State :: struct {
	title:        [512]u8,
	artist:       [512]u8,
	album:        [512]u8,
	art_url:      [1024]u8,
	duration_us:  i64,
	position_us:  i64,
	playing:      bool,
	shuffle:      bool,
	repeat:       bool,
	can_seek:     bool,
	can_next:     bool,
	can_previous: bool,
	volume:       f64,
}

@(private = "file")
state: Bus_State
@(private = "file")
pending_commands: [MPRIS_QUEUE]Command
@(private = "file")
pending_values: [MPRIS_QUEUE]i64
@(private = "file")
pending_head, pending_tail: int
@(private = "file")
changed_pending, seeked_pending: bool
@(private = "file")
seeked_us: i64

@(private)
root_vtable: [11]Sd_Bus_Vtable
@(private)
player_vtable: [26]Sd_Bus_Vtable

@(private = "file")
vtable_start :: proc() -> (v: Sd_Bus_Vtable) {
	v.type = VTABLE_START
	v.x.start = {
		element_size            = size_of(Sd_Bus_Vtable),
		features                = VTABLE_PARAM_NAMES,
		vtable_format_reference = &sd_bus_object_vtable_format,
	}
	return v
}

@(private = "file")
vtable_end :: proc() -> (v: Sd_Bus_Vtable) {
	v.type = VTABLE_END
	return v
}

@(private = "file")
vtable_property :: proc(
	member, signature: cstring,
	get: Sd_Bus_Property_Get,
	flags: u64,
) -> (
	v: Sd_Bus_Vtable,
) {
	v.type = VTABLE_PROPERTY
	v.flags = flags
	v.x.property = {
		member    = member,
		signature = signature,
		get       = get,
	}
	return v
}

@(private = "file")
vtable_method :: proc(member, signature: cstring) -> (v: Sd_Bus_Vtable) {
	v.type = VTABLE_METHOD
	v.flags = VTABLE_UNPRIVILEGED
	v.x.method = {
		member    = member,
		signature = signature,
		result    = "",
		handler   = handle_method,
		names     = "",
	}
	return v
}

@(private)
init_vtables :: proc() {
	root_vtable = {
		vtable_start(),
		vtable_property("CanQuit", "b", get_root_property, VTABLE_PROPERTY_CONST),
		vtable_property("CanRaise", "b", get_root_property, VTABLE_PROPERTY_CONST),
		vtable_property("HasTrackList", "b", get_root_property, VTABLE_PROPERTY_CONST),
		vtable_property("Identity", "s", get_root_property, VTABLE_PROPERTY_CONST),
		vtable_property("DesktopEntry", "s", get_root_property, VTABLE_PROPERTY_CONST),
		vtable_property("SupportedUriSchemes", "as", get_root_property, VTABLE_PROPERTY_CONST),
		vtable_property("SupportedMimeTypes", "as", get_root_property, VTABLE_PROPERTY_CONST),
		vtable_method("Raise", ""),
		vtable_method("Quit", ""),
		vtable_end(),
	}
	player_vtable = {
		vtable_start(),
		vtable_property("PlaybackStatus", "s", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("LoopStatus", "s", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("Rate", "d", get_player_property, VTABLE_PROPERTY_CONST),
		vtable_property("Shuffle", "b", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("Metadata", "a{sv}", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("Volume", "d", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("Position", "x", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("MinimumRate", "d", get_player_property, VTABLE_PROPERTY_CONST),
		vtable_property("MaximumRate", "d", get_player_property, VTABLE_PROPERTY_CONST),
		vtable_property("CanGoNext", "b", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("CanGoPrevious", "b", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("CanPlay", "b", get_player_property, VTABLE_PROPERTY_CONST),
		vtable_property("CanPause", "b", get_player_property, VTABLE_PROPERTY_CONST),
		vtable_property("CanSeek", "b", get_player_property, VTABLE_PROPERTY_EMITS_CHANGE),
		vtable_property("CanControl", "b", get_player_property, VTABLE_PROPERTY_CONST),
		vtable_method("Next", ""),
		vtable_method("Previous", ""),
		vtable_method("Pause", ""),
		vtable_method("PlayPause", ""),
		vtable_method("Stop", ""),
		vtable_method("Play", ""),
		vtable_method("Seek", "x"),
		vtable_method("SetPosition", "ox"),
		vtable_method("OpenUri", "s"),
		vtable_end(),
	}
}

@(private = "file")
notify_worker :: proc "contextless" () {
	if mpris_wake_fd < 0 {return}
	one := u64(1)
	_, _ = linux.write(mpris_wake_fd, (^[8]u8)(&one)[:])
}

@(private = "file")
get_root_property :: proc "c" (
	bus: ^Sd_Bus,
	path, iface, property: cstring,
	reply: ^Sd_Bus_Message,
	userdata: rawptr,
	error: ^Sd_Bus_Error,
) -> c.int {
	switch property {
	case "CanQuit":
		return sd_bus_message_append(reply, "b", c.int(1))
	case "CanRaise", "HasTrackList":
		return sd_bus_message_append(reply, "b", c.int(0))
	case "Identity", "DesktopEntry":
		return sd_bus_message_append(reply, "s", cstring("spoti"))
	case "SupportedUriSchemes", "SupportedMimeTypes":
		return sd_bus_message_append(reply, "as", c.int(0))
	}
	return 0
}

@(private = "file")
get_player_property :: proc "c" (
	bus: ^Sd_Bus,
	path, iface, property: cstring,
	reply: ^Sd_Bus_Message,
	userdata: rawptr,
	error: ^Sd_Bus_Error,
) -> c.int {
	switch property {
	case "Rate", "MinimumRate", "MaximumRate":
		return sd_bus_message_append(reply, "d", f64(1.0))
	case "CanPlay", "CanPause", "CanControl":
		return sd_bus_message_append(reply, "b", c.int(1))
	}
	sync.mutex_lock(&mpris_lock)
	r: c.int
	switch property {
	case "PlaybackStatus":
		r = sd_bus_message_append(
			reply,
			"s",
			cstring("Playing") if state.playing else cstring("Paused"),
		)
	case "LoopStatus":
		r = sd_bus_message_append(
			reply,
			"s",
			cstring("Track") if state.repeat else cstring("None"),
		)
	case "Shuffle":
		r = sd_bus_message_append(reply, "b", c.int(state.shuffle))
	case "Volume":
		r = sd_bus_message_append(reply, "d", state.volume)
	case "Position":
		r = sd_bus_message_append(reply, "x", state.position_us)
	case "CanSeek":
		r = sd_bus_message_append(reply, "b", c.int(state.can_seek))
	case "CanGoNext":
		r = sd_bus_message_append(reply, "b", c.int(state.can_next))
	case "CanGoPrevious":
		r = sd_bus_message_append(reply, "b", c.int(state.can_previous))
	case "Metadata":
		// Empty album or art is omitted: shells show a blank string or a broken
		// image for empty values instead of their fallback.
		r = sd_bus_message_open_container(reply, 'a', "{sv}")
		if r >= 0 {
			r = sd_bus_message_append(
				reply,
				"{sv}",
				cstring("mpris:trackid"),
				cstring("o"),
				cstring("/org/spoti/track"),
			)
		}
		if r >= 0 {
			r = sd_bus_message_append(
				reply,
				"{sv}",
				cstring("mpris:length"),
				cstring("x"),
				state.duration_us,
			)
		}
		if r >= 0 {
			r = sd_bus_message_append(
				reply,
				"{sv}",
				cstring("xesam:title"),
				cstring("s"),
				cstring(&state.title[0]),
			)
		}
		if r >= 0 {
			r = sd_bus_message_append(
				reply,
				"{sv}",
				cstring("xesam:artist"),
				cstring("as"),
				c.int(1),
				cstring(&state.artist[0]),
			)
		}
		if r >= 0 && state.album[0] != 0 {
			r = sd_bus_message_append(
				reply,
				"{sv}",
				cstring("xesam:album"),
				cstring("s"),
				cstring(&state.album[0]),
			)
		}
		if r >= 0 && state.art_url[0] != 0 {
			r = sd_bus_message_append(
				reply,
				"{sv}",
				cstring("mpris:artUrl"),
				cstring("s"),
				cstring(&state.art_url[0]),
			)
		}
		if r >= 0 {r = sd_bus_message_close_container(reply)}
	}
	sync.mutex_unlock(&mpris_lock)
	return r
}

@(private = "file")
enqueue_command :: proc "c" (command: Command, value: i64) {
	sync.mutex_lock(&mpris_lock)
	next := (pending_tail + 1) % MPRIS_QUEUE
	if next != pending_head {
		pending_commands[pending_tail] = command
		pending_values[pending_tail] = value
		pending_tail = next
	}
	wake := mpris_wake
	sync.mutex_unlock(&mpris_lock)
	if wake != nil {wake(nil)}
}

@(private = "file")
handle_method :: proc "c" (m: ^Sd_Bus_Message, userdata: rawptr, error: ^Sd_Bus_Error) -> c.int {
	switch sd_bus_message_get_member(m) {
	case "Play":
		enqueue_command(.Play, 0)
	case "Pause":
		enqueue_command(.Pause, 0)
	case "PlayPause":
		enqueue_command(.Play_Pause, 0)
	case "Stop":
		enqueue_command(.Stop, 0)
	case "Next":
		enqueue_command(.Next, 0)
	case "Previous":
		enqueue_command(.Previous, 0)
	case "Quit":
		enqueue_command(.Quit, 0)
	case "Raise":
	case "Seek":
		offset: i64
		if r := sd_bus_message_read(m, "x", &offset); r < 0 {return r}
		enqueue_command(.Seek, offset)
	case "SetPosition":
		track: cstring
		position: i64
		if r := sd_bus_message_read(m, "ox", &track, &position); r < 0 {return r}
		enqueue_command(.Set_Position, position)
	case "OpenUri":
		uri: cstring
		if r := sd_bus_message_read(m, "s", &uri); r < 0 {return r}
	}
	return sd_bus_reply_method_return(m, nil)
}

@(private = "file")
bus_service :: proc() {
	if mpris_bus == nil {return}
	for {
		r := sd_bus_process(mpris_bus, nil)
		if r < 0 {return}
		if r == 0 {break}
	}
	sync.mutex_lock(&mpris_lock)
	changed := changed_pending
	did_seek := seeked_pending
	position := seeked_us
	changed_pending = false
	seeked_pending = false
	sync.mutex_unlock(&mpris_lock)
	if changed {
		_ = sd_bus_emit_properties_changed(
			mpris_bus,
			MPRIS_PATH,
			MPRIS_PLAYER,
			cstring("PlaybackStatus"),
			cstring("Metadata"),
			cstring("Shuffle"),
			cstring("LoopStatus"),
			cstring("Volume"),
			cstring("CanSeek"),
			cstring("CanGoNext"),
			cstring("CanGoPrevious"),
			rawptr(nil),
		)
	}
	if did_seek {
		_ = sd_bus_emit_signal(mpris_bus, MPRIS_PATH, MPRIS_PLAYER, "Seeked", "x", position)
	}
}

@(private = "file")
bus_wait :: proc(timeout_us: i64) {
	if mpris_bus == nil {return}
	if mpris_wake_fd < 0 {
		wait_us := u64(timeout_us) if timeout_us >= 0 else u64(100000)
		_ = sd_bus_wait(mpris_bus, wait_us)
		return
	}
	bus_fd := sd_bus_get_fd(mpris_bus)
	bus_events := sd_bus_get_events(mpris_bus)
	if bus_fd < 0 || bus_events < 0 {return}
	bus_timeout := max(u64)
	_ = sd_bus_get_timeout(mpris_bus, &bus_timeout)
	timeout_ms := i32((timeout_us + 999) / 1000) if timeout_us >= 0 else i32(-1)
	if bus_timeout != max(u64) {
		now, err := linux.clock_gettime(.MONOTONIC)
		if err == .NONE {
			now_us := u64(now.time_sec) * 1_000_000 + u64(now.time_nsec / 1000)
			bus_ms := i32(0) if bus_timeout <= now_us else i32((bus_timeout - now_us + 999) / 1000)
			if timeout_ms < 0 || bus_ms < timeout_ms {timeout_ms = bus_ms}
		}
	}
	fds := [2]linux.Poll_Fd {
		{fd = linux.Fd(bus_fd), events = transmute(linux.Fd_Poll_Events)u16(bus_events)},
		{fd = mpris_wake_fd, events = {.IN}},
	}
	n, _ := linux.poll(fds[:], timeout_ms)
	if n > 0 && .IN in fds[1].revents {
		drained: [8]u8
		for {
			got, read_err := linux.read(mpris_wake_fd, drained[:])
			if read_err != .NONE || got <= 0 {break}
		}
	}
}

worker: ^thread.Thread
quit: bool

// sd-bus messages arrive on the bus fd, which SDL does not watch. This thread
// services them and the handler wakes the UI through the SDL event.
@(private = "file")
service :: proc() {
	for !sync.atomic_load(&quit) {
		bus_service()
		if sync.atomic_load(&quit) {break}
		bus_wait(-1)
	}
}

start :: proc(wake: Wake) -> (ok: bool) {
	if worker != nil {return true}
	defer if !ok {close()}
	init_vtables()
	if sd_bus_default_user(&mpris_bus) < 0 {return false}
	if sd_bus_add_object_vtable(mpris_bus, nil, MPRIS_PATH, MPRIS_ROOT, &root_vtable[0], nil) < 0 {
		return false
	}
	if sd_bus_add_object_vtable(mpris_bus, nil, MPRIS_PATH, MPRIS_PLAYER, &player_vtable[0], nil) <
	   0 {
		return false
	}
	if sd_bus_request_name(mpris_bus, MPRIS_NAME, 0) < 0 {return false}
	if fd, err := linux.eventfd(0, {.NONBLOCK, .CLOEXEC}); err == .NONE {
		mpris_wake_fd = fd
	}
	sync.mutex_lock(&mpris_lock)
	mpris_wake = wake
	sync.mutex_unlock(&mpris_lock)
	sync.atomic_store(&quit, false)
	worker = thread.create_and_start(service)
	return worker != nil
}

poll :: proc() -> (command: Command, position_ms: int, ok: bool) {
	sync.mutex_lock(&mpris_lock)
	defer sync.mutex_unlock(&mpris_lock)
	if pending_head == pending_tail {return}
	command = pending_commands[pending_head]
	value := pending_values[pending_head]
	pending_head = (pending_head + 1) % MPRIS_QUEUE
	return command, int(value / 1000), true
}

@(private = "file")
copy_cstr :: proc(dst: []u8, src: string) {
	if len(dst) == 0 {return}
	n := min(len(src), len(dst) - 1)
	if n > 0 {mem.copy(raw_data(dst), raw_data(src), n)}
	dst[n] = 0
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
	notify := false
	if !have_last || track != last_track {
		sync.mutex_lock(&mpris_lock)
		copy_cstr(state.title[:], now.title)
		copy_cstr(state.artist[:], now.artist)
		copy_cstr(state.album[:], now.album)
		// A URL that does not fit would be truncated into a broken link; drop it.
		if len(now.art_url) < len(state.art_url) {
			copy_cstr(state.art_url[:], now.art_url)
		} else {
			state.art_url[0] = 0
		}
		state.duration_us = i64(now.duration_ms) * 1000
		changed_pending = true
		sync.mutex_unlock(&mpris_lock)
		notify = true
		delete(last_track)
		last_track = strings.clone(track)
	}
	if !have_last || now.status != last_status {
		sync.mutex_lock(&mpris_lock)
		state.playing = now.playing
		state.shuffle = now.shuffle
		state.repeat = now.repeat
		state.can_seek = now.can_seek
		state.can_next = now.can_next
		state.can_previous = now.can_previous
		state.volume = f64(now.volume)
		changed_pending = true
		sync.mutex_unlock(&mpris_lock)
		notify = true
		last_status = now.status
	}
	sync.mutex_lock(&mpris_lock)
	state.position_us = i64(now.position_ms) * 1000
	sync.mutex_unlock(&mpris_lock)
	if notify {notify_worker()}
	have_last = true
}

seeked :: proc(position_ms: int) {
	sync.mutex_lock(&mpris_lock)
	seeked_us = i64(position_ms) * 1000
	seeked_pending = true
	sync.mutex_unlock(&mpris_lock)
	notify_worker()
}

close :: proc() {
	sync.atomic_store(&quit, true)
	notify_worker()
	if worker != nil {
		thread.destroy(worker)
		worker = nil
	}
	if mpris_wake_fd >= 0 {
		_ = linux.close(mpris_wake_fd)
		mpris_wake_fd = -1
	}
	mpris_bus = sd_bus_flush_close_unref(mpris_bus)
	sync.mutex_lock(&mpris_lock)
	mpris_wake = nil
	sync.mutex_unlock(&mpris_lock)
	delete(last_track)
	last_track = ""
	have_last = false
}
