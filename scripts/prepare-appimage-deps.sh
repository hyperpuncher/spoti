#!/bin/sh
set -eu

# Build the three portable AppImage libraries (SDL3, SDL3_image with static
# libwebp, and unversioned libcurl with static OpenSSL) and fetch the static
# FUSE3 AppImage type2-runtime.
prefix=${1:-build/appimage-deps}
mkdir -p "$prefix"
prefix=$(CDPATH='' cd -- "$prefix" && pwd)

arch=$(uname -m)
case $arch in
x86_64)
	ssl_target=linux-x86_64
	runtime_sha=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d
	;;
aarch64)
	ssl_target=linux-aarch64
	runtime_sha=00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444
	;;
*)
	printf 'unsupported AppImage architecture: %s\n' "$arch" >&2
	exit 1
	;;
esac

SDL_VERSION=3.4.22
SDL_SHA=60311d7eb782ba4db8dcf29c01c25e04071973a464a31dd96016dcdbe3ec9427
SDL_IMAGE_VERSION=3.4.10
SDL_IMAGE_SHA=081f583c499b34e0b573d84b7e13cdb6f74328eb35510e1a38504f22a20f7ebb
WEBP_VERSION=1.6.0
WEBP_SHA=e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564
OPENSSL_VERSION=3.5.10
OPENSSL_SHA=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
CURL_VERSION=8.24.0
CURL_TAG=curl-8_24_0
CURL_SHA=fc2186817a3966cc99567da5d7284bcd5ed0538d654a634f666ebeeeebe4b174
RUNTIME_RELEASE=20251108

stamp="v3|$arch|$SDL_VERSION|$SDL_IMAGE_VERSION|$WEBP_VERSION|$OPENSSL_VERSION|$CURL_VERSION|$RUNTIME_RELEASE"
if [ -f "$prefix/.stamp" ] && [ "$(cat "$prefix/.stamp")" = "$stamp" ] &&
	[ -x "$prefix/runtime" ] &&
	[ -f "$prefix/lib/libSDL3.so.0" ] &&
	[ -f "$prefix/lib/libSDL3_image.so.0" ] &&
	[ -f "$prefix/lib/libcurl.so.4" ]; then
	exit 0
fi

jobs=$(nproc 2>/dev/null || echo 4)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
	curl -fsSL --retry 3 "$1" -o "$2"
	actual=$(sha256sum "$2" | awk '{print $1}')
	if [ "$actual" != "$3" ]; then
		printf 'checksum mismatch for %s\nexpected: %s\nactual:   %s\n' "$1" "$3" "$actual" >&2
		exit 1
	fi
}

check_needed() {
	lib=$1
	shift
	for dep in $(readelf -d "$lib" | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p'); do
		ok=0
		for allowed in "$@"; do
			# shellcheck disable=SC2254
			case $dep in
			$allowed)
				ok=1
				break
				;;
			esac
		done
		if [ "$ok" -ne 1 ]; then
			printf 'unexpected dependency %s in %s\n' "$dep" "$lib" >&2
			exit 1
		fi
	done
}

rm -rf "${prefix:?}/lib" "${prefix:?}/include" "${prefix:?}/share" "${prefix:?}/bin" "${prefix:?}/runtime" "${prefix:?}/.stamp"

fetch "https://github.com/libsdl-org/SDL/releases/download/release-$SDL_VERSION/SDL3-$SDL_VERSION.tar.gz" \
	"$work/sdl3.tar.gz" "$SDL_SHA"
fetch "https://github.com/libsdl-org/SDL_image/releases/download/release-$SDL_IMAGE_VERSION/SDL3_image-$SDL_IMAGE_VERSION.tar.gz" \
	"$work/sdl3_image.tar.gz" "$SDL_IMAGE_SHA"
fetch "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-$WEBP_VERSION.tar.gz" \
	"$work/libwebp.tar.gz" "$WEBP_SHA"
fetch "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz" \
	"$work/openssl.tar.gz" "$OPENSSL_SHA"
fetch "https://github.com/curl/curl/releases/download/$CURL_TAG/curl-$CURL_VERSION.tar.xz" \
	"$work/curl.tar.xz" "$CURL_SHA"
