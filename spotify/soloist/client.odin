// Managed Soloist worker: owns binary download, silent background 90-day renewal,
// automatic crash rollback, child process lifecycle, and local WebSocket control.
package soloist

import diagnostic "../../diagnostic"
import credential "../credential"
import http "../http"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

Status :: enum {
	Disabled,
	Missing_Key,
	Downloading,
	Starting,
	Waiting_Pair,
	Ready,
	Error,
}

Command_Kind :: enum {
	Clear_Key,
	Set_Lossless,
	Retry,
	Activate,
	Play,
	Play_Uri,
	Pause,
	Next,
	Previous,
	Seek,
	Volume,
	Shuffle,
	Repeat, // value: 0=off, 1=context, 2=track
	Add_To_Queue,
}

Command :: struct {
	kind:  Command_Kind,
	text:  string,
	value: int,
	flag:  bool,
}

Snapshot :: struct {
	status:         Status,
	error:          string,
	download_done:  i64,
	download_total: i64,
	device_name:    string,
	build_version:  string,
	state:          Playback_State,
	queue:          [dynamic]Track_Info,
	previous:       [dynamic]Track_Info,
	queue_gen:      u64,
}

free_snapshot :: proc(s: ^Snapshot) {
	delete(s.error)
	delete(s.device_name)
	delete(s.build_version)
	free_playback_state(&s.state)
	free_queue(&s.queue)
	free_queue(&s.previous)
	s^ = {}
}

Client :: struct {
	mutex:          sync.Mutex,
	worker:         ^thread.Thread,
	waiter:         http.Waiter,
	stop_flag:      bool,
	on_wake:        proc(),
	device_name:    string,
	initial_volume: int,
	lossless:       bool,
	commands:       [dynamic]Command,
	// Protected by mutex:
	status:         Status,
	error:          string,
	download_done:  i64,
	download_total: i64,
	build_version:  string,
	state:          Playback_State,
	queue:          [dynamic]Track_Info,
	previous:       [dynamic]Track_Info,
	queue_gen:      u64,
	version:        u64, // atomic; bumped whenever Snapshot-visible fields change
}

start :: proc(
	c: ^Client,
	device_name: string,
	initial_volume := 80,
	lossless := false,
	on_wake: proc() = nil,
) {
	if c.worker != nil {return}
	c.device_name = strings.clone(device_name != "" ? device_name : "spoti")
	c.initial_volume = clamp(initial_volume, 0, 100)
	c.state.volume = -1
	c.lossless = lossless
	c.on_wake = on_wake
	c.waiter = http.waiter_open()
	c.stop_flag = false
	c.worker = thread.create_and_start_with_data(c, worker_main)
}

stop :: proc(c: ^Client) {
	if c.worker == nil {return}
	sync.atomic_store(&c.stop_flag, true)
	http.waiter_wake(&c.waiter)
	thread.join(c.worker)
	thread.destroy(c.worker)
	c.worker = nil
	http.waiter_close(&c.waiter)
	sync.guard(&c.mutex)
	for cmd in c.commands {delete(cmd.text)}
	delete(c.commands)
	c.commands = nil
	delete(c.device_name)
	delete(c.error)
	delete(c.build_version)
	free_playback_state(&c.state)
	free_queue(&c.queue)
	free_queue(&c.previous)
	c^ = {}
}

send :: proc(c: ^Client, kind: Command_Kind, text := "", value := 0, flag := false) {
	if c.worker == nil {return}
	{
		sync.guard(&c.mutex)
		append(
			&c.commands,
			Command{kind = kind, text = strings.clone(text), value = value, flag = flag},
		)
	}
	http.waiter_wake(&c.waiter)
}

snapshot :: proc(c: ^Client, allocator := context.allocator) -> Snapshot {
	sync.guard(&c.mutex)
	return {
		status = c.status,
		error = strings.clone(c.error, allocator),
		download_done = c.download_done,
		download_total = c.download_total,
		device_name = strings.clone(c.device_name, allocator),
		build_version = strings.clone(c.build_version, allocator),
		state = clone_playback_state(c.state, allocator),
		queue = clone_queue(c.queue[:], allocator),
		previous = clone_queue(c.previous[:], allocator),
		queue_gen = c.queue_gen,
	}
}

