# architecture and decisions

spoti is a native Odin application. SDL3 handles windows, events, and rendering. Clay handles layout. Linux uses native Wayland; macOS and Windows use SDL platform support. local audio playback and Spotify Connect run through Spotify's official [Soloist](https://github.com/spotify/soloist) child process over its local WebSocket API.

## thread boundaries

| component | responsibility |
| --- | --- |
| UI thread | events, navigation, layout, texture upload, command dispatch |
| library worker | account data, native playlist/feed reads, search, library writes |
| playback worker | Connect Web API calls (devices, transfer, remote commands, remote state polling) |
| cover worker | artwork downloads and image decoding |
| Soloist worker | binary download, 90-day renewal, child lifecycle, local WebSocket control |
| state saver | atomic `state.json` writes off the UI thread |
| MPRIS worker | Linux D-Bus media controls |

network I/O, image decoding, playback, and disk state writes stay off the UI thread. each HTTP worker owns its reusable curl handle. Connect playback calls run on `playback_worker` so slow library, search, or feed fetches never stall remote controls. workers communicate with the UI through bounded channels instead of mutating UI state directly.

library requests transfer ownership to their channel, including failed sends. each handled request moves into one owned result without duplicating strings; the receiver adopts what it needs and frees the rest.

`main.odin` owns `App` and a per-frame `Frame`. frame stages handle events (`events.odin`), navigation, worker results, Soloist sync (`playback.odin`), scrolling (`scroll.odin`), layout (`layout.odin`), artwork, clicks (`click.odin`), transport (`transport.odin`), and persistence (`state.odin`).

## ownership

library pages and details each own a heap-allocated `core:mem/virtual` arena configured with `.Single_Thread`. because each arena stays at a fixed heap address, moving an arena-owning struct never invalidates dynamic-array allocators inside it. copy strings into a new owner when navigation history, playback state, or worker messages outlive their source page.

## Spotify data sources

Web API and session approvals are separate. the official OpenAPI schema is the authority for public endpoints; deprecated operations are rejected.

- **Web API**: library fallbacks (`/me/playlists`, `/me/albums`, `/me/following`), artist discographies (albums, singles, compilations), saved songs, search, Connect devices/transfer/commands, and library membership writes (`/me/library`, `/playlists/{id}/items`).
- **session grant**: Pathfinder `libraryV3` for Playlists, Albums, and Artists (server-sorted by **Recently added** or **Recents**, zero Web API quota), playlist items and desktop banners, `queryArtistOverview`, album play counts, `queryWhatsNewFeed`, and radio.

GraphQL responses can return errors with HTTP 200; validate payloads before caching and retain Web API fallbacks on failure. `libraryV3` pagination carries `native = true` so offsets never mix with Web API pagination. playlist date-added timestamps belong to occurrences, not track IDs.

## playback and Connect

local playback runs in a managed Soloist child process on `ws://127.0.0.1:0`. spoti downloads the official build for the host platform, checks archive safety and `--version` expiry, and stores builds by SHA-256 under the user state directory with `--cache-size 512`.

Soloist builds expire after 90 days. starting 30 days before expiry, the worker checks hourly, stages an update in `pending.json`, and swaps only while inactive. two early crashes roll back to `previous.json`. exit code 10 (expired) triggers an automatic download and restart. child lifetime is tied to the parent (`PR_SET_PDEATHSIG` on Linux, pipe watcher on macOS, Job Object on Windows).

UI, footer, seek, device picker, and MPRIS all read one derived `Playback_View` (`current_playback(app)`):

1. **Soloist** when the local `spoti` device is active (live WebSocket state, progress interpolation, and live queue).
2. **remote** when another Connect device is active (live `GET /v1/me/player` state, progress interpolation, and remote shuffle/repeat/volume).
3. **saved** `last_played` fallback when idle or on cold start.

single-track starts, context starts, transport, volume, and local queue additions go over Soloist's local WebSocket (zero Web API quota). context + track offset starts, multi-track starts, and remote Connect controls (including `POST /v1/me/player/queue`) go through `playback_worker`.

## rendering and caching

the main loop is event-driven with no idle polling. input events and worker results wake it immediately; steady playback redraws at up to 30 fps while visible; scrolling and animations use the display rate; idle waits sleep until the next real deadline.

- **virtualization**: library grids, discographies, and track tables virtualize rows with full-height spacers because Clay culls drawing, not layout, and tracks only 100 clip containers.
- **textures**: icons share one white texture per SVG tinted at draw time. cover textures use a soft 128 MiB RGBA budget (visible and active player covers stay protected); image decoding accepts dimensions up to 4096 px. square cover art is never cropped; dedicated artist and playlist banners may center-crop to fit their header.
- **native text**: pango/Cairo on Linux, DirectWrite/Direct2D on Windows, CoreText/CoreGraphics on macOS, all on the UI thread with a soft 16 MiB texture budget (see [font behavior](../assets/fonts/FONTS.md)).
- **API cache and rate limits**: API responses stay fresh for 5 minutes, library pages for 6 hours, and stale fallback bodies up to 30 days. confirmed membership writes invalidate the first cached index page. new browser sign-ins clear API caches while preserving artwork, history, and retry deadlines. the shared atomic Web API retry deadline is persisted in `state.json` and never shortened.
- **state file**: `state.json` stores window/UI preferences, local playlist pins, retry deadline, Soloist quality setting, and minimal `last_played` track metadata (no client-side queue snapshots).

## diagnostics and portability

logs record endpoint shapes, status codes, timings, counts, and state flags. never log credentials, API keys, tokens, redirect URLs, account or device IDs, response bodies, or raw Soloist stdout/stderr.

platform boundaries stay in OS-specific files. credentials use Secret Service (Linux), Keychain Services with a `0600` `credentials.json` fallback (macOS), or Credential Manager (Windows). MPRIS is Linux-only.
