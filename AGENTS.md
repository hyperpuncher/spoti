# spoti agent notes

## workflow

- run `just fmt`, `just check`, and `just test` after code changes
- keep the README short; put setup, architecture, and decisions in tracked `docs/` files
- check Odin core/vendor packages before adding native bindings
- Linux uses native Wayland only; direct SDL3 and Clay
- use heap-allocated `.Single_Thread` arenas from `core:mem/virtual` (`init_arena` / `destroy_arena`) for grouped library response lifetimes so moves never invalidate dynamic-array allocators
- keep network, cover decoding, and playback work off the UI thread
- derive UI, footer, seek, device picker, and MPRIS playback state from `current_playback(app)` (live Soloist state, remote `GET /v1/me/player` state, or `last_played` fallback); do not mirror playback status or track metadata into duplicate UI fields
- local playback runs through Spotify Soloist over loopback WebSocket (`ws://127.0.0.1:<port>`); never redistribute or bundle Soloist binaries
- do not log credentials, API keys, tokens, redirect URLs, device IDs, response bodies, or raw Soloist stdout/stderr
- keep UI icons as optimized white SVGs; do not add generated PNG copies

## local references

- Odin language: `~/docs/odin-lang.org/content/docs/{overview,faq,demo,testing}.md`
- Odin core APIs and examples: `~/docs/Odin/core/`, `~/docs/odin-examples/`
- Clay layout engine: `vendor/clay/`
- Clay SDL3 renderer reference: `~/docs/clay/renderers/SDL3/clay_renderer_SDL3.c`
- SDL3 API: `~/docs/sdlwiki/SDL3/`
- pango: `~/docs/pango/`
- native text backends: `ui/native_text/`
- SDL_image: `~/docs/SDL_image/`
- Spotify Web API & Soloist docs: `~/docs/spotify-web-api/` (run `~/docs/spotify-web-api/update.sh` to refresh)
- Spotify Web API schema: `~/docs/spotify-web-api/open-api-schema.yaml`
- Spotify policy: `~/docs/spotify-web-api/policies.yaml`
- Spotifast behavior reference: `~/docs/spotifast/`
- Lucide sources: `~/docs/lucide/`

## product rules

- use the official OpenAPI schema as endpoint authority
- before adding or changing an endpoint, read its whole path block: list every method, read each `operationId`, and reject anything marked `deprecated: true`; prefer `/playlists/{id}/items` over the deprecated `/playlists/{id}/tracks`, and `/me/library` over the deprecated `/me/tracks`, `/me/albums`, `/me/episodes` and `/me/shows` writes and contains checks
- Soloist defaults to Very high (320 kbps) with optional Lossless (24-bit/44.1 kHz) in `state.json`
- library grids use 2 to 4 columns and load more automatically near the bottom
- virtualize library cards, discography, and track rows with full-height spacers; Clay culls drawing, not layout, and tracks only 100 clip containers
- square cover artwork must not be cropped or otherwise materially altered; dedicated artist and playlist banners may use a centered crop to fill a height-limited header
