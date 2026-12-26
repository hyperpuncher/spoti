package main

import "core:sync"
import "core:testing"
import library "spotify/library"
import soloist "spotify/soloist"

@(test)
player_state_adopts_a_remote_device_only_without_active_soloist :: proc(t: ^testing.T) {
	app := App {
		soloist_device_id = "local",
	}
	remote := library.Result {
		kind = .Player_State,
		ok = true,
		player = {device_id = "phone", playing = true},
	}
	app_library_result(&remote, &app)
	testing.expect(t, app.remote_control)

	// A failed poll must not send the next play click to the local player.
	failed := library.Result {
		kind   = .Player_State,
		status = 429,
	}
	app_library_result(&failed, &app)
	testing.expect(t, app.remote_control)

	local := library.Result {
		kind = .Player_State,
		ok = true,
		player = {device_id = "local"},
	}
	app_library_result(&local, &app)
	testing.expect(t, !app.remote_control)

	app.soloist_snap = soloist.Snapshot {
		status = .Ready,
		state = {active = true, playing = true},
	}
	app.library_client.remote.device_id = "phone"
	app_library_result(&remote, &app)
	testing.expect(t, !app.remote_control)
	testing.expect_value(t, current_playback(&app).device_id, "local")
}

@(test)
sync_soloist_queue_enriches_album_and_artist_links_from_detail :: proc(t: ^testing.T) {
	app: App
	defer free_play_queue(&app.play_queue)
	detail := &app.library_client.detail
	detail.source, detail.id, detail.name = .Album, "alb1", "My Album"
	detail.rows = make([dynamic]library.Track_Row, context.temp_allocator)
	links := [1]library.Artist_Link{{name = "Band", uri = "spotify:artist:band1"}}
	append(
		&detail.rows,
		library.Track_Row{uri = "spotify:track:t1", artists = "Band", artist_links = links[:]},
	)

	app.soloist_snap = soloist.Snapshot {
		status = .Ready,
		state = {
			active = true,
			track = {
				uri = "spotify:track:t1",
				name = "Song One",
				artist = "Band",
				album = "My Album",
				cover = "https://img/1",
				duration_ms = 200_000,
			},
		},
	}
	append(
		&app.soloist_snap.queue,
		soloist.Track_Info {
			uri = "spotify:track:t2",
			name = "Song Two",
			artist = "Other",
			duration_ms = 180_000,
			queued = true,
		},
	)
	defer delete(app.soloist_snap.queue)

	sync_soloist_queue(&app)
	if !testing.expect_value(t, len(app.play_queue), 2) {return}
	testing.expect_value(t, app.play_index, 0)
	testing.expect_value(t, app.play_queue[0].album_uri, "spotify:album:alb1")
	if testing.expect_value(t, len(app.play_queue[0].artist_links), 1) {
		testing.expect_value(t, app.play_queue[0].artist_links[0].uri, "spotify:artist:band1")
	}
	testing.expect_value(t, app.play_queue[1].uri, "spotify:track:t2")
	testing.expect(t, app.play_queue[1].queued)
}

@(test)
optimistic_seek_holds_position_until_soloist_confirms :: proc(t: ^testing.T) {
	app: App
	stale := soloist.Playback_State {
		active = true,
		playing = true,
		position_ms = 30_000,
		timestamp_ms = 100_000,
		speed = 1,
		track = {uri = "spotify:track:t1", duration_ms = 200_000},
	}
	app.soloist_snap = {
		status = .Ready,
		state  = stale,
	}

	app_begin_optimistic_seek(&app, 120_000, now_ms = 105_000)
	// Next frame before Soloist confirms: must advance smoothly from 120s, not snap back to 35s.
	pos1 := app_resolve_displayed_ms(&app, stale, false, false, true, 105_050)
	testing.expect_value(t, pos1, 120_050)
	testing.expect(t, app.seek_pending_until_ms > 0)

	// Unrelated snapshot update (e.g. volume_changed carrying stale timestamp) still holds.
	pos2 := app_resolve_displayed_ms(&app, stale, true, false, true, 105_100)
	testing.expect_value(t, pos2, 120_100)
	testing.expect(t, app.seek_pending_until_ms > 0)

	// Confirmed position_sync clears the hold and hands over to Soloist.
	confirmed := stale
	confirmed.position_ms = 120_180
	confirmed.timestamp_ms = 105_180
	pos3 := app_resolve_displayed_ms(&app, confirmed, true, false, true, 105_200)
	testing.expect_value(t, pos3, 120_200)
	testing.expect_value(t, app.seek_pending_until_ms, i64(0))
}

