package main

import "core:testing"
import library "spotify/library"
import clay "vendor/clay"

@(test)
dj_live_session_enables_play_and_layout_handles_idle_live_and_narrow :: proc(t: ^testing.T) {
	errors := 0
	density: f32 = 1
	memory := layout_test_init(&density, &errors, {920, 820})
	defer {clay.SetCurrentContext(nil); delete(memory)}

	client: library.Client
	client.state = .Ready
	client.detail = {
		ready        = true,
		source       = .Playlist,
		id           = "37i9dQZF1EYkqdzj48dyYq",
		label        = "Playlist",
		name         = "DJ",
		subtitle     = "spotify",
		live_session = true,
	}
	testing.expect(t, detail_play_enabled(&client), "live sessions play without static rows")

	textures: Textures
	menu: Context_Menu
	anims := make(map[u32]Button_Fx)
	defer delete(anims)
	fx := Button_Fx_Ctx {
		anims = &anims,
	}
	visible: Frame_Visible

	// Idle: Play enabled, no Shuffle or live-only DJ controls.
	idle_view := View {
		menu = &menu,
	}
	clay.BeginLayout()
	_ = detail_page(idle_view, &client, &textures, &fx, 920, 820, 36, 0, 1, nil, &visible)
	_ = clay.EndLayout(0)
	testing.expect_value(t, errors, 0)
	idle_like_x := clay.GetElementData(clay.ID("hero_like")).boundingBox.x
	label_box := clay.GetElementData(clay.ID("dj_hero_label")).boundingBox
	testing.expect(
		t,
		label_box.width > 40 && label_box.height <= 20,
		"hero label stays single-line",
	)
	testing.expect(t, clay.GetElementData(clay.ID("hero_play")).found)
	testing.expect(t, !clay.GetElementData(clay.ID("hero_shuffle")).found)
	testing.expect(t, !clay.GetElementData(clay.ID("dj_skip")).found)
	testing.expect(t, !clay.GetElementData(clay.ID("dj_restart")).found)

	// Live: upcoming count stops at commentary divider; commentary renders as divider, not row.
	queue := [?]Play_Item {
		{
			uri = "spotify:track:t1",
			name = "Breakdown",
			artist = "Bone Thugs-N-Harmony",
			duration_ms = 263000,
		},
		{
			uri = "spotify:track:t2",
			name = "Can We Talk",
			artist = "Tevin Campbell",
			duration_ms = 284000,
		},
		{uri = "spotify:media:m1", commentary = true},
		{uri = "spotify:track:t3", name = "Next Set", artist = "Future", duration_ms = 200000},
	}
	prev := [?]Play_Item {
		{uri = "spotify:track:t0", name = "My All", artist = "Mariah Carey", duration_ms = 231000},
	}
	live_view := View {
		menu        = &menu,
		dj_active   = true,
		playing     = true,
		elapsed     = "1:29",
		total       = "4:23",
		queue_items = queue[:],
		queue_index = 0,
		dj_previous = prev[:],
	}
	testing.expect_value(t, dj_set_upcoming_count(live_view), 1)

	clay.BeginLayout()
	_ = detail_page(live_view, &client, &textures, &fx, 920, 820, 36, 0, 1, nil, &visible)
	_ = clay.EndLayout(0)
	testing.expect_value(t, errors, 0)
	testing.expect_value(t, clay.GetElementData(clay.ID("hero_like")).boundingBox.x, idle_like_x)
	testing.expect(t, clay.GetElementData(clay.ID("dj_skip")).found)
	testing.expect(t, clay.GetElementData(clay.ID("dj_restart")).found)
	testing.expect(t, clay.GetElementData(clay.ID("dj_now")).found)
	testing.expect(t, clay.GetElementData(clay.ID("dj_upcoming", 0)).found)
	testing.expect(
		t,
		!clay.GetElementData(clay.ID("dj_upcoming", 1)).found,
		"commentary renders as divider, not track row",
	)
	testing.expect(t, clay.GetElementData(clay.ID("dj_previous", 0)).found)

	// Narrow pane splits DJ pills below hero_play and keeps utility icons inside the pane.
	clay.SetLayoutDimensions({480, 820})
	clay.BeginLayout()
	_ = detail_page(live_view, &client, &textures, &fx, 480, 820, 36, 0, 1, nil, &visible)
	_ = clay.EndLayout(0)
	testing.expect_value(t, errors, 0)
	play_box := clay.GetElementData(clay.ID("hero_play")).boundingBox
	skip_box := clay.GetElementData(clay.ID("dj_skip")).boundingBox
	ext_box := clay.GetElementData(clay.ID("spotify_link")).boundingBox
	testing.expect(t, skip_box.y > play_box.y, "DJ pills move below hero_play on narrow panes")
	testing.expect(t, ext_box.x + ext_box.width <= 480, "utility icons stay inside narrow pane")
}
