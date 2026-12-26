package soloist

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
parse_version_and_expiry_enforce_90_day_window :: proc(t: ^testing.T) {
	now := i64(1_800_000_000)
	ver, built, ok := parse_version("soloist 1.2.3 (abc) build 1799900000", now)
	defer delete(ver)
	testing.expect(t, ok)
	testing.expect_value(t, ver, "1.2.3")
	testing.expect_value(t, built, i64(1_799_900_000))

	_, _, expired_ok := parse_version("soloist 1.2.3 build 1790000000", now)
	testing.expect(t, !expired_ok)

	b := Build {
		version = "1.2.3",
		built   = now - 61 * DAY,
		checked = now - 2 * DAY,
		digest  = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
	}
	testing.expect(t, build_usable(b, now))
	testing.expect(t, build_due(b, now, false))
	b.checked = now - 60
	testing.expect(t, !build_due(b, now, false))
}

@(test)
trial_marks_unproven_build_bad_after_two_early_crashes :: proc(t: ^testing.T) {
	trial: Trial
	defer free_trial(&trial)
	b := Build {
		version = "1.0.0",
		built   = 1_800_000_000,
		digest  = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
	}
	testing.expect(t, trial_on_trial(trial, b.digest))
	testing.expect(t, !trial_crashed(&trial, b))
	testing.expect(t, trial_crashed(&trial, b))
	testing.expect(t, trial_is_bad(trial, b.digest))

	b2 := Build {
		version = "1.1.0",
		built   = 1_800_100_000,
		digest  = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
	}
	testing.expect(t, trial_proved(&trial, b2))
	testing.expect(t, !trial_on_trial(trial, b2.digest))
	testing.expect(t, !trial_crashed(&trial, b2))
	testing.expect(t, !trial_crashed(&trial, b2))
	testing.expect(t, trial_crashed(&trial, b2))
	testing.expect(t, trial_is_bad(trial, b2.digest))
}

@(test)
apply_ws_message_updates_state_and_queue_across_events :: proc(t: ^testing.T) {
	state: Playback_State
	queue: [dynamic]Track_Info
	defer free_playback_state(&state)
	defer free_queue(&queue)

	auth_json := `{"type":"auth_state","logged_in":true,"is_active":true,"device_name":"spoti"}`
	k, ok := apply_ws_message(transmute([]u8)auth_json, &state, &queue)
	testing.expect(t, ok && k == .Auth_State && state.logged_in && state.active)

	state_json := `{"type":"playback_state","is_active":true,"status":"playing","volume":64,"position":{"position_ms":12340,"timestamp_ms":0,"speed":1},"context":{"uri":"spotify:album:abc"},"options":{"shuffle":true,"repeat":"track"},"item":{"uri":"spotify:track:t1","entity_type":"track","decorations":{"identity":{"name":"Song One"},"playback":{"duration_ms":180000},"visual_identity":{"cover":[{"url":"https://i.scdn.co/image/small","size":"small"},{"url":"https://i.scdn.co/image/def","size":"default"}]},"parent":{"entity":{"uri":"spotify:album:abc","decorations":{"identity":{"name":"Album One"}}}},"creators":[{"entity":{"uri":"spotify:artist:a1","decorations":{"identity":{"name":"Artist A"}}}},{"entity":{"uri":"spotify:artist:a2","decorations":{"identity":{"name":"Artist B"}}}}]}}}`
	k, ok = apply_ws_message(transmute([]u8)state_json, &state, &queue)
	testing.expect(t, ok && k == .Playback_State && state.playing)
	testing.expect_value(t, state.repeat, Repeat_Mode.Track)
	testing.expect_value(t, state.volume, 64)
	testing.expect_value(t, state.position_ms, 12340)
	testing.expect_value(t, state.track.name, "Song One")
	testing.expect_value(t, state.track.artist, "Artist A, Artist B")
	testing.expect_value(t, state.track.cover, "https://i.scdn.co/image/def")

	vol_json := `{"type":"volume_changed","volume":42}`
	k, ok = apply_ws_message(transmute([]u8)vol_json, &state, &queue)
	testing.expect(t, ok && k == .Volume_Changed && state.volume == 42)

	pause_json := `{"type":"playback_changed","status":"paused"}`
	k, ok = apply_ws_message(transmute([]u8)pause_json, &state, &queue)
	testing.expect(t, ok && k == .Playback_Changed && !state.playing)

	previous: [dynamic]Track_Info
	defer free_queue(&previous)
	queue_json := `{"type":"queue_changed","previous":[{"source":"context","item":{"uri":"spotify:track:t0","entity_type":"track","decorations":{"identity":{"name":"Earlier Song"},"playback":{"duration_ms":170000,"content_ratings":["explicit"]},"creators":[{"entity":{"uri":"spotify:artist:a0","decorations":{"identity":{"name":"Artist Z"}}}}]}}}],"upcoming":[{"source":"queue","item":{"uri":"spotify:track:t2","entity_type":"track","decorations":{"identity":{"name":"Queued Track"},"playback":{"duration_ms":200000},"creators":[{"entity":{"uri":"spotify:artist:a3","decorations":{"identity":{"name":"Artist C"}}}}]}}},{"source":"context","item":{"uri":"spotify:media:dj123","entity_type":"unknown","decorations":{"playback":{"duration_ms":0}}}}]}`
	k, ok = apply_ws_message(transmute([]u8)queue_json, &state, &queue, &previous)
	testing.expect(t, ok && k == .Queue_Changed && len(queue) == 2 && len(previous) == 1)
	testing.expect(t, queue[0].queued && !queue[0].commentary)
	testing.expect_value(t, queue[0].name, "Queued Track")
	testing.expect(t, queue[1].commentary)
	testing.expect_value(t, previous[0].name, "Earlier Song")
	testing.expect(t, previous[0].explicit)
	testing.expect_value(t, len(state.track.artists), 2)
}


