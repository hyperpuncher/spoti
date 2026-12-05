package library

import "core:mem/virtual"
import "core:testing"

@(test)
playlist_items_body_preserves_formats_order_and_limits :: proc(t: ^testing.T) {
	uris := []string{"spotify:track:one", "spotify:track:two", "spotify:track:one"}
	over := make([]string, ADD_ITEMS_MAX + 1, context.temp_allocator)
	for &uri in over {uri = "spotify:track:x"}
	for remove in ([]bool{false, true}) {
		body, ok := playlist_items_body(uris[:1], remove)
		testing.expect(t, ok)
		testing.expect_value(
			t,
			body,
			remove ? `{"items":[{"uri":"spotify:track:one"}]}` : `{"uris":["spotify:track:one"]}`,
		)
		many, many_ok := playlist_items_body(uris, remove)
		testing.expect(t, many_ok)
		testing.expect_value(
			t,
			many,
			remove ? `{"items":[{"uri":"spotify:track:one"},{"uri":"spotify:track:two"},{"uri":"spotify:track:one"}]}` : `{"uris":["spotify:track:one","spotify:track:two","spotify:track:one"]}`,
		)
		_, maximum := playlist_items_body(over[:ADD_ITEMS_MAX], remove)
		testing.expect(t, maximum)
		for invalid in ([][]string{nil, {""}, {`spotify:track:a"b`}, {`spotify:track:a\b`}, {"spotify:track:a\nb"}, {string(make([]u8, 129, context.temp_allocator))}, over}) {
			_, accepted := playlist_items_body(invalid, remove)
			testing.expect(t, !accepted)
		}
	}
}

@(test)
unplayable_rows_are_hidden_without_changing_server_pagination :: proc(t: ^testing.T) {
	body := `{"total":4,"offset":50,"next":"next","items":[{"track":{"uri":"spotify:track:available","name":"Available","is_playable":true}},{"track":{"uri":"spotify:track:gone","name":"Gone","is_playable":false}},{"track":{"uri":"spotify:track:unknown","name":"Unknown"}},{"track":{"uri":"spotify:track:null","name":"Null","is_playable":null}}]}`
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {return}
	defer virtual.arena_destroy(&arena)
	rows, total, next, more, _, ok := parse_track_rows(
		Saved_Track,
		transmute([]u8)body,
		virtual.arena_allocator(&arena),
	)
	if !testing.expect(t, ok) {return}
	testing.expect_value(t, len(rows), 3)
	testing.expect_value(t, rows[0].name, "Available")
	testing.expect_value(t, rows[1].name, "Unknown")
	testing.expect_value(t, rows[2].name, "Null")
	testing.expect_value(t, total, 4)
	testing.expect_value(t, next, 54)
	testing.expect(t, more)
}
