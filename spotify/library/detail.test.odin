package library

import "core:mem/virtual"
import "core:slice"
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

@(test)
sparse_detail_pages_skip_unavailable_holes_and_finish_when_complete :: proc(t: ^testing.T) {
	detail: Detail
	allocator, ok := init_arena(&detail.arena)
	if !testing.expect(t, ok) {return}
	defer free_detail(&detail)
	// Page 0 has 46 playable rows out of 50 (4 removed/unavailable).
	page0: [46]Track_Row
	slice.fill(page0[:], Track_Row{uri = "spotify:track:p0", name = "P0"})
	merge_detail_page(&detail, 0, page0[:], 160, true, allocator)
	testing.expect(t, detail.has_more)
	// Visual count drops those 4 unavailable rows immediately: 46 + 50 + 50 + 10 = 156.
	testing.expect_value(t, detail_visual_count(detail), 156)
	offset, missing := detail_missing_visual_offset(detail, 148, 156)
	testing.expect(t, missing && offset == 150)

	// Jump directly to page 3 (8 playable rows out of 10).
	tail: [8]Track_Row
	slice.fill(tail[:], Track_Row{uri = "spotify:track:tail", name = "Tail"})
	merge_detail_page(&detail, 150, tail[:], 160, false, allocator)
	testing.expect_value(t, detail_visual_count(detail), 154)
	// Visual index 146 maps straight to storage slot 150 with zero blank gap.
	slot, loaded, found := detail_visual_slot(detail, 146)
	testing.expect(t, found && loaded && slot == 150)
	slot, loaded, found = detail_visual_slot(detail, 46)
	testing.expect(t, found && !loaded && slot == 50)
	_, tail_missing := detail_missing_visual_offset(detail, 146, 154)
	testing.expect(t, !tail_missing)

	// Filling the middle pages marks the collection complete.
	mid := [1]Track_Row{{uri = "spotify:track:mid", name = "Mid"}}
	merge_detail_page(&detail, 50, mid[:], 160, true, allocator)
	merge_detail_page(&detail, 100, mid[:], 160, true, allocator)
	testing.expect(t, !detail.has_more)
	// 46 + 1 + 1 + 8 = 56 playable tracks, tightly packed.
	testing.expect_value(t, detail_visual_count(detail), 56)
	slot, loaded, found = detail_visual_slot(detail, 48)
	testing.expect(t, found && loaded && slot == 150)
}