@(private)
notify_ui :: proc(c: ^Client) {
	if c.on_wake != nil {c.on_wake()}
}

@(private)
set_status :: proc(c: ^Client, status: Status, err := "") {
	changed := false
	{
		sync.guard(&c.mutex)
		if c.status != status || c.error != err {
			c.status = status
			delete(c.error)
			c.error = strings.clone(err)
			sync.atomic_add(&c.version, 1)
			changed = true
		}
	}
	if changed {notify_ui(c)}
}

@(private)
on_download_progress :: proc(downloaded, total: i64, user: rawptr) {
	c := (^Client)(user)
	changed := false
	{
		sync.guard(&c.mutex)
		if downloaded != c.download_done || total != c.download_total {
			c.download_done = downloaded
			c.download_total = total
			sync.atomic_add(&c.version, 1)
			changed = true
		}
	}
	if changed {notify_ui(c)}
}

@(private)
read_ws_port :: proc(data_dir: string) -> (port: u16, ok: bool) {
	port_path := fmt.tprintf("%s/ws.port", data_dir)
	addr_path := fmt.tprintf("%s/ws.addr", data_dir)
	port_bytes, perr := os.read_entire_file(port_path, context.temp_allocator)
	if perr != nil {return}
	addr_bytes, aerr := os.read_entire_file(addr_path, context.temp_allocator)
	if aerr != nil {return}
	if strings.trim_space(string(addr_bytes)) != "127.0.0.1" {return}
	n, parsed := strconv.parse_int(strings.trim_space(string(port_bytes)))
	if !parsed || n <= 0 || n > 65535 {return}
	return u16(n), true
}

@(private)
drain_commands :: proc(c: ^Client, out: ^[dynamic]Command) {
	sync.guard(&c.mutex)
	for cmd in c.commands {append(out, cmd)}
	clear(&c.commands)
}

@(private)
load_api_key :: proc() -> (key: string, ok: bool) {
	if env, found := os.lookup_env("SPOTI_SOLOIST_KEY", context.temp_allocator); found {
		if trimmed := strings.trim_space(env); len(trimmed) > 0 {
			return strings.clone(trimmed), true
		}
	}
	return credential.load(.Soloist_Key)
}

@(private)
select_or_download_build :: proc(
	c: ^Client,
	builds_dir: string,
	trial: ^Trial,
) -> (
	build: Build,
	ok: bool,
) {
	at := now_unix()
	for name in ([3]string{"pending.json", "current.json", "previous.json"}) {
		saved := load_saved_build(builds_dir, name, at) or_continue
		if !trial_is_bad(trial^, saved.digest) {
			if name != "current.json" {adopt_build(builds_dir, saved, trial^)}
			return saved, true
		}
		free_build(&saved)
		if name == "pending.json" {_ = os.remove(fmt.tprintf("%s/pending.json", builds_dir))}
	}
	set_status(c, .Downloading)
	fresh, downloaded := download_build(builds_dir, &c.stop_flag, on_download_progress, c)
	if !downloaded {return {}, false}
	if trial_is_bad(trial^, fresh.digest) {
		free_build(&fresh)
		return {}, false
	}
	adopt_build(builds_dir, fresh, trial^)
	return fresh, true
}

