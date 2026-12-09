#!/bin/sh
set -eu
umask 022
# Debian package: reuses install.sh so binary, assets, desktop entry and
# licenses stay aligned with the Arch package.
out=${1:?output .deb path required}
version=${2:?package version required}
arch=${3:?Debian architecture required}

case $arch in
amd64 | arm64) ;;
*)
	echo "unsupported Debian architecture: $arch" >&2
	exit 1
	;;
esac

case $version in
[0-9]*[!0-9A-Za-z.+:~-]* | [!0-9]*)
	echo "invalid Debian version: $version" >&2
	exit 1
	;;
esac

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
chmod 0755 "$stage"

sh packaging/linux/install.sh "$stage" spoti
mkdir -p "$stage/usr/share/doc"
mv "$stage/usr/share/licenses/spoti" "$stage/usr/share/doc/spoti"
mv "$stage/usr/share/doc/spoti/LICENSE" "$stage/usr/share/doc/spoti/copyright"
rmdir "$stage/usr/share/licenses"

size=$(du -sk "$stage" | awk '{print $1}')
mkdir -p "$stage/DEBIAN"
chmod 0755 "$stage/DEBIAN"
cat >"$stage/DEBIAN/control" <<EOF
Package: spoti
Version: $version
Section: sound
Priority: optional
Architecture: $arch
Maintainer: hyperpuncher <39203616+hyperpuncher@users.noreply.github.com>
Homepage: https://github.com/hyperpuncher/spoti
Installed-Size: $size
Depends: libc6 (>= 2.34), libcairo2, libcurl4t64 (>= 7.86) | libcurl4 (>= 7.86), libfontconfig1, libglib2.0-0t64 | libglib2.0-0, libpango-1.0-0, libpangocairo-1.0-0, libpangoft2-1.0-0, libsdl3-0, libsdl3-image0, libsecret-1-0, libsystemd0, zlib1g, hicolor-icon-theme, xdg-utils
Recommends: fonts-noto-core, fonts-noto-cjk, fonts-noto-color-emoji
Description: lightweight native Spotify client
 Native desktop client for Spotify built with Odin, SDL3, and Clay.
EOF
chmod 0644 "$stage/DEBIAN/control"

mkdir -p "$(dirname "$out")"
dpkg-deb --root-owner-group -Zxz --build "$stage" "$out"