@(test)
quality_prefs_writes_very_high_or_lossless_and_preserves_other_keys :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "spoti-soloist-prefs-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer _ = os.remove_all(dir)
	settings := fmt.tprintf("%s/settings", dir)
	_ = os.make_directory_all(settings)
	prefs := fmt.tprintf("%s/prefs", settings)
	_ = os.write_entire_file(
		prefs,
		transmute([]u8)string("app.locale=\"en\"\naudio.play_bitrate_enumeration=2\n"),
	)

	apply_quality_prefs(dir, false)
	raw1, rerr1 := os.read_entire_file(prefs, context.temp_allocator)
	if !testing.expect(t, rerr1 == nil) {return}
	s1 := string(raw1)
	testing.expect(t, strings.contains(s1, "app.locale=\"en\"\n"))
	testing.expect(t, strings.contains(s1, "audio.play_bitrate_enumeration=4\n"))
	testing.expect(t, strings.contains(s1, "audio.play_bitrate_non_metered_enumeration=4\n"))
	testing.expect(t, !strings.contains(s1, "audio.play_bitrate_enumeration=2"))

	apply_quality_prefs(dir, true)
	apply_quality_prefs(dir, true)
	raw2, rerr2 := os.read_entire_file(prefs, context.temp_allocator)
	if !testing.expect(t, rerr2 == nil) {return}
	testing.expect_value(
		t,
		string(raw2),
		"app.locale=\"en\"\naudio.play_bitrate_enumeration=5\naudio.play_bitrate_non_metered_enumeration=5\n",
	)
}

@(test)
pointers_trial_and_gc_round_trip_on_disk :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "spoti-soloist-builds-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer _ = os.remove_all(dir)

	b1 := Build {
		version = "1.0.0",
		built   = 1_800_000_000,
		checked = 1_800_000_100,
		digest  = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
	}
	b2 := Build {
		version = "1.1.0",
		built   = 1_800_100_000,
		checked = 1_800_100_100,
		digest  = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
	}
	stale := fmt.tprintf("%s/staging-stale", dir)
	d1 := fmt.tprintf("%s/%s", dir, b1.digest)
	d2 := fmt.tprintf("%s/%s", dir, b2.digest)
	_ = os.make_directory_all(d1)
	trial: Trial
	defer free_trial(&trial)
	adopt_build(dir, b1, trial)
	_ = os.make_directory_all(d2)
	_ = os.make_directory_all(stale)
	adopt_build(dir, b2, trial)

	cur, cur_ok := load_pointer(dir, "current.json")
	defer free_build(&cur)
	prev, prev_ok := load_pointer(dir, "previous.json")
	defer free_build(&prev)
	testing.expect(t, cur_ok && cur.version == "1.1.0" && cur.digest == b2.digest)
	testing.expect(t, prev_ok && prev.version == "1.0.0" && prev.digest == b1.digest)
	testing.expect(t, os.exists(d1) && os.exists(d2) && !os.exists(stale))

	_ = trial_proved(&trial, b2)
	save_trial(dir, trial)
	loaded := load_trial(dir)
	defer free_trial(&loaded)
	testing.expect_value(t, loaded.proven, b2.digest)
}

