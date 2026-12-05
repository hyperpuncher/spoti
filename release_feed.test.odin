package main

import "core:math"
import "core:sync/chan"
import "core:testing"
import "core:thread"
import "core:time"
import library "spotify/library"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

@(test)
release_feed_layout_keeps_big_covers_and_bounded_rows :: proc(t: ^testing.T) {
	errors := 0
	density: f32 = 1
	memory := layout_test_init(&density, &errors, {1280, 820})
	defer {clay.SetCurrentContext(nil); delete(memory)}
	client := library.Client {
		state = .Ready,
	}
	client.release_feed.open = true
	client.release_feed.done = true
	client.detail = {
		ready = true,
		has_more = true,
		source = .Artist,
		albums = {has_more = true},
	}
	testing.expect(t, !detail_needs_more(&client, {}))
	client.release_feed.items = make([dynamic]library.New_Release, 3000)
	defer delete(client.release_feed.items)
	artists := [1]library.Artist_Link {
		{name = "Artist", uri = "spotify:artist:CCCCCCCCCCCCCCCCCCCCCC"},
	}
	for &release in client.release_feed.items {
		release.entry = {
			name     = "Release",
			uri      = "spotify:album:AAAAAAAAAAAAAAAAAAAAAA",
			subtitle = "Artist",
			image    = "https://i.scdn.co/image/test",
		}
		release.artist_links = artists[:]
		release.kind = "Single"
		release.released_at = time.time_add(time.now(), -2 * 24 * time.Hour)
	}
	textures := Textures {
		by_key = make(map[u64]^sdl.Texture),
	}
	defer delete(textures.by_key)
	fake: sdl.Texture
	textures.by_key[cover_key(client.release_feed.items[0].entry.image)] = &fake
	app_state: State
	anims := make(map[u32]Button_Fx)
	defer delete(anims)
	fx := Button_Fx_Ctx {
		anims = &anims,
	}
	for scale in ([]f32{1, 1.5, 2}) {
		density = scale
		clay.ResetMeasureTextCache()
		for _ in 0 ..< 2 {
			_, _ = layout(
				{releases = true},
				&client,
				&app_state,
				.Playlists,
				&textures,
				&fx,
				360,
				1280 * scale,
				820 * scale,
				26 * scale,
				0,
				scale,
				nil,
			)
		}
		for bottom in ([]bool{false, true}) {
			data := clay.GetScrollContainerData(clay.ID("detail_rows"))
			data.scrollPosition.y =
				bottom ? min(0, data.scrollContainerDimensions.height - data.contentDimensions.height) : 0
			commands, visible := layout(
				{releases = true},
				&client,
				&app_state,
				.Playlists,
				&textures,
				&fx,
				360,
				1280 * scale,
				820 * scale,
				26 * scale,
				0,
				scale,
				nil,
			)
			testing.expect(t, visible.feed.last - visible.feed.first < 12)
			testing.expect(t, commands.length < 500)
			testing.expect(t, !clay.GetElementData(clay.ID("hero_play")).found)
			found_cover := false
			for command in commands.internalArray[:commands.length] {
				if command.commandType == .Image &&
				   u64(uintptr(command.renderData.image.imageData)) ==
					   cover_key(client.release_feed.items[0].entry.image) {
					found_cover = true
					testing.expect_value(
						t,
						command.boundingBox.width,
						f32(FEED_COVER_SIZE) * scale,
					)
					testing.expect_value(t, command.boundingBox.height, command.boundingBox.width)
				}
			}
			testing.expect(t, found_cover)
			if bottom {testing.expect_value(t, visible.feed.last, 3000)}
		}
	}
	testing.expect_value(t, errors, 0)
}

@(test)
release_feed_is_a_separate_navigation_entry :: proc(t: ^testing.T) {
	client := library.Client {
		state = .Ready,
	}
	client.release_feed.done = true
	client.release_feed.open = true
	captured := nav_capture(&client, .Artists, false, .Artists, "")
	defer nav_free_state(captured)
	testing.expect(t, captured.releases)
	client.release_feed.open = false
	app_state := default_state()
	dirty, searching, pinned := false, false, false
	filter, search_kind := library.Kind.Artists, library.Kind.Artists
	input: ui.Editor
	ui.editor_init(&input)
	defer ui.editor_destroy(&input)
	nav_restore(
		captured,
		&client,
		&app_state,
		&dirty,
		&filter,
		&searching,
		&search_kind,
		&input,
		&pinned,
	)
	testing.expect(t, client.release_feed.open)
	nav_restore(
		{filter = .Artists},
		&client,
		&app_state,
		&dirty,
		&filter,
		&searching,
		&search_kind,
		&input,
		&pinned,
	)
	testing.expect(t, !client.release_feed.open)
}

