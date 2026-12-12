// Streaming approval is separate from the user's Web API grant.
package session

import diagnostic "../../diagnostic"
import credential "../credential"
import oauth "../oauth"
import track "../track"
import "core:crypto"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

Keyring_Mode :: enum {
	None,
	Remember,
}

profile_mutex: sync.Mutex
cached_account: string
unavailable_mutex: sync.Mutex
unavailable_tracks: map[[16]u8]struct{}

cancelled :: proc(cancel: ^bool) -> bool {
	return cancel != nil && sync.atomic_load(cancel)
}

// Store the signed-in account ID (fetched by the Web API /v1/me call).
set_account_name :: proc(id: string) {
	if id == "" {return}
	sync.guard(&profile_mutex)
	if cached_account == id {return}
	delete(cached_account)
	cached_account = strings.clone(id)
}

account_name :: proc(_: string, cancel: ^bool = nil) -> string {
	if cancelled(cancel) {return ""}
	sync.guard(&profile_mutex)
	return cached_account != "" ? strings.clone(cached_account) : ""
}

track_unavailable :: proc(uri: string) -> bool {
	id, valid := track.parse_id(uri)
	if !valid {return false}
	sync.guard(&unavailable_mutex)
	return id in unavailable_tracks
}

mark_track_unavailable :: proc(id: [16]u8) {
	sync.guard(&unavailable_mutex)
	if unavailable_tracks == nil {unavailable_tracks = make(map[[16]u8]struct{})}
	unavailable_tracks[id] = {}
}

// Playback and playlist workers must not open competing listeners on port 8898.
authorization_mutex: sync.Mutex
authorization_tokens: oauth.Tokens

clone_authorization :: proc(tokens: oauth.Tokens) -> oauth.Tokens {
	return {
		access = strings.clone(tokens.access),
		refresh = strings.clone(tokens.refresh),
		expires_at = tokens.expires_at,
	}
}

clear_authorization :: proc() {
	{
		sync.guard(&profile_mutex)
		delete(cached_account)
		cached_account = ""
	}
	sync.guard(&authorization_mutex)
	oauth.wipe_tokens(&authorization_tokens)
}

authorize :: proc(
	keyring_mode: Keyring_Mode,
	cancel: ^bool = nil,
	refresh_token: string = "",
	force: bool = false,
	interactive: bool = true,
) -> (
	tokens: oauth.Tokens,
	ok: bool,
) {
	// Connect and library startup can reuse the same grant at the same
	// time. Wait for its owner instead of reporting a missing grant.
	for !sync.try_lock(&authorization_mutex) {
		if cancelled(cancel) {return}
		time.sleep(10 * time.Millisecond)
	}
	defer sync.unlock(&authorization_mutex)
	if cancel != nil && sync.atomic_load(cancel) {return}
	if !force && authorization_tokens.access != "" && !oauth.expired(authorization_tokens) {
		return clone_authorization(authorization_tokens), true
	}
	defer if ok {
		oauth.wipe_tokens(&authorization_tokens)
		authorization_tokens = clone_authorization(tokens)
	}
	stored: string
	found := false
	if keyring_mode != .None {stored, found = credential.load()}
	defer {crypto.zero_explicit(raw_data(stored), len(stored)); delete(stored)}
	refresh :=
		authorization_tokens.refresh != "" ? authorization_tokens.refresh : refresh_token != "" ? refresh_token : stored
	if refresh != "" {
		// The keyring can hold a newer grant than this process cached, for
		// example after another instance rotated it. Try that once as well.
		for candidate, index in ([2]string{refresh, stored}) {
			if candidate == "" || (index == 1 && candidate == refresh) {continue}
			fresh, result := oauth.refresh(candidate)
			if index == 0 {
				diagnostic.writef("streaming refresh=%v", result)
			} else {
				diagnostic.writef("streaming refresh stored=%v", result)
			}
			switch result {
			case .Authorized:
				if keyring_mode != .None && !credential.save(fresh.refresh) {
					fmt.eprintln("keyring did not save rotated streaming sign-in")
				}
				return fresh, true
			case .Rejected:
				if found && candidate == stored {credential.clear()}
				if index == 0 {
					// Stop background workers from retrying the rejected grant.
					oauth.wipe_tokens(&authorization_tokens)
				}
			case .Network_Error, .Invalid_Response:
				fmt.eprintln(
					"could not refresh streaming sign-in; try again when Spotify is reachable",
				)
				return
			}
		}
		diagnostic.write("streaming refresh rejected; sign-in required")
	}
	if cancel != nil && sync.atomic_load(cancel) {return}
	// A stored grant that would not refresh must not open a browser here;
	// callers that need the user present pass the default interactive=true.
	if !interactive {return}
	browser: oauth.Wait_Result
	status: oauth.Token_Result
	tokens, browser, status = oauth.authorize(oauth.PLAYBACK_GRANT, .Playback, cancel)
	if browser == .Bind_Failed {
		fmt.eprintln("cannot listen on 127.0.0.1:8898 (is another player using it?)")
		return
	}
	if browser != .Authorized {
		if browser != .Cancelled {fmt.eprintln("browser approval did not complete:", browser)}
		return
	}
	if status != .Authorized {fmt.eprintln("token exchange did not complete:", status); return}
	if keyring_mode != .None && (tokens.refresh == "" || !credential.save(tokens.refresh)) {
		fmt.eprintln("system keyring unavailable; browser approval will be needed next time")
	}
	return tokens, true
}
