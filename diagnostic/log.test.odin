package diagnostic

import "core:testing"

@(test)
rootlist_logging_never_keeps_an_account_name :: proc(t: ^testing.T) {
	endpoint, paging := sanitize_endpoint(
		"https://spclient.wg.spotify.com/playlist/v2/user/alice/rootlist?from=36&length=36",
	)
	defer {delete(endpoint); delete(paging)}
	testing.expect_value(t, endpoint, "spclient playlist-v2-user-rootlist")
	testing.expect_value(t, paging, " offset=36")
}

@(test)
http_logging_includes_curl_error_and_received_bytes :: proc(t: ^testing.T) {
	failed := format_http(
		"https://api.spotify.com/v1/me/albums?limit=36&offset=0",
		-1,
		524288,
		912,
		curl_error = 23,
	)
	defer delete(failed)
	testing.expect_value(
		t,
		failed,
		"http api v1-me-albums offset=0 status=-1 bytes=524288 ms=912 curl=23",
	)
	ok := format_http("https://api.spotify.com/v1/me/albums?limit=36&offset=0", 200, 1200, 45)
	defer delete(ok)
	testing.expect_value(t, ok, "http api v1-me-albums offset=0 status=200 bytes=1200 ms=45")
}