@(test)
playback_changed_freezes_position_on_pause_and_reanchors_on_resume :: proc(t: ^testing.T) {
	now_ms := time.to_unix_nanoseconds(time.now()) / 1_000_000
	state := Playback_State {
		logged_in = true,
		active = true,
		playing = true,
		position_ms = 30_000,
		timestamp_ms = now_ms - 5_000,
		speed = 1,
		track = {uri = strings.clone("spotify:track:t1"), duration_ms = 200_000},
	}
	queue: [dynamic]Track_Info
	defer free_playback_state(&state)
	defer free_queue(&queue)

	pause_json := `{"type":"playback_changed","status":"paused"}`
	kind, ok := apply_ws_message(transmute([]u8)pause_json, &state, &queue)
	testing.expect(t, ok && kind == .Playback_Changed && !state.playing)
	testing.expect(t, state.position_ms >= 34_500 && state.position_ms <= 36_000)
	paused_pos := current_position_ms_at(state, time.to_unix_nanoseconds(time.now()) / 1_000_000)
	testing.expect_value(t, paused_pos, state.position_ms)

	// Simulate pausing for 10 seconds before resuming: resume must not jump ahead.
	state.timestamp_ms -= 10_000
	play_json := `{"type":"playback_changed","status":"playing"}`
	kind, ok = apply_ws_message(transmute([]u8)play_json, &state, &queue)
	testing.expect(t, ok && kind == .Playback_Changed && state.playing)
	resumed_pos := current_position_ms_at(state, time.to_unix_nanoseconds(time.now()) / 1_000_000)
	testing.expect(t, resumed_pos >= paused_pos && resumed_pos <= paused_pos + 500)
}

@(test)
daemon_lock_is_exclusive_and_clean_exit_does_not_mark_build_bad :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "spoti-soloist-lock-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer _ = os.remove_all(dir)

	lock1, ok1 := try_acquire_lock(dir)
	testing.expect(t, ok1)
	defer release_lock(&lock1)

	lock2, ok2 := try_acquire_lock(dir)
	testing.expect(t, !ok2)
	release_lock(&lock2)

	release_lock(&lock1)
	lock3, ok3 := try_acquire_lock(dir)
	testing.expect(t, ok3)
	release_lock(&lock3)

	b := Build {
		version = "2.0.0.26",
		built   = 1_800_000_000,
		digest  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
	}
	trial: Trial
	defer free_trial(&trial)
	prev_logger := context.logger
	context.logger = log.nil_logger()
	defer context.logger = prev_logger
	for _ in 0 ..< 4 {
		handle_early_exit(dir, b, &trial, 0)
	}
	testing.expect(t, !trial_is_bad(trial, b.digest) && trial.crashes == 0)

	handle_early_exit(dir, b, &trial, 1)
	handle_early_exit(dir, b, &trial, 1)
	testing.expect(t, trial_is_bad(trial, b.digest))

	testing.expect(t, trial_clear_bad(&trial))
	testing.expect(t, !trial_is_bad(trial, b.digest) && len(trial.bad) == 0)
}

@(test)
device_changed_preserves_live_playing_status_across_handoff :: proc(t: ^testing.T) {
	now_ms := time.to_unix_nanoseconds(time.now()) / 1_000_000
	state := Playback_State {
		logged_in = true,
		active = true,
		playing = true,
		position_ms = 20_000,
		timestamp_ms = now_ms - 2_000,
		speed = 1,
		track = {uri = strings.clone("spotify:track:t1"), duration_ms = 200_000},
	}
	queue: [dynamic]Track_Info
	defer free_playback_state(&state)
	defer free_queue(&queue)

	// Switching away freezes position while inactive without wiping live playing status.
	deact := `{"type":"device_changed","is_active":false}`
	kind, ok := apply_ws_message(transmute([]u8)deact, &state, &queue)
	testing.expect(t, ok && kind == .Device_Changed && !state.active && state.playing)
	pos_away := current_position_ms_at(state, now_ms + 5_000)
	testing.expect_value(t, pos_away, state.position_ms)

	// Switching back to spoti keeps playing=true immediately even before get_state returns.
	react := `{"type":"device_changed","is_active":true}`
	kind, ok = apply_ws_message(transmute([]u8)react, &state, &queue)
	testing.expect(t, ok && kind == .Device_Changed && state.active && state.playing)
}
