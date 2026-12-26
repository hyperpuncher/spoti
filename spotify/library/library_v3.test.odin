package library

import "core:testing"

LIBRARY_V3_ALBUMS_FIXTURE :: `{"data":{"me":{"libraryV3":{"totalCount":40,"pagingInfo":{"offset":0,"limit":36},"items":[{"item":{"_uri":"spotify:album:0123456789abcdefghijkl","data":{"__typename":"Album","name":"Mr. 2 Seater","date":{"isoString":"2026-12-25T00:00:00Z"},"artists":{"items":[{"profile":{"name":"AJ Snow"}},{"profile":{"name":"Guest"}}]},"coverArt":{"sources":[{"url":"https://i.scdn.co/image/small","width":64},{"url":"https://i.scdn.co/image/mid","width":300}]}}}},{"item":{"_uri":"spotify:prerelease:zzzzzzzzzzzzzzzzzzzzzz","data":{"__typename":"PreRelease","name":"Upcoming"}}},{"item":{"_uri":"spotify:album:1123456789abcdefghijkl","data":{"__typename":"Album","name":"ALL ON ME","date":{"isoString":"2026-12-24T00:00:00Z"},"artists":{"items":[{"profile":{"name":"Nosaint"}}]},"coverArt":{"sources":[{"url":"https://i.scdn.co/image/two","width":300}]}}}}]}}}}`

LIBRARY_V3_PLAYLISTS_FIXTURE :: `{"data":{"me":{"libraryV3":{"totalCount":2,"pagingInfo":{"offset":0,"limit":36},"items":[{"item":{"_uri":"spotify:playlist:6Bj0123456789abcdefghi","data":{"__typename":"Playlist","name":"noice","ownerV2":{"data":{"name":"Max","username":"max_id"}},"currentUserCapabilities":{"canEditItems":true},"images":{"items":[{"sources":[{"url":"https://image-cdn-fa.spotifycdn.com/image/p1","width":null,"height":null}]}]}}}},{"item":{"_uri":"spotify:collection:tracks","data":{"__typename":"PseudoPlaylist","name":"Liked Songs"}}}]}}}}`

LIBRARY_V3_ARTISTS_FIXTURE :: `{"data":{"me":{"libraryV3":{"totalCount":1,"pagingInfo":{"offset":0,"limit":36},"items":[{"item":{"_uri":"spotify:artist:1TEhT0123456789abcdefg","data":{"__typename":"Artist","profile":{"name":"Hawsa"},"visuals":{"avatarImage":{"sources":[{"url":"https://i.scdn.co/image/a320","width":320}]}}}}}]}}}}`

@(test)
library_v3_parses_playlists_albums_and_artists_with_raw_offsets :: proc(t: ^testing.T) {
	albums_body := LIBRARY_V3_ALBUMS_FIXTURE
	albums, ok := parse_library_v3(transmute([]u8)albums_body, .Albums, 0)
	defer free_page(&albums)
	if !testing.expect(t, ok) {return}
	testing.expect(t, albums.ready && albums.native && albums.has_more)
	testing.expect_value(t, albums.total, 40)
	// Raw count includes skipped non-Album entries so pagination never overlaps.
	testing.expect_value(t, albums.next_offset, 3)
	if testing.expect_value(t, len(albums.items), 2) {
		testing.expect_value(t, albums.items[0].name, "Mr. 2 Seater")
		testing.expect_value(t, albums.items[0].subtitle, "AJ Snow, Guest")
		testing.expect_value(t, albums.items[0].year, "2026")
		testing.expect_value(t, albums.items[0].image, "https://i.scdn.co/image/mid")
		testing.expect(t, albums.items[0].saved && albums.items[0].library_order == 0)
	}

	pl_body := LIBRARY_V3_PLAYLISTS_FIXTURE
	pl, pl_ok := parse_library_v3(transmute([]u8)pl_body, .Playlists, 0)
	defer free_page(&pl)
	if testing.expect(t, pl_ok) && testing.expect_value(t, len(pl.items), 1) {
		testing.expect_value(t, pl.items[0].name, "noice")
		testing.expect_value(t, pl.items[0].subtitle, "Max")
		testing.expect_value(t, pl.items[0].owner_id, "max_id")
		testing.expect(t, pl.items[0].collaborative)
		testing.expect_value(t, pl.items[0].image, "https://image-cdn-fa.spotifycdn.com/image/p1")
		testing.expect_value(t, pl.next_offset, 2)
	}

	art_body := LIBRARY_V3_ARTISTS_FIXTURE
	art, art_ok := parse_library_v3(transmute([]u8)art_body, .Artists, 0)
	defer free_page(&art)
	if testing.expect(t, art_ok) && testing.expect_value(t, len(art.items), 1) {
		testing.expect_value(t, art.items[0].name, "Hawsa")
		testing.expect_value(t, art.items[0].subtitle, "Artist")
		testing.expect_value(t, art.items[0].image, "https://i.scdn.co/image/a320")
	}

	// Reject GraphQL errors arriving with HTTP 200 and mismatched paging offsets.
	gql_err := `{"errors":[{"message":"PersistedQueryNotFound"}],"data":{}}`
	_, ok = parse_library_v3(transmute([]u8)gql_err, .Albums, 0)
	testing.expect(t, !ok)
	_, ok = parse_library_v3(transmute([]u8)albums_body, .Albums, 36)
	testing.expect(t, !ok)
}
