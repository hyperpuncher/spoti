package session

import "core:testing"

@(test)
valid_lexicon_url_only_accepts_session_provider_paths :: proc(t: ^testing.T) {
	testing.expect(
		t,
		valid_lexicon_url(
			"hm://lexicon-session-provider/context-resolve/v2/session?contextUri=spotify:playlist:37i9dQZF1EYkqdzj48dyYq",
		),
	)
	for bad in ([]string{"hm://keymaster/token/authenticated", "hm://lexicon-session-provider/../keymaster", "https://lexicon-session-provider/context-resolve/v2/session", "hm://lexicon-session-provider/session#frag", "hm://lexicon-session-provider/session\r\nInjected: x"}) {
		testing.expectf(t, !valid_lexicon_url(bad), "must reject %s", bad)
	}
}