@(private)
worker_main :: proc(raw: rawptr) {
	context.logger = diagnostic.logger()
	c := (^Client)(raw)
	root, root_ok := soloist_root()
	if !root_ok {
		set_status(c, .Error, "Could not create Soloist data directory")
		return
	}
	defer delete(root)
	builds_dir := builds_root(root)
	defer delete(builds_dir)
	data_dir := data_root(root)
	defer delete(data_dir)
	cache_dir := fmt.aprintf("%s/cache", data_dir)
	defer delete(cache_dir)
	_ = os.make_directory_all(cache_dir)

	if _, supported := artifact_name(); !supported {
		set_status(c, .Disabled)
		return
	}

	pending_cmds := make([dynamic]Command)
	defer {
		for cmd in pending_cmds {delete(cmd.text)}
		delete(pending_cmds)
	}

	clear_bad := false
	for !sync.atomic_load(&c.stop_flag) {
		free_all(context.temp_allocator)
		if retry, _ := apply_idle_commands(c, &pending_cmds); retry {clear_bad = true}

		key, found := load_api_key()
		if !found || len(key) == 0 {
			set_status(c, .Missing_Key)
			http.waiter_wait(&c.waiter, nil, 60_000)
			continue
		}

		lock, owns_daemon := try_acquire_lock(data_dir)
		if !owns_daemon {
			delete(key)
			if saved, ok := load_pointer(builds_dir, "current.json"); ok {
				set_build_version(c, saved.version)
				free_build(&saved)
			}
			set_status(c, .Starting)
			log.info("soloist another spoti owns daemon; attaching as client")
			run_session(c, nil, builds_dir, data_dir, nil, nil, &pending_cmds)
			continue
		}

		err_msg := run_owned_iteration(
			c,
			builds_dir,
			data_dir,
			cache_dir,
			key,
			&lock,
			&pending_cmds,
			clear_bad,
		)
		delete(key)
		clear_bad = false
		if err_msg != "" && !sync.atomic_load(&c.stop_flag) {
			set_status(c, .Error, err_msg)
			clear_bad = wait_for_retry(c, &pending_cmds)
		}
	}
}

@(private)
run_owned_iteration :: proc(
	c: ^Client,
	builds_dir, data_dir, cache_dir, key: string,
	lock: ^Daemon_Lock,
	pending_cmds: ^[dynamic]Command,
	clear_bad: bool,
) -> (
	err_msg: string,
) {
	defer release_lock(lock)
	trial := load_trial(builds_dir)
	defer free_trial(&trial)
	if clear_bad && trial_clear_bad(&trial) {save_trial(builds_dir, trial)}

	build, have_build := select_or_download_build(c, builds_dir, &trial)
	if !have_build {return "Could not download Soloist from Spotify"}
	defer free_build(&build)

	set_build_version(c, build.version)
	set_status(c, .Starting)

	cleanup_stale_pid(data_dir)
	apply_quality_prefs(data_dir, sync.atomic_load(&c.lossless))
	_ = os.remove(fmt.tprintf("%s/ws.port", data_dir))
	_ = os.remove(fmt.tprintf("%s/ws.addr", data_dir))

	vol_str := fmt.tprintf("%d", clamp(sync.atomic_load(&c.initial_volume), 0, 100))
	exe := build_exe_path(builds_dir, build, context.temp_allocator)
	args := []string {
		"--device-name",
		c.device_name,
		"--api-key",
		key,
		"--ws",
		"127.0.0.1:0",
		"--initial-volume",
		vol_str,
		"--cache-size",
		"512",
		"--data-dir",
		data_dir,
		"--cache-dir",
		cache_dir,
	}
	child, started := start_process(exe, args)
	if !started {return "Could not start Soloist"}
	defer stop_process(&child)

	run_session(c, &child, builds_dir, data_dir, &build, &trial, pending_cmds)
	return ""
}

@(private)
set_build_version :: proc(c: ^Client, version: string) {
	sync.guard(&c.mutex)
	if c.build_version == version {return}
	delete(c.build_version)
	c.build_version = strings.clone(version)
	sync.atomic_add(&c.version, 1)
}

@(private)
apply_idle_commands :: proc(
	c: ^Client,
	pending_cmds: ^[dynamic]Command,
) -> (
	clear_bad, wake: bool,
) {
	drain_commands(c, pending_cmds)
	for cmd in pending_cmds^ {
		#partial switch cmd.kind {
		case .Retry:
			clear_bad = true
			wake = true
		case .Clear_Key:
			_ = credential.clear(.Soloist_Key)
			wake = true
		case .Set_Lossless:
			sync.atomic_store(&c.lossless, cmd.flag)
		}
		delete(cmd.text)
	}
	clear(pending_cmds)
	return
}