@(test)
release_play_loads_rows_without_leaving_the_feed :: proc(t: ^testing.T) {
	fake_worker: thread.Thread
	client := library.Client {
		state  = .Ready,
		worker = &fake_worker,
	}
	client.release_feed.open = true
	client.requests, _ = chan.create_buffered(chan.Chan(library.Request), 4, context.allocator)
	defer chan.destroy(client.requests)
	defer library.free_detail(&client.detail)
	defer library.free_detail(&client.prev_detail)
	defer delete(client.detail_request_id)
	entry := library.Entry {
		name = "Release",
		uri  = "spotify:album:AAAAAAAAAAAAAAAAAAAAAA",
	}
	if !testing.expect(t, release_feed_open_album(&client, entry)) {return}
	testing.expect(t, client.release_feed.open)
	testing.expect_value(t, client.detail.source, library.Source.Album)
	request, received := chan.try_recv(client.requests)
	if !testing.expect(t, received) {return}
	defer library.free_request(request)
	testing.expect_value(t, request.source, library.Source.Album)
	testing.expect_value(t, request.id, "AAAAAAAAAAAAAAAAAAAAAA")
	detail_allocator, detail_ok := library.init_arena(&client.detail.arena)
	if !testing.expect(t, detail_ok) {return}
	client.detail.rows = make([dynamic]library.Track_Row, 1, detail_allocator)
	client.detail.rows[0].uri = "spotify:track:BBBBBBBBBBBBBBBBBBBBBB"
	testing.expect(t, detail_rows_ready(&client))
	testing.expect(t, !detail_play_enabled(&client), "the hidden hero must stay inactive")
	queue: [dynamic]Play_Item
	defer free_play_queue(&queue)
	queue_detail_rows(&queue, &client.detail)
	testing.expect_value(t, len(queue), 1)
	testing.expect_value(t, queue[0].uri, client.detail.rows[0].uri)
	testing.expect(t, client.release_feed.open)
}

@(test)
fractional_scroll_offsets_keep_stacked_text_spacing_stable :: proc(t: ^testing.T) {
	errors := 0
	density: f32 = 1.25
	memory := layout_test_init(&density, &errors, {1280, 820})
	defer {clay.SetCurrentContext(nil); delete(memory)}
	// Fractional text heights mimic Pango/DirectWrite metrics at fractional DPI.
	measure :: proc "c" (
		text: clay.StringSlice,
		config: ^clay.TextElementConfig,
		_: rawptr,
	) -> clay.Dimensions {
		return {f32(text.length) * f32(config.fontSize) * 0.6, f32(config.fontSize) * 1.37}
	}
	clay.SetMeasureTextFunction(measure, nil)
	client := library.Client {
		state = .Ready,
	}
	client.release_feed.open = true
	client.release_feed.done = true
	artists := [1]library.Artist_Link{{name = "2 Chainz", uri = "spotify:artist:1"}}
	client.release_feed.items = make([dynamic]library.New_Release, 8)
	defer delete(client.release_feed.items)
	for &release in client.release_feed.items {
		release.entry = {
			name = "Playaz Only Live Once",
			uri  = "spotify:album:1",
		}
		release.artist_links = artists[:]
		release.kind = "Album"
		release.released_at = time.time_add(time.now(), -24 * time.Hour)
	}
	textures := Textures {
		by_key = make(map[u64]^sdl.Texture),
	}
	defer delete(textures.by_key)
	app_state: State
	anims := make(map[u32]Button_Fx)
	defer delete(anims)
	fx := Button_Fx_Ctx {
		anims = &anims,
	}
	for _ in 0 ..< 2 {
		_, _ = layout(
			{releases = true},
			&client,
			&app_state,
			.Playlists,
			&textures,
			&fx,
			360,
			1280,
			820,
			26,
			0,
			density,
			nil,
		)
	}
	base_gap_1, base_gap_2: f32
	for step in 0 ..= 20 {
		scroll := clay.GetScrollContainerData(clay.ID("detail_rows"))
		scroll.scrollPosition.y = -10.0 - f32(step) * 0.1
		commands, _ := layout(
			{releases = true},
			&client,
			&app_state,
			.Playlists,
			&textures,
			&fx,
			360,
			1280,
			820,
			26,
			0,
			density,
			nil,
		)
		ys: [3]f32
		found := 0
		for command in commands.internalArray[:commands.length] {
			if command.commandType != .Text {continue}
			txt := command.renderData.text
			val := string(txt.stringContents.chars[:txt.stringContents.length])
			if found == 0 && val == "Playaz Only Live Once" {
				ys[0] = math.round(command.boundingBox.y)
				found = 1
			} else if found == 1 && val == "2 Chainz" {
				ys[1] = math.round(command.boundingBox.y)
				found = 2
			} else if found == 2 && val == "Album" {
				ys[2] = math.round(command.boundingBox.y)
				found = 3
				break
			}
		}
		if !testing.expect_value(t, found, 3) {return}
		if step == 0 {
			base_gap_1, base_gap_2 = ys[1] - ys[0], ys[2] - ys[1]
		} else {
			testing.expect_value(t, ys[1] - ys[0], base_gap_1)
			testing.expect_value(t, ys[2] - ys[1], base_gap_2)
		}
	}
	testing.expect_value(t, errors, 0)
}

