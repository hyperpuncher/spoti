#!/bin/sh
set -eu
umask 022
# Thin AppImage: reuses install.sh and bundles only SDL3, SDL3_image, and
# libcurl (with private static OpenSSL and WebSockets) so host GPU drivers,
# Wayland, PipeWire, and system libraries remain native.
out=${1:?output .AppImage path required}
deps=${2:-build/appimage-deps}

# shellcheck disable=SC2016
if ! readelf -d build/spoti | grep -Eq '(RUNPATH|RPATH).*\$ORIGIN/\.\./lib'; then
	# shellcheck disable=SC2016
	printf 'build/spoti must be linked with $ORIGIN/../lib rpath for AppImage\n' >&2
	exit 1
fi

stage=$(mktemp -d)
sqfs=$(mktemp)
trap 'rm -rf "$stage" "$sqfs"' EXIT
chmod 0755 "$stage"

sh packaging/linux/install.sh "$stage" spoti

install -Dm644 "$deps/lib/libSDL3.so.0" "$stage/usr/lib/libSDL3.so.0"
install -Dm644 "$deps/lib/libSDL3_image.so.0" "$stage/usr/lib/libSDL3_image.so.0"
install -Dm644 "$deps/lib/libcurl.so.4" "$stage/usr/lib/libcurl.so.4"
install -Dm644 "$deps/share/licenses/sdl3.txt" "$stage/usr/share/licenses/spoti/sdl3.txt"
install -Dm644 "$deps/share/licenses/openssl.txt" "$stage/usr/share/licenses/spoti/openssl.txt"
install -Dm644 packaging/linux/type2-runtime-LICENSE.txt "$stage/usr/share/licenses/spoti/type2-runtime.txt"

install -Dm644 packaging/linux/app.spoti.desktop "$stage/app.spoti.desktop"
install -Dm644 assets/app/icon.png "$stage/app.spoti.png"
ln -s app.spoti.png "$stage/.DirIcon"

cat >"$stage/AppRun" <<'EOF'
#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
if [ -z "${CURL_CA_BUNDLE:-}" ]; then
	for ca in \
		/etc/ssl/certs/ca-certificates.crt \
		/etc/pki/tls/certs/ca-bundle.crt \
		/etc/ssl/ca-bundle.pem \
		/var/lib/ca-certificates/ca-bundle.pem \
		/etc/ssl/cert.pem; do
		if [ -r "$ca" ]; then
			export CURL_CA_BUNDLE="$ca"
			break
		fi
	done
fi
exec "$here/usr/bin/spoti" "$@"
EOF
chmod 0755 "$stage/AppRun"

mksquashfs "$stage" "$sqfs" \
	-root-owned -noappend -comp zstd -Xcompression-level 19 -b 256K -no-xattrs -quiet

mkdir -p "$(dirname "$out")"
cat "$deps/runtime" "$sqfs" >"$out"
chmod 0755 "$out"