fetch "https://github.com/AppImage/type2-runtime/releases/download/$RUNTIME_RELEASE/runtime-$arch" \
	"$work/runtime" "$runtime_sha"

tar -xzf "$work/sdl3.tar.gz" -C "$work"
tar -xzf "$work/sdl3_image.tar.gz" -C "$work"
tar -xzf "$work/libwebp.tar.gz" -C "$work"
tar -xzf "$work/openssl.tar.gz" -C "$work"
tar -xJf "$work/curl.tar.xz" -C "$work"

# SDL3: native Wayland video + renderer only (Soloist owns audio output).
cmake -S "$work/SDL3-$SDL_VERSION" -B "$work/build-sdl3" -G Ninja \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX="$prefix" \
	-DCMAKE_INSTALL_LIBDIR=lib \
	-DSDL_SHARED=ON \
	-DSDL_STATIC=OFF \
	-DSDL_TEST_LIBRARY=OFF \
	-DSDL_TESTS=OFF \
	-DSDL_EXAMPLES=OFF \
	-DSDL_AUDIO=OFF \
	-DSDL_CAMERA=OFF \
	-DSDL_JOYSTICK=OFF \
	-DSDL_HAPTIC=OFF \
	-DSDL_HIDAPI=OFF \
	-DSDL_POWER=OFF \
	-DSDL_SENSOR=OFF \
	-DSDL_DIALOG=OFF \
	-DSDL_TRAY=OFF \
	-DSDL_NOTIFICATION=OFF \
	-DSDL_X11=OFF \
	-DSDL_WAYLAND=ON \
	-DSDL_WAYLAND_SHARED=ON \
	-DSDL_WAYLAND_LIBDECOR=ON \
	-DSDL_WAYLAND_LIBDECOR_SHARED=ON
cmake --build "$work/build-sdl3" --parallel "$jobs"
cmake --install "$work/build-sdl3"

# SDL3_image: built-in JPEG/PNG/SVG plus statically linked vendored libwebp.
rm -rf "$work/SDL3_image-$SDL_IMAGE_VERSION/external/libwebp"
mv "$work/libwebp-$WEBP_VERSION" "$work/SDL3_image-$SDL_IMAGE_VERSION/external/libwebp"
# shellcheck disable=SC2016
cmake -S "$work/SDL3_image-$SDL_IMAGE_VERSION" -B "$work/build-sdl3-image" -G Ninja \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX="$prefix" \
	-DCMAKE_INSTALL_LIBDIR=lib \
	-DCMAKE_PREFIX_PATH="$prefix" \
	-DCMAKE_INSTALL_RPATH='$ORIGIN' \
	-DCMAKE_BUILD_WITH_INSTALL_RPATH=ON \
	-DCMAKE_SHARED_LINKER_FLAGS="-Wl,--gc-sections,--exclude-libs,ALL" \
	-DBUILD_SHARED_LIBS=ON \
	-DSDLIMAGE_VENDORED=ON \
	-DSDLIMAGE_DEPS_SHARED=OFF \
	-DSDLIMAGE_BACKEND_STB=ON \
	-DSDLIMAGE_PNG_LIBPNG=OFF \
	-DSDLIMAGE_JPG=ON \
	-DSDLIMAGE_PNG=ON \
	-DSDLIMAGE_SVG=ON \
	-DSDLIMAGE_WEBP=ON \
	-DSDLIMAGE_WEBP_SAVE=OFF \
	-DSDLIMAGE_AVIF=OFF \
	-DSDLIMAGE_TIF=OFF \
	-DSDLIMAGE_JXL=OFF \
	-DSDLIMAGE_SAMPLES=OFF \
	-DSDLIMAGE_TESTS=OFF \
	-DSDLIMAGE_STRICT=ON
cmake --build "$work/build-sdl3-image" --parallel "$jobs"
cmake --install "$work/build-sdl3-image"

