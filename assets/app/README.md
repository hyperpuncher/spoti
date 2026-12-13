# app icon

`icon.svg` is the shared source. the PNG and ICO outputs are committed.
macOS packaging compiles `packaging/macos/AppIcon.icon` with `xcrun actool`
into a Liquid Glass `Assets.car` and squircle `AppIcon.icns`.

regenerate them from the repository root after an SVG change:

```sh
svgo assets/app/icon.svg
rsvg-convert -w 1024 -h 1024 assets/app/icon.svg -o assets/app/icon.png
magick assets/app/icon.png -define icon:auto-resize=256,128,64,48,32,16 assets/app/icon.ico
```

- SDL uses the PNG for the running app on Linux and Windows, and for the in-app setup logo.
- Windows embeds the ICO through `packaging/windows/app.rc`.
- macOS compiles `packaging/macos/AppIcon.icon` into `Assets.car` and `AppIcon.icns`, then signs the bundle.
- Linux uses `app.spoti.desktop` and the `app.spoti` application ID.