@(test)
pending_play_throttles_and_times_out :: proc(t: ^testing.T) {
	app: App
	defer clear_pending_play(&app.pending_play)
	defer delete(app.toast)
	start := u64(10_000_000_000)
	set_pending_play(&app.pending_play, "spotify:album:1", "spotify:track:2", nil, start)

	app_advance_pending_play(&app, start + 100_000_000)
	expected_next := start + 100_000_000 + PENDING_PLAY_DEVICES_INTERVAL_NS
	testing.expect(t, app.pending_play.active && app.pending_play.activated)
	testing.expect_value(t, app.pending_play.next_devices_at, expected_next)

	// Earlier ticks do not re-arm device polling.
	app_advance_pending_play(&app, start + 500_000_000)
	testing.expect_value(t, app.pending_play.next_devices_at, expected_next)

	// Timeout clears pending_play so Connect is never stolen later.
	app_advance_pending_play(&app, start + PENDING_PLAY_TIMEOUT_NS)
	testing.expect(t, !app.pending_play.active)
}

@(test)
connect_handoff_preserves_remote_control_and_clears_pending_play :: proc(t: ^testing.T) {
	app: App
	defer soloist.free_snapshot(&app.soloist_snap)
	defer clear_pending_play(&app.pending_play)
	defer free_play_queue(&app.play_queue)
	defer free_play_queue(&app.play_previous)

	// Trailing Soloist update after a transfer keeps remote_control.
	app.soloist_snap = {
		status = .Ready,
		state = {active = true, playing = true},
	}
	app.remote_control = true
	app.soloist_client.status = .Ready
	app.soloist_client.state = {
		active      = true,
		playing     = true,
		position_ms = 5000,
	}
	sync.atomic_store(&app.soloist_client.version, 1)
	frame: Frame
	app_soloist_sync(&app, &frame)
	testing.expect(t, app.remote_control)

	// External deactivation clears pending_play and schedules bounded remote retries.
	app.remote_control = false
	set_pending_play(&app.pending_play, "spotify:album:1", "spotify:track:2", nil, 1_000_000_000)
	app.soloist_client.state = {
		active  = false,
		playing = false,
	}
	sync.atomic_store(&app.soloist_client.version, 2)
	app_soloist_sync(&app, &frame)
	testing.expect(t, !app.pending_play.active)
	testing.expect_value(t, app.remote_probe_retries, REMOTE_HANDOFF_RETRIES)

	// Adopting a remote device clears remaining handoff retries.
	remote := library.Result {
		kind = .Player_State,
		ok = true,
		player = {device_id = "phone", playing = true},
	}
	app_library_result(&remote, &app)
	testing.expect(t, app.remote_control)
	testing.expect_value(t, app.remote_probe_retries, 0)

	// A genuine inactive -> active transition takes control back.
	app.remote_probe_retries = 2
	app.soloist_client.state = {
		active  = true,
		playing = true,
	}
	sync.atomic_store(&app.soloist_client.version, 3)
	app_soloist_sync(&app, &frame)
	testing.expect(t, !app.remote_control)
	testing.expect_value(t, app.remote_probe_retries, 0)
}

