# Spotify setup and limits

spoti requires Spotify Premium for local playback.

## approvals and credentials

- **personal Web API app**: handles account reads, Connect control, and library writes. on first launch, create an app in the Spotify Developer Dashboard with `http://127.0.0.1:8989/login` as a redirect URI and paste the 32-character client ID. `WEB_CLIENT_ID` overrides it for headless or dev use.
- **Spotify Soloist**: handles local audio playback. paste your Soloist API key from the Spotify Developer Dashboard (or set `SPOTI_SOLOIST_KEY`), let spoti download Soloist, and pair once by selecting `spoti` in Spotify Connect.

refresh grants and keys are stored in the OS keyring (with an automatic `0600` `credentials.json` fallback on macOS if Keychain access is denied). sign-in approves both the personal Web API grant and the Spotify session grant up front.

## Web API quotas

each personal user must register an app under their own Spotify developer account; users must not share sign-in grants. public distribution with one shared client ID requires Spotify's [extended-quota approval](https://developer.spotify.com/documentation/web-api/concepts/quota-modes).

Spotify enforces short-term rate limits and development-mode quotas shared across endpoints and apps under the same developer account (see [Spotify's quota update](https://developer.spotify.com/blog/2026-07-23-web-api-quota-updates)). spoti caches fresh library pages for 6 hours and persists rate-limit retry deadlines in `state.json`; cached content stays browsable while rate-limited.

## playlist coverage

with saved session approval, Playlists, Albums, and Artists use Pathfinder `libraryV3` for server-side **Recently added** and **Recents** sorting (including Spotify-made playlists such as Release Radar, with folders flattened), falling back automatically to the Web API endpoints if unavailable. saved songs use the Web API (see [Spotify's API access changes](https://developer.spotify.com/blog/2024-11-27-changes-to-the-web-api)).

pins are local to spoti and do not sync with Spotify's app pins.

## queue

select the queue icon beside the device button to open the live Spotify Connect playback queue pushed by Soloist. selecting an upcoming track plays it while keeping the active album, playlist, or remaining queue context. right-click a track and select **Add to queue** to append it locally via Soloist or remotely via `POST /v1/me/player/queue`. reordering and removal are not supported yet.

## what's new

select the bell beside search to view music releases from followed artists within the last seven days (podcasts excluded, deduplicated, sorted newest first). right-click a release to play, save, add to a playlist, copy its link, or open it in Spotify.

this view uses Spotify's internal `queryWhatsNewFeed` route with the saved session grant (no Web API fallback) and caches validated pages for 6 hours. if Spotify rotates the persisted-query hash, the view shows an error rather than scanning artists.

## Connect and audio quality

Soloist registers as a Spotify Connect device named `spoti`. other Spotify clients can transfer playback to it, and spoti's device picker can transfer playback to and control other signed-in Connect devices.

Soloist defaults to **Very high (320 kbps)** with **Normal (-14 LUFS)** linear-gain loudness normalization. **Lossless (up to 24-bit/44.1 kHz FLAC)** can be enabled in **Playback settings** from the account menu and is saved in `state.json`.
