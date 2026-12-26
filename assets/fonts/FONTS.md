# fonts

Geist is the primary face on all platforms:

- `Geist[wght].ttf`: regular (400) for body text and numbers, medium (500) for track titles, extra bold (800) for headings.
- `OFL.txt`: SIL Open Font License (source: https://github.com/vercel/geist-font).

`SPOTI_FONTS` overrides the font directory without replacing system fallback fonts.

## native text backends

| platform | layout and fallback | rasterization |
| --- | --- | --- |
| Linux | pango 1.56+ | Cairo |
| Windows | DirectWrite | Direct2D |
| macOS | CoreText | CoreGraphics |

each backend in `ui/native_text/` calls the platform text stack directly from Odin for shaping, bidi runs, installed-font fallback, color emoji, ellipsis, and editor geometry. Linux requires installed script, symbol, and color emoji fonts (such as Noto and Noto Color Emoji).

## ownership and caching

text engines, layouts, and textures stay on the UI thread. SDL3 receives premultiplied label textures keyed with foreground color so color emoji are not tinted. measurement, drawing, fitting, and editing share up to 2,048 cached layouts with a soft 16 MiB texture budget (LRU eviction after presentation).