@(test)
release_feed_filter_keeps_hits_and_covers_aligned :: proc(t: ^testing.T) {
	errors := 0
	density: f32 = 1
	memory := layout_test_init(&density, &errors, {1280, 820})
	defer {clay.SetCurrentContext(nil); delete(memory)}

	fake_worker: thread.Thread
	cover_requests, _ := chan.create_buffered(
		chan.Chan(library.Cover_Request),
		8,
		context.allocator,
	)
	defer {
		for req in chan.try_recv(cover_requests) {delete(req.url)}
		chan.destroy(cover_requests)
	}
	client := library.Client {
		state          = .Ready,
		cover_worker   = &fake_worker,
		cover_requests = cover_requests,
	}
	client.release_feed.open = true
	client.release_feed.done = true
	now := time.now()
	client.release_feed.items = make([dynamic]library.New_Release, 4)
	defer delete(client.release_feed.items)
	client.release_feed.items[0] = {
		entry = {name = "Lead Single", uri = "spotify:album:single1", image = "img-single1"},
		kind = "Single",
		released_at = now,
	}
	client.release_feed.items[1] = {
		entry = {name = "Full Album", uri = "spotify:album:album1", image = "img-album1"},
		kind = "Album",
		released_at = now,
	}
	client.release_feed.items[2] = {
		entry = {name = "Short EP", uri = "spotify:album:ep1", image = "img-ep1"},
		kind = "EP",
		released_at = now,
	}
	client.release_feed.items[3] = {
		entry = {name = "Best Of", uri = "spotify:album:comp1", image = "img-comp1"},
		kind = "Compilation",
		released_at = now,
	}

	textures := Textures {
		by_key = make(map[u64]^sdl.Texture),
	}
	defer {delete(textures.by_key); delete(textures.requested)}
	anims := make(map[u32]Button_Fx)
	defer delete(anims)
	fx := Button_Fx_Ctx {
		anims = &anims,
	}
	app_state: State

	// Albums includes Album, EP and Compilation while keeping original indices for hits and covers.
	_, visible := layout(
		{releases = true, release_filter = .Albums},
		&client,
		&app_state,
		.Playlists,
		&textures,
		&fx,
		320,
		1280,
		820,
		26,
		0,
		1,
		nil,
	)
	testing.expect_value(t, visible.feed.last - visible.feed.first, 3)
	testing.expect(t, !clay.GetElementData(clay.ID("feed_row", 0)).found)

	row_box := clay.GetElementData(clay.ID("feed_row", 2)).boundingBox
	testing.expect(t, row_box.height > 0)
	menu: Context_Menu
	defer free_context_menu(&menu)
	open_menu_at(
		&menu,
		&client,
		&client.pages[.Playlists],
		.Playlists,
		visible,
		{row_box.x + 12, row_box.y + row_box.height / 2},
		&app_state,
		.Albums,
	)
	testing.expect(t, menu.open)
	testing.expect_value(t, menu.uri, "spotify:album:ep1")

	ensure_covers(&client, &textures, &client.pages[.Playlists], "", visible, .Albums)
	testing.expect_value(t, client.covers_pending, 3)
	for expected in ([]string{"img-album1", "img-ep1", "img-comp1"}) {
		req, ok := chan.try_recv(cover_requests)
		if !testing.expect(t, ok) {break}
		testing.expect_value(t, req.url, expected)
		delete(req.url)
	}

	// Singles shows only Single releases (excluding EP).
	_, visible = layout(
		{releases = true, release_filter = .Singles},
		&client,
		&app_state,
		.Playlists,
		&textures,
		&fx,
		320,
		1280,
		820,
		26,
		0,
		1,
		nil,
	)
	testing.expect_value(t, visible.feed.last - visible.feed.first, 1)
	testing.expect(t, clay.GetElementData(clay.ID("feed_row", 0)).found)
	testing.expect(t, !clay.GetElementData(clay.ID("feed_row", 2)).found)
	testing.expect_value(t, errors, 0)
}
