package library

import "core:testing"

DEVICES_FIXTURE :: `{"devices":[
{"id":"74ASZWbe4lXaubB36ztrGX","is_active":false,"is_private_session":false,"is_restricted":false,"name":"Kitchen speaker","type":"speaker","volume_percent":59,"supports_volume":true},
{"id":"0d1841b0976bae2a3a310dd74c0f3df354899bc8","is_active":true,"is_private_session":false,"is_restricted":true,"name":"Phone","type":"smartphone","volume_percent":null,"supports_volume":false},
{"id":"bad\"id","is_active":false,"name":"Junk","type":"computer"}
]}`

@(test)
devices_parse_keeps_valid_entries_with_volume_fallback :: proc(t: ^testing.T) {
	body := DEVICES_FIXTURE
	devices, ok := parse_devices(transmute([]u8)body)
	defer free_devices(devices)
	testing.expect(t, ok)
	testing.expect_value(t, len(devices), 2)
	testing.expect_value(t, devices[0].name, "Kitchen speaker")
	testing.expect_value(t, devices[0].volume, 59)
	testing.expect(t, !devices[0].active)
	testing.expect(t, devices[1].active)
	testing.expect(t, devices[1].restricted)
	testing.expect_value(t, devices[1].volume, -1)
	bogus := `{"devices":"nope"}`
	_, ok = parse_devices(transmute([]u8)bogus)
	testing.expect(t, !ok)
}

PLAYER_FIXTURE :: `{"device":{"id":"74ASZWbe4lXaubB36ztrGX","is_active":true,"name":"Kitchen speaker","type":"speaker","volume_percent":59},"is_playing":true,"progress_ms":61234,"shuffle_state":true,"repeat_state":"context","item":{"uri":"spotify:track:remote","name":"Remote song","duration_ms":173000,"artists":[{"name":"One","uri":"spotify:artist:a1"},{"name":"Two","uri":"spotify:artist:a2"}],"album":{"name":"Remote Album","uri":"spotify:album:alb1","images":[{"url":"https://i.scdn.co/image/cover","width":300}]}}}`

@(test)
player_parse_reads_remote_playback_for_the_footer :: proc(t: ^testing.T) {
	body := PLAYER_FIXTURE
	state, ok := parse_player_state(transmute([]u8)body)
	defer free_player_state(state)
	testing.expect(t, ok)
	testing.expect(t, state.playing)
	testing.expect_value(t, state.progress, 61234)
	testing.expect_value(t, state.device, "Kitchen speaker")
	testing.expect_value(t, state.device_id, "74ASZWbe4lXaubB36ztrGX")
	testing.expect_value(t, state.uri, "spotify:track:remote")
	testing.expect_value(t, state.title, "Remote song")
	testing.expect_value(t, state.artist, "One, Two")
	testing.expect_value(t, state.duration, 173000)
	testing.expect_value(t, state.cover, "https://i.scdn.co/image/cover")
	testing.expect_value(t, state.volume, 59)
	testing.expect(t, state.shuffle && state.repeat)
	testing.expect_value(t, state.album, "Remote Album")
	testing.expect_value(t, state.album_uri, "spotify:album:alb1")
	if testing.expect_value(t, len(state.artist_links), 2) {
		testing.expect_value(t, state.artist_links[0].uri, "spotify:artist:a1")
	}
	no_track := `{"device":{"name":"Phone","is_active":true},"item":null}`
	empty, parsed := parse_player_state(transmute([]u8)no_track)
	defer free_player_state(empty)
	testing.expect(t, parsed && empty.title == "" && empty.duration == 0 && empty.volume == -1)
	idle := `{"is_playing":false}`
	_, ok = parse_player_state(transmute([]u8)idle)
	testing.expect(t, !ok, "a payload without an active device fails")
}

@(test)
play_body_marshals_context_offset_and_track_list :: proc(t: ^testing.T) {
	with_offset, ok1 := play_body("spotify:album:a1", "spotify:track:t2")
	testing.expect(t, ok1)
	testing.expect_value(
		t,
		string(with_offset),
		`{"context_uri":"spotify:album:a1","offset":{"uri":"spotify:track:t2"}}`,
	)

	context_only, ok2 := play_body("spotify:playlist:p1", "")
	testing.expect(t, ok2)
	testing.expect_value(t, string(context_only), `{"context_uri":"spotify:playlist:p1"}`)

	uris := [2]string{"spotify:track:t1", "spotify:track:t2"}
	track_list, ok3 := play_body("", "", uris[:])
	testing.expect(t, ok3)
	testing.expect_value(t, string(track_list), `{"uris":["spotify:track:t1","spotify:track:t2"]}`)

	_, ok4 := play_body("", "")
	testing.expect(t, !ok4)
}
