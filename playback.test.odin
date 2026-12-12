package main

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
	testing.expect_value(t, footer_active_device(&app), "local")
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