// Stay on .Error until the user clicks Try Again, clears the key, or quits,
// instead of looping CDN downloads every few seconds.
@(private)
wait_for_retry :: proc(c: ^Client, pending_cmds: ^[dynamic]Command) -> (clear_bad: bool) {
	for !sync.atomic_load(&c.stop_flag) {
		retry, wake := apply_idle_commands(c, pending_cmds)
		if retry {clear_bad = true}
		if wake {return}
		http.waiter_wait(&c.waiter, nil, 60_000)
	}
	return
}

@(private)
run_session :: proc(
	c: ^Client,
	child: ^Process,
	builds_dir, data_dir: string,
	build: ^Build,
	trial: ^Trial,
	pending_cmds: ^[dynamic]Command,
) {
	started_at := time.now()
	port: u16
	ready := false
	deadline := time.tick_add(time.tick_now(), 20 * time.Second)
	owns_child := child != nil
	for !sync.atomic_load(&c.stop_flag) {
		if owns_child {
			exited, exit_code := poll_process(child)
			if exited {
				handle_early_exit(builds_dir, build^, trial, exit_code)
				return
			}
		} else if probe, acquired := try_acquire_lock(data_dir); acquired {
			release_lock(&probe)
			return
		}
		if p, ok := read_ws_port(data_dir); ok {
			port = p
			ready = true
			break
		}
		if time.tick_diff(time.tick_now(), deadline) <= 0 {
			log.error("soloist startup timed out waiting for ws.port")
			return
		}
		http.waiter_wait(&c.waiter, nil, 100)
	}
	if !ready || sync.atomic_load(&c.stop_flag) {return}

	ws, ws_ok := http.ws_open(fmt.tprintf("ws://127.0.0.1:%d", port), &c.stop_flag)
	if !ws_ok {
		log.warn("soloist local WebSocket connect failed")
		if !owns_child {http.waiter_wait(&c.waiter, nil, 250)}
		return
	}
	defer http.ws_close(&ws)

	log.infof("soloist connected ws port=%d", port)
	_ = send_simple(&ws, "get_auth_state", &c.stop_flag)

	proved := !owns_child || !trial_on_trial(trial^, build.digest)
	last_update_check := time.now()
	staged_update := owns_child && os.exists(fmt.tprintf("%s/pending.json", builds_dir))
	is_active := false
	// Soloist emits auth_state(logged_in=false) for ~200ms while restoring a
	// stored session from settings/Users. Keep .Starting during that grace window
	// so normal launches never flash the pairing screen.
	pair_grace :=
		has_stored_session(data_dir) ? time.tick_add(time.tick_now(), 3 * time.Second) : time.Tick{}
	logged_in := false

	for !sync.atomic_load(&c.stop_flag) {
		free_all(context.temp_allocator)
		if owns_child {
			exited, exit_code := poll_process(child)
			if exited {
				if !proved {handle_early_exit(builds_dir, build^, trial, exit_code)}
				return
			}

			if !proved && time.since(started_at) >= TRIAL_DURATION {
				if trial_proved(trial, build^) {save_trial(builds_dir, trial^)}
				proved = true
			}

			// Seamless background 90-day renewal: download silently into pending.json
			// without interrupting playback, and swap only while inactive.
			if !staged_update && time.since(last_update_check) >= time.Hour {
				last_update_check = time.now()
				at := now_unix()
				if build_due(build^, at, trial_waiting(trial^, build^)) {
					build.checked = at
					_ = save_pointer(builds_dir, "current.json", build^)
					if fresh, ok := download_build(builds_dir, &c.stop_flag); ok {
						if fresh.digest != build.digest && !trial_is_bad(trial^, fresh.digest) {
							_ = save_pointer(builds_dir, "pending.json", fresh)
							staged_update = true
							log.infof("soloist staged background update version=%s", fresh.version)
						}
						free_build(&fresh)
					}
				}
			}
			if staged_update && !is_active {
				log.info("soloist applying staged update while idle")
				return
			}
		}
		if !logged_in && pair_grace != {} && time.tick_diff(time.tick_now(), pair_grace) <= 0 {
			pair_grace = {}
			set_status(c, .Waiting_Pair)
		}

		drain_commands(c, pending_cmds)
		should_restart := false
		for cmd in pending_cmds^ {
			switch cmd.kind {
			case .Clear_Key:
				_ = credential.clear(.Soloist_Key)
				should_restart = true
			case .Set_Lossless:
				if sync.atomic_exchange(&c.lossless, cmd.flag) != cmd.flag {
					should_restart = true
				}
			case .Retry:
				should_restart = true
			case .Activate:
				_ = send_simple(&ws, "activate", &c.stop_flag)
			case .Play:
				if !is_active {_ = send_simple(&ws, "activate", &c.stop_flag)}
				_ = send_simple(&ws, "play", &c.stop_flag)
			case .Play_Uri:
				if !is_active {_ = send_simple(&ws, "activate", &c.stop_flag)}
				_ = send_uri(&ws, "play", cmd.text, &c.stop_flag)
			case .Pause:
				_ = send_simple(&ws, "pause", &c.stop_flag)
			case .Next:
				_ = send_simple(&ws, "skip_next", &c.stop_flag)
			case .Previous:
				_ = send_simple(&ws, "skip_prev", &c.stop_flag)
			case .Seek:
				_ = send_cmd(&ws, struct {
						type, command: string,
						position_ms:   int,
					}{"command", "seek", max(0, cmd.value)}, &c.stop_flag)
			case .Volume:
				vol := clamp(cmd.value, 0, 100)
				sync.atomic_store(&c.initial_volume, vol)
				_ = send_cmd(&ws, struct {
						type, command: string,
						volume:        int,
					}{"command", "set_volume", vol}, &c.stop_flag)
			case .Shuffle:
				_ = send_bool(&ws, "set_shuffle", cmd.flag, &c.stop_flag)
			case .Repeat:
				switch cmd.value {
				case 2:
					// track
					_ = send_bool(&ws, "set_repeat_context", false, &c.stop_flag)
					_ = send_bool(&ws, "set_repeat_track", true, &c.stop_flag)
				case 1:
					// context
					_ = send_bool(&ws, "set_repeat_track", false, &c.stop_flag)
					_ = send_bool(&ws, "set_repeat_context", true, &c.stop_flag)
				case:
					// off
					_ = send_bool(&ws, "set_repeat_track", false, &c.stop_flag)
					_ = send_bool(&ws, "set_repeat_context", false, &c.stop_flag)
				}
			case .Add_To_Queue:
				_ = send_uri(&ws, "add_to_queue", cmd.text, &c.stop_flag)
			}
			delete(cmd.text)
		}
		clear(pending_cmds)
		if should_restart {return}

		for {
			body, has_msg, ws_alive := http.ws_read(&ws)
			if !ws_alive {
				log.warn("soloist local WebSocket disconnected")
				return
			}
			if !has_msg {break}
			kind: Message_Kind
			parsed: bool
			was_logged_in := false
			was_active := false
			now_logged_in := false
			now_playing := false
			err_msg := ""
			{
				sync.guard(&c.mutex)
				was_logged_in = c.state.logged_in
				was_active = c.state.active
				kind, parsed = apply_ws_message(body, &c.state, &c.queue, &c.previous, &err_msg)
				if parsed {
					now_logged_in = c.state.logged_in
					is_active = c.state.active
					now_playing = c.state.playing
					if c.state.volume >= 0 {
						sync.atomic_store(&c.initial_volume, clamp(c.state.volume, 0, 100))
					}
					if kind == .Queue_Changed {c.queue_gen += 1}
					if kind not_in (bit_set[Message_Kind]{.Command_Result, .Error, .None}) {
						sync.atomic_add(&c.version, 1)
					}
				}
			}
			if !parsed {continue}
			#partial switch kind {
			case .Auth_State:
				log.debugf("soloist auth_state logged_in=%v active=%v", now_logged_in, is_active)
				logged_in = now_logged_in
				if now_logged_in {
					pair_grace = {}
					set_status(c, .Ready)
					if !was_logged_in {
						_ = send_simple(&ws, "get_state", &c.stop_flag)
						_ = send_get_queue(&ws, &c.stop_flag)
					}
				} else if pair_grace == {} || time.tick_diff(time.tick_now(), pair_grace) <= 0 {
					pair_grace = {}
					set_status(c, .Waiting_Pair)
				}
			case .Error:
				log.warnf("soloist ws error=%s", err_msg)
			case .Playback_State, .Track_Changed:
				if now_playing && !proved {
					if trial_proved(trial, build^) {save_trial(builds_dir, trial^)}
					proved = true
				}
				if kind == .Track_Changed {_ = send_get_queue(&ws, &c.stop_flag)}
				notify_ui(c)
			case .Device_Changed:
				if !was_active && is_active {
					_ = send_simple(&ws, "get_state", &c.stop_flag)
					_ = send_get_queue(&ws, &c.stop_flag)
				}
				notify_ui(c)
			case .Playback_Changed,
			     .Volume_Changed,
			     .Context_Changed,
			     .Options_Changed,
			     .Position_Sync,
			     .Queue_Changed:
				notify_ui(c)
			}
		}

		wait_ms: i32 = 2000
		if pair_grace != {} {
			rem := time.tick_diff(time.tick_now(), pair_grace) / time.Millisecond
			wait_ms = clamp(i32(rem), 1, 2000)
		}
		http.waiter_wait(&c.waiter, &ws, wait_ms)
	}
}

