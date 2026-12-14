package main

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import library "spotify/library"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

@(test)
text_fitting_preserves_graphemes_and_available_player_space :: proc(t: ^testing.T) {
	// Real font metrics, but no video subsystem or desktop interaction.
	if !testing.expect(t, sdl.Init({})) {return}
	state := ui.State {
		density = 1,
	}
	defer ui.close(&state)
	if !testing.expect(t, ui.init_text(&state)) {return}
	for name in ([]string{"Release Radar", "Victory Music"}) {
		_, large := hero_title(&state, name, 900, 96)
		text, small := hero_title(&state, name, 270, 96)
		testing.expect(t, small.fontSize < large.fontSize && small.wrapMode == .None)
		testing.expect_value(t, large.userData, rawptr(&LABEL_INK_X))
		testing.expect_value(t, small.userData, rawptr(&LABEL_INK_X))
		testing.expect_value(t, text, name)
	}
	// Hero titles trim horizontal sidebearing while preserving logical line height.
	{
		title := "noice"
		slice := clay.StringSlice {
			length = i32(len(title)),
			chars  = raw_data(title),
		}
		logical_cfg := clay.TextElementConfig {
			fontId   = HERO_TITLE_FONT,
			fontSize = 80,
		}
		ink_x_cfg := logical_cfg
		ink_x_cfg.userData = &LABEL_INK_X
		logical_dim := measure_text(slice, &logical_cfg, &state)
		ink_x_dim := measure_text(slice, &ink_x_cfg, &state)
		testing.expect(t, ink_x_dim.width < logical_dim.width)
		testing.expect_value(t, ink_x_dim.height, logical_dim.height)
	}
	for text in ([]string{"Rally House🚘💨", "千葉雄喜 チーム友達", "Квартирный Вопрос"}) {
		for _, offset in text {
			if offset == 0 {continue}
			prefix := fmt.aprintf("%s…", text[:offset])
			width := hero_text_width(&state, prefix, 14, 0)
			delete(prefix)
			fit := hero_fit_text(&state, text, width, 14, 0, context.temp_allocator)
			testing.expect(
				t,
				utf8.valid_string(fit),
				"truncation must not produce a missing-glyph box from partial UTF-8",
			)
			testing.expect(t, hero_text_width(&state, fit, 14, 0) <= width + 0.01)
		}
	}
	for cluster in ([]string{"👍🏽", "🇯🇵", "👨‍👩‍👧", "1️⃣", "❤️", "é"}) {
		probe := fmt.aprintf("A%s extended title", cluster)
		expected := fmt.aprintf("A%s…", cluster)
		cut_width := hero_text_width(&state, expected, 14, 0)
		cut := hero_fit_text(&state, probe, cut_width, 14, 0, context.temp_allocator)
		testing.expect_value(t, cut, expected)
		delete(expected)
		delete(probe)
	}
	for width in ([]f32{0, 1, 4, 8, 20, 40}) {
		fit := ui.fit_text(
			&state,
			"A👨‍👩‍👧 extended title",
			width,
			14,
			allocator = context.temp_allocator,
		)
		measured, _ := ui.text_size(&state, fit, 14)
		testing.expect(t, measured <= width + 0.01, "an ellipsis must not overflow a narrow slot")
	}
	// The footer must use spare width, not clip labels at its old fixed slot.
	errors := 0
	memory := layout_test_init(&state.density, &errors, {2000, 92})
	defer {clay.SetCurrentContext(nil); delete(memory)}
	clay.SetMeasureTextFunction(measure_text, &state)
	textures: Textures
	anims := make(map[u32]Button_Fx)
	defer delete(anims)
	fx := Button_Fx_Ctx {
		anims = &anims,
	}
	view := View {
		title   = "Rio's Interlude - feat. Rio Da Yung Og (Deluxe Edition)",
		status  = "Joyce Wrice, Rio Da Yung Og, Another Artist, Someone Else",
		elapsed = "0:16",
		total   = "2:11",
	}
	for width in ([]f32{960, 2000}) {
		clay.SetLayoutDimensions({width, 92})
		clay.BeginLayout()
		player_bar(view, &textures, &fx, &state, width, 1)
		commands := clay.EndLayout(0)
		play := clay.GetElementData(clay.ID("footer_play")).boundingBox
		testing.expect_value(t, play.x + play.width / 2, width / 2 + 50)
		labels := 0
		for command in commands.internalArray[:commands.length] {
			if command.commandType != .Text ||
			   command.renderData.text.fontId == FONT_NUMERIC {continue}
			text := command.renderData.text
			value := string(text.stringContents.chars[:text.stringContents.length])
			if width == 2000 {
				testing.expect_value(
					t,
					value,
					text.fontSize == FONT_SUBHEAD ? view.title : view.status,
				)
			} else {
				testing.expect(t, strings.has_suffix(value, "…"))
			}
			labels += 1
		}
		testing.expect_value(t, labels, 2)
	}
	view.artist_links = []library.Artist_Link {
		{name = "Big Boi", uri = "spotify:artist:first"},
		{name = "Sleepy Brown", uri = "spotify:artist:second"},
	}
	clay.BeginLayout()
	player_bar(view, &textures, &fx, &state, 2000, 1)
	_ = clay.EndLayout(0)
	app: App
	frame := Frame {
		right_clicked = true,
		foot_artists  = view.artist_links,
	}
	defer free_context_menu(&app.menu)
	for link, index in view.artist_links {
		artist := clay.GetElementData(clay.ID("footer_artist", u32(index)))
		if !testing.expect(t, artist.found) {continue}
		box := artist.boundingBox
		frame.mouse_right = {box.x + box.width / 2, box.y + box.height / 2}
		app_click(&app, &frame, {})
		testing.expect(t, app.menu.open)
		testing.expect_value(t, app.menu.uri, link.uri)
	}
	testing.expect_value(t, track_num_width(99, &state, 1), f32(ROW_NUM_WIDTH))
	for count in ([3]int{99, 1495, 10_000}) {
		testing.expect(
			t,
			track_num_width(count, &state, 1) >=
			hero_text_width(&state, fmt.tprintf("%d", count), FONT_BODY, FONT_NUMERIC),
		)
	}
	testing.expect_value(t, errors, 0)
}
