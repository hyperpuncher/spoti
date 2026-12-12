# spoti

lightweight native desktop client for [spotify](https://www.spotify.com)

<div>
	<picture>
		<source
			srcset=".github/screenshots/dark.webp"
			media="(prefers-color-scheme: dark)"
		>
		<source
			srcset=".github/screenshots/light.webp"
			media="(prefers-color-scheme: light)"
		>
		<img src=".github/screenshots/dark.webp" alt="spoti album library and player">
	</picture>
</div>

## features

- library browsing, search, and local playlist pins
- album details, artist discographies, and recent music from followed artists
- save music and add or remove tracks from playlists
- persistent playback queues, seeking, shuffle, and repeat
- lossless local playback via spotify soloist (auto-downloaded and auto-updated)
- spotify connect with playback transfer and remote controls
- cached artwork
- light and dark themes

## built with

- [odin](https://odin-lang.org/)
- [sdl3](https://www.libsdl.org/)
- [clay](https://github.com/nicbarker/clay)

## install

### arch

```sh
paru -S spoti-bin
```

```sh
paru -S spoti-git
```

### debian / ubuntu

> requires debian 13+ or ubuntu 26.04+

download `spoti-linux-amd64.deb` or `spoti-linux-arm64.deb` from [releases](https://github.com/hyperpuncher/spoti/releases/latest) and run:

```sh
sudo apt install ./spoti-linux-amd64.deb
```

### appimage

> requires glibc 2.39+ (ubuntu / pop!_os 24.04+, debian 13+, fedora 40+, arch) and native wayland

download `spoti-linux-x86_64.AppImage` or `spoti-linux-aarch64.AppImage` from [releases](https://github.com/hyperpuncher/spoti/releases/latest) and run:

```sh
chmod +x spoti-linux-x86_64.AppImage
./spoti-linux-x86_64.AppImage
```

### macos

```sh
brew install hyperpuncher/tap/spoti
```

## development

> requires odin, just, and the [native dependencies](docs/development.md)

```sh
just build
just run
just test
```

> requires spotify premium for local playback

## documentation

- [development and dependencies](docs/development.md)
- [spotify setup and limits](docs/spotify.md)
- [architecture and decisions](docs/architecture.md)
