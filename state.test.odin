package main

import "core:slice"
import "core:testing"
import library "spotify/library"

@(test)
state_round_trip_preserves_preferences_and_order :: proc(t: ^testing.T) {
	loaded := parse_state(
		`{"web_api_resume_ns":1831234567890123456,"sidebar_width":99999,"volume":0.8,"tab":"Artists","sort":{"Albums":"Played","Playlists":"Default","Artists":"Played"},"pinned":["spotify:playlist:a","spotify:playlist:b"],"recent":["spotify:playlist:c"]}`,
	)
	defer free_state(&loaded)
	testing.expect_value(t, loaded.web_api_resume_ns, i64(1831234567890123456))
	testing.expect_value(t, loaded.sidebar_width, f32(SIDEBAR_MAX))
	testing.expect_value(t, loaded.volume, f32(0.8))
	testing.expect_value(t, loaded.tab, library.Kind.Artists)
	testing.expect_value(t, loaded.sort[.Albums], Sort.Played)
	testing.expect_value(t, loaded.sort[.Playlists], Sort.Default)
	testing.expect_value(t, loaded.sort[.Artists], Sort.Played)
	testing.expect_value(t, len(loaded.pinned), 2)
	testing.expect_value(t, loaded.pinned[0], "spotify:playlist:a")
	testing.expect_value(t, loaded.pinned[1], "spotify:playlist:b")

	encoded := format_state(&loaded)
	defer delete(encoded)
	decoded := parse_state(encoded)
	defer free_state(&decoded)
	testing.expect_value(t, decoded.web_api_resume_ns, loaded.web_api_resume_ns)
	testing.expect_value(t, decoded.sidebar_width, loaded.sidebar_width)
	testing.expect_value(t, decoded.volume, loaded.volume)
	testing.expect_value(t, decoded.tab, loaded.tab)
	testing.expect_value(t, decoded.sort, loaded.sort)
	testing.expect(t, slice.equal(decoded.pinned[:], loaded.pinned[:]))

	// Missing, corrupt, and retired values all use the same defaults.
	for input in ([]string{"{}", `{"sidebar_width":"abc","tab":"unexpected"}`, `{"sort":{"Albums":"Added"}}`}) {
		fallback := parse_state(input)
		defer free_state(&fallback)
		testing.expect_value(t, fallback.web_api_resume_ns, i64(0))
		testing.expect_value(t, fallback.sidebar_width, DEFAULT_SIDEBAR_WIDTH)
		testing.expect_value(t, fallback.volume, DEFAULT_VOLUME)
		testing.expect_value(t, fallback.tab, library.Kind.Playlists)
		testing.expect_value(t, fallback.sort, default_state().sort)
	}
	invalid_deadline := parse_state(`{"web_api_resume_ns":-1}`)
	defer free_state(&invalid_deadline)
	testing.expect_value(t, invalid_deadline.web_api_resume_ns, i64(0))
	for value, index in ([]int{-7, 7}) {
		clamped := parse_state(index == 0 ? `{"volume":-7}` : `{"volume":7}`)
		defer free_state(&clamped)
		testing.expect_value(t, clamped.volume, value < 0 ? f32(0) : f32(1))
	}
}

@(test)
state_toggle_pin_adds_and_removes_pins :: proc(t: ^testing.T) {
	app_state := State{}
	defer free_state(&app_state)
	testing.expect(t, state_toggle_pin(&app_state, "u1"))
	testing.expect(t, state_toggle_pin(&app_state, "u2"))
	testing.expect(t, state_is_pinned(&app_state, "u1"))
	testing.expect(t, !state_toggle_pin(&app_state, "u1"))
	testing.expect(t, !state_is_pinned(&app_state, "u1"))
	testing.expect_value(t, app_state.pinned[0], "u2")
}

@(test)
state_last_played_round_trips_and_rejects_bad_values :: proc(t: ^testing.T) {
	loaded := parse_state(
		`{"last_played":{"track":"spotify:track:abc","title":"Song = Live","artist":"X, Y","cover":"https://i.scdn.co/image/c","album":"An Album","album_uri":"spotify:album:abc","first_artist":"X","artist_uri":"spotify:artist:xyz","collection":"spotify:album:abc","queue":[{"uri":"spotify:track:legacy"}]},"last_collection":"spotify:album:abc","last_name":"An Album"}`,
	)
	defer free_state(&loaded)
	testing.expect_value(t, loaded.last_played.track, "spotify:track:abc")
	testing.expect_value(t, loaded.last_played.title, "Song = Live")
	testing.expect_value(t, loaded.last_played.artist, "X, Y")
	testing.expect_value(t, loaded.last_played.cover, "https://i.scdn.co/image/c")
	testing.expect_value(t, loaded.last_played.album, "An Album")
	testing.expect_value(t, loaded.last_played.album_uri, "spotify:album:abc")
	testing.expect_value(t, loaded.last_played.first_artist, "X")
	testing.expect_value(t, loaded.last_played.artist_uri, "spotify:artist:xyz")
	testing.expect_value(t, loaded.last_collection, "spotify:album:abc")
	testing.expect_value(t, loaded.last_name, "An Album")

	encoded := format_state(&loaded)
	defer delete(encoded)
	decoded := parse_state(encoded)
	defer free_state(&decoded)
	testing.expect_value(t, decoded.last_played, loaded.last_played)
	testing.expect_value(t, decoded.last_collection, loaded.last_collection)
	testing.expect_value(t, decoded.last_name, loaded.last_name)

	bad := parse_state(
		`{"last_played":{"track":"spotify:album:abc","cover":"http://insecure"},"last_collection":"spotify:track:abc"}`,
	)
	defer free_state(&bad)
	testing.expect_value(t, bad.last_played.track, "")
	testing.expect_value(t, bad.last_played.cover, "")
	testing.expect_value(t, bad.last_collection, "")
}

@(test)
sorts_sanitize_per_tab :: proc(t: ^testing.T) {
	// Valid per-tab sorts round-trip; unsupported tab/sort pairs fall back to Default.
	valid := parse_state(
		`{"sort":{"Playlists":"Custom","Albums":"Release_Date","Artists":"Alphabetical"}}`,
	)
	defer free_state(&valid)
	testing.expect_value(t, valid.sort[.Playlists], Sort.Custom)
	testing.expect_value(t, valid.sort[.Albums], Sort.Release_Date)
	testing.expect_value(t, valid.sort[.Artists], Sort.Alphabetical)

	invalid := parse_state(
		`{"sort":{"Playlists":"Release_Date","Albums":"Custom","Artists":"Creator"}}`,
	)
	defer free_state(&invalid)
	testing.expect_value(t, invalid.sort[.Playlists], Sort.Default)
	testing.expect_value(t, invalid.sort[.Albums], Sort.Default)
	testing.expect_value(t, invalid.sort[.Artists], Sort.Default)
}