@(test)
remote_playback_interpolates_and_schedules_early_refresh :: proc(t: ^testing.T) {
	app := App {
		remote_control   = true,
		remote_polled_at = 10_000_000_000,
		remote_synced_at = 10_000_000_000,
	}
	app.library_client.remote = {
		playing  = true,
		progress = 30_000,
		duration = 200_000,
	}
	testing.expect(t, app_is_playing(&app))
	testing.expect_value(t, app_remote_position_ms(&app, 11_250_000_000), 31_250)

	// Pausing freezes the interpolated position.
	app_set_remote_playing(&app, false, 11_250_000_000)
	testing.expect(t, !app_is_playing(&app))
	testing.expect_value(t, app_remote_position_ms(&app, 15_000_000_000), 31_250)

	// An early refresh deadline takes priority over the 5s poll.
	app.remote_refresh_at = 10_500_000_000 + REMOTE_ACTION_PROBE_NS
	deadline, ok := app_remote_probe_deadline(&app)
	testing.expect(t, ok)
	testing.expect_value(t, deadline, app.remote_refresh_at)

	// Remote Player_State syncs shuffle, repeat, volume, and unified Playback_View metadata.
	state_res := library.Result {
		kind = .Player_State,
		ok = true,
		player = {
			device_id = "phone",
			device = "Phone",
			playing = true,
			volume = 65,
			shuffle = true,
			repeat = true,
			uri = "spotify:track:r1",
			title = "Remote Song",
			artist = "Remote Band",
			album = "Remote Album",
			album_uri = "spotify:album:ra1",
			duration = 180_000,
		},
	}
	app.library_client.remote = state_res.player
	app_library_result(&state_res, &app)
	testing.expect(t, app.shuffle && app.repeat)
	testing.expect_value(t, app.volume, f32(0.65))
	pb := current_playback(&app)
	testing.expect_value(t, pb.source, Playback_Source.Remote)
	testing.expect_value(t, pb.title, "Remote Song")
	testing.expect_value(t, pb.album_uri, "spotify:album:ra1")
}

@(test)
remote_poll_reconciles_rtt_jitter_but_accepts_real_jumps :: proc(t: ^testing.T) {
	app := App {
		remote_control   = true,
		remote_synced_at = 10_000_000_000,
	}
	app.library_client.remote = {
		device_id = "phone",
		uri       = "spotify:track:t1",
		playing   = true,
		progress  = 30_000,
		duration  = 200_000,
	}
	now := u64(15_000_000_000) // predicted = 35_000 ms

	// Small HTTP RTT lag on the same playing track must not snap backward.
	lagging := library.Player_State {
		device_id = "phone",
		uri       = "spotify:track:t1",
		playing   = true,
		progress  = 34_750,
		duration  = 200_000,
	}
	reconcile_remote_progress(&app, &lagging, now)
	testing.expect_value(t, lagging.progress, 35_000)

	// A real remote seek beyond the drift tolerance snaps immediately.
	sought := lagging
	sought.progress = 90_000
	reconcile_remote_progress(&app, &sought, now)
	testing.expect_value(t, sought.progress, 90_000)

	// Pausing or changing tracks adopts the server position directly.
	paused := lagging
	paused.playing = false
	paused.progress = 34_750
	reconcile_remote_progress(&app, &paused, now)
	testing.expect_value(t, paused.progress, 34_750)

	next_track := lagging
	next_track.uri = "spotify:track:t2"
	next_track.progress = 120
	reconcile_remote_progress(&app, &next_track, now)
	testing.expect_value(t, next_track.progress, 120)
}

@(test)
play_start_suppresses_stale_activation_position_until_playback_starts :: proc(t: ^testing.T) {
	app: App
	app_begin_play_start(&app, 100_000)

	// Activation restores the previous session's paused timestamp (0:21); keep 0:00.
	stale_paused := soloist.Playback_State {
		active = true,
		playing = false,
		position_ms = 21_000,
		timestamp_ms = 100_200,
		track = {uri = "spotify:track:t1", duration_ms = 152_000},
	}
	testing.expect_value(
		t,
		app_resolve_displayed_ms(&app, stale_paused, true, true, false, 100_250),
		0,
	)

	// Pending play holds 0:00 even if activation reports an active playing session.
	app.pending_play.active = true
	stale_playing := stale_paused
	stale_playing.playing = true
	testing.expect_value(
		t,
		app_resolve_displayed_ms(&app, stale_playing, true, false, false, 100_300),
		0,
	)
	app.pending_play.active = false

	// Once the requested track starts playing from 0:00, release immediately.
	started := stale_paused
	started.playing = true
	started.position_ms = 0
	started.timestamp_ms = 100_400
	started.speed = 1
	testing.expect_value(
		t,
		app_resolve_displayed_ms(&app, started, true, false, false, 100_520),
		120,
	)
	testing.expect_value(t, app.play_start_until_ms, i64(0))
}
