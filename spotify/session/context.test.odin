package session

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
