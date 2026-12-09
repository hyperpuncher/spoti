package main

import "core:testing"
import library "spotify/library"

@(test)
saved_album_pages_keep_spotify_order_across_pagination :: proc(t: ^testing.T) {
	client: library.Client
	page := &client.pages[.Albums]
	defer library.free_page(page)
	app_state: State
	for body in ([]string{`{"total":5,"offset":0,"next":"more","items":[
			{"added_at":"2026-11-20T12:34:31Z","album":{"name":"Recent","uri":"spotify:album:recent"}},
			{"added_at":"2016-06-21T18:41:22Z","album":{"name":"Bumped Old","uri":"spotify:album:old"}},
			{"added_at":"2026-10-23T11:31:20Z","album":{"name":"Page 1 Tail","uri":"spotify:album:tail"}}
		]}`, `{"total":5,"offset":3,"items":[
			{"added_at":"2026-09-11T06:57:33Z","album":{"name":"Page 2 First","uri":"spotify:album:p2a"}},
			{"added_at":"2026-08-17T12:01:29Z","album":{"name":"Page 2 Second","uri":"spotify:album:p2b"}}
		]}`}) {
		incoming, ok := library.parse_index(transmute([]u8)body, .Albums)
		if !testing.expect(t, ok) {return}
		library.apply(&client, {kind = .Index, list = .Albums, page = incoming, ok = true})
		sort_library_pages(&client, &app_state, false)
	}
	want := []string{"Recent", "Bumped Old", "Page 1 Tail", "Page 2 First", "Page 2 Second"}
	if !testing.expect_value(t, len(page.items), len(want)) {return}
	for name, index in want {testing.expect_value(t, page.items[index].name, name)}
}

@(test)
library_order_places_pins_then_recent_and_keeps_spotify_order :: proc(t: ^testing.T) {
	app_state := State{}
	defer free_state(&app_state)
	state_toggle_pin(&app_state, "spotify:playlist:pinned")
	state_note_recent(&app_state, "spotify:playlist:played")

	page := library.Page {
		items = make([dynamic]library.Entry, 0, 4),
	}
	defer delete(page.items)
	append(
		&page.items,
		library.Entry{uri = "spotify:playlist:plain-a", library_order = 0},
		library.Entry{uri = "spotify:playlist:played", library_order = 1},
		library.Entry{uri = "spotify:playlist:plain-b", library_order = 2},
		library.Entry{uri = "spotify:playlist:pinned", library_order = 3},
	)
	app_state.sort[.Playlists] = .Played
	sort_library_page(&page, .Playlists, &app_state)
	testing.expect_value(t, page.items[0].uri, "spotify:playlist:pinned")
	testing.expect_value(t, page.items[1].uri, "spotify:playlist:played")

	app_state.sort[.Playlists] = .Default
	sort_library_page(&page, .Playlists, &app_state)
	testing.expect_value(t, page.items[0].uri, "spotify:playlist:pinned")
	testing.expect_value(t, page.items[1].uri, "spotify:playlist:plain-a")
	testing.expect_value(t, page.items[2].uri, "spotify:playlist:played")
	testing.expect_value(t, page.items[3].uri, "spotify:playlist:plain-b")
}