# OpenSSL: slim TLS-only static PIC build linked privately into libcurl so
# host libssl SONAME differences (OpenSSL 3 vs 4) never break the AppImage.
(
	cd "$work/openssl-$OPENSSL_VERSION"
	./Configure "$ssl_target" \
		--prefix="$work/ssl" \
		--libdir=lib \
		no-shared no-tests no-apps no-docs no-deprecated no-legacy \
		no-engine no-dso no-cms no-comp no-srp no-ts no-psk \
		no-ssl3 no-tls1 no-tls1_1 no-dtls \
		no-aria no-bf no-blake2 no-camellia no-cast no-idea no-md2 no-md4 \
		no-mdc2 no-rc2 no-rc4 no-rc5 no-rmd160 no-scrypt no-seed \
		no-siphash no-sm2 no-sm3 no-sm4 no-whirlpool \
		-fPIC -ffunction-sections -fdata-sections
	make -j"$jobs"
	make install_sw
)

# libcurl: HTTP/HTTPS with private static OpenSSL and host libz (unversioned
# symbols avoid CURL_OPENSSL_4 vs CURL_4 mismatches across Linux distros).
cmake -S "$work/curl-$CURL_VERSION" -B "$work/build-curl" -G Ninja \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX="$prefix" \
	-DCMAKE_INSTALL_LIBDIR=lib \
	-DCMAKE_PREFIX_PATH="$work/ssl" \
	-DCMAKE_SHARED_LINKER_FLAGS="-Wl,--gc-sections,--exclude-libs,ALL" \
	-DBUILD_SHARED_LIBS=ON \
	-DBUILD_STATIC_LIBS=OFF \
	-DBUILD_CURL_EXE=OFF \
	-DBUILD_TESTING=OFF \
	-DBUILD_EXAMPLES=OFF \
	-DBUILD_LIBCURL_DOCS=OFF \
	-DBUILD_MISC_DOCS=OFF \
	-DENABLE_CURL_MANUAL=OFF \
	-DHTTP_ONLY=ON \
	-DCURL_DISABLE_LDAP=ON \
	-DCURL_DISABLE_LDAPS=ON \
	-DCURL_DISABLE_WEBSOCKETS=ON \
	-DCURL_USE_PKGCONFIG=OFF \
	-DCURL_USE_OPENSSL=ON \
	-DOPENSSL_ROOT_DIR="$work/ssl" \
	-DOPENSSL_USE_STATIC_LIBS=ON \
	-DCURL_ZLIB=ON \
	-DCURL_BROTLI=OFF \
	-DCURL_ZSTD=OFF \
	-DUSE_LIBIDN2=OFF \
	-DCURL_USE_LIBPSL=OFF \
	-DCURL_USE_LIBSSH2=OFF \
	-DCURL_USE_LIBSSH=OFF \
	-DUSE_NGHTTP2=OFF \
	-DCURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt \
	-DCURL_CA_PATH=/etc/ssl/certs \
	-DCURL_CA_FALLBACK=OFF
cmake --build "$work/build-curl" --parallel "$jobs"
cmake --install "$work/build-curl"

strip --strip-unneeded \
	"$prefix/lib/libSDL3.so.0" \
	"$prefix/lib/libSDL3_image.so.0" \
	"$prefix/lib/libcurl.so.4"

check_needed "$prefix/lib/libSDL3.so.0" \
	'libc.so.6' 'libm.so.6' 'libgcc_s.so.1' 'ld-linux*'
check_needed "$prefix/lib/libSDL3_image.so.0" \
	'libSDL3.so.0' 'libc.so.6' 'libm.so.6' 'libgcc_s.so.1' 'ld-linux*'
check_needed "$prefix/lib/libcurl.so.4" \
	'libz.so.1' 'libc.so.6' 'libm.so.6' 'libdl.so.2' 'libpthread.so.0' 'libgcc_s.so.1' 'ld-linux*'

mkdir -p "$prefix/share/licenses"
install -Dm644 "$work/SDL3-$SDL_VERSION/LICENSE.txt" "$prefix/share/licenses/sdl3.txt"
install -Dm644 "$work/openssl-$OPENSSL_VERSION/LICENSE.txt" "$prefix/share/licenses/openssl.txt"
install -Dm755 "$work/runtime" "$prefix/runtime"

# Keep only shared libs, licenses, and runtime so the CI cache stays compact.
rm -rf "${prefix:?}/include" "${prefix:?}/lib/cmake" "${prefix:?}/lib/pkgconfig" "${prefix:?}/bin" "${prefix:?}/share/man" "${prefix:?}/share/licenses/SDL3" "${prefix:?}/share/licenses/SDL3_image"
printf '%s\n' "$stamp" >"$prefix/.stamp"