@(private)
has_stored_session :: proc(data_dir: string) -> bool {
	users_dir := fmt.tprintf("%s/settings/Users", data_dir)
	entries, err := os.read_all_directory_by_path(users_dir, context.temp_allocator)
	if err != nil {return false}
	for entry in entries {
		if entry.type == .Directory {return true}
	}
	return false
}

@(private)
send_cmd :: proc(ws: ^http.WebSocket, payload: $T, cancel: ^bool) -> bool {
	data, err := json.marshal(payload, allocator = context.temp_allocator)
	if err != nil {return false}
	return http.ws_write(ws, data, cancel)
}

@(private)
send_simple :: proc(ws: ^http.WebSocket, name: string, cancel: ^bool) -> bool {
	return send_cmd(ws, struct {
			type, command: string,
		}{"command", name}, cancel)
}

@(private)
send_uri :: proc(ws: ^http.WebSocket, name, uri: string, cancel: ^bool) -> bool {
	return send_cmd(ws, struct {
			type, command, uri: string,
		}{"command", name, uri}, cancel)
}

@(private)
send_bool :: proc(ws: ^http.WebSocket, name: string, enabled: bool, cancel: ^bool) -> bool {
	return send_cmd(ws, struct {
			type, command: string,
			enabled:       bool,
		}{"command", name, enabled}, cancel)
}

@(private)
send_get_queue :: proc(ws: ^http.WebSocket, cancel: ^bool) -> bool {
	return send_cmd(ws, struct {
			type, command: string,
			limit:         int,
		}{"command", "get_queue", 0}, cancel)
}

@(private)
handle_early_exit :: proc(builds_dir: string, build: Build, trial: ^Trial, exit_code: int) {
	log.warnf("soloist exited early code=%d version=%s", exit_code, build.version)
	if exit_code == 0 {return}
	if exit_code == 10 {
		_ = os.remove(fmt.tprintf("%s/current.json", builds_dir))
		return
	}
	if trial_crashed(trial, build) {
		log.errorf("soloist marked build bad version=%s", build.version)
	}
	save_trial(builds_dir, trial^)
}
