package session

import "core:encoding/json"
import "core:testing"

@(test)
lexicon_endpoint_only_accepts_session_provider_paths :: proc(t: ^testing.T) {
	endpoint, ok := lexicon_endpoint(
		"hm://lexicon-session-provider/context-resolve/v2/session?contextUri=spotify:playlist:37i9dQZF1EYkqdzj48dyYq",
	)
	testing.expect(t, ok)
	testing.expect_value(
		t,
		endpoint,
		"/lexicon-session-provider/context-resolve/v2/session?contextUri=spotify:playlist:37i9dQZF1EYkqdzj48dyYq",
	)
	for bad in ([]string{"hm://keymaster/token/authenticated", "hm://lexicon-session-provider/../keymaster", "https://lexicon-session-provider/context-resolve/v2/session", "hm://lexicon-session-provider/session#frag", "hm://lexicon-session-provider/session\r\nInjected: x"}) {
		_, valid := lexicon_endpoint(bad)
		testing.expectf(t, !valid, "must reject %s", bad)
	}
}

@(test)
playback_context_decodes_lexicon_metadata_and_next_page :: proc(t: ^testing.T) {
	shell := `{"uri":"spotify:playlist:37i9dQZF1EYkqdzj48dyYq","metadata":{"lexicon_context_url":"hm://lexicon-session-provider/context-resolve/v2/session?x=1","other":123},"pages":[{"next_page_url":"hm://lexicon-session-provider/page/2","tracks":[]}]}`
	ctx: Playback_Context
	if !testing.expect(
		t,
		json.unmarshal(transmute([]u8)shell, &ctx, allocator = context.temp_allocator) == nil,
	) {return}
	testing.expect_value(
		t,
		ctx.metadata.lexicon_context_url,
		"hm://lexicon-session-provider/context-resolve/v2/session?x=1",
	)
	if testing.expect_value(t, len(ctx.pages), 1) {
		testing.expect_value(
			t,
			context_page_next_url(ctx.pages[0]),
			"hm://lexicon-session-provider/page/2",
		)
	}
	camel := `{"nextPageUrl":"hm://lexicon-session-provider/page/3","tracks":[]}`
	page: Context_Page
	if !testing.expect(
		t,
		json.unmarshal(transmute([]u8)camel, &page, allocator = context.temp_allocator) == nil,
	) {return}
	testing.expect_value(t, context_page_next_url(page), "hm://lexicon-session-provider/page/3")
}
