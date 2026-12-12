#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
dependencies="$project_root/.dependencies"
prefix="$dependencies/pappl"
version=1.4.12
archive="$dependencies/pappl-$version.tar.gz"
checksum=5bc53039312c6867ee3a06b4573bdadc1b0fa042548ce2c23ea7c2cab5cb7f1d
openssl_prefix="${M04S_OPENSSL_PREFIX:-$(brew --prefix openssl@3)}"

mkdir -p "$dependencies"
if [[ ! -f "$archive" ]]; then
    curl --fail --silent --show-error --location \
        "https://codeload.github.com/michaelrsweet/pappl/tar.gz/refs/tags/v$version" \
        --output "$archive.download"
    mv "$archive.download" "$archive"
fi
printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 --check

scratch="$(mktemp -d "${TMPDIR:-/tmp}/m04s-pappl.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
tar -xzf "$archive" -C "$scratch"
cd "$scratch/pappl-$version"
/usr/bin/patch -p1 < "$project_root/Scripts/pappl-cups-media.patch"
export PKG_CONFIG_PATH="$openssl_prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export MACOSX_DEPLOYMENT_TARGET=14.0
./configure --prefix="$scratch/install" --with-dnssd=mdnsresponder --with-tls=openssl \
    --disable-shared --disable-libjpeg --disable-libpng --disable-libusb --disable-libpam
jobs="$(sysctl -n hw.logicalcpu 2>/dev/null || printf '4')"
make -C pappl -j "$jobs" libpappl.a

mkdir -p "$prefix/include/pappl" "$prefix/lib" "$prefix/licenses"
cp pappl/*.h "$prefix/include/pappl/"
/usr/bin/install -m 644 pappl/libpappl.a "$openssl_prefix/lib/libssl.a" "$openssl_prefix/lib/libcrypto.a" "$prefix/lib/"
/usr/bin/install -m 644 LICENSE "$prefix/licenses/PAPPL-LICENSE"
/usr/bin/install -m 644 NOTICE "$prefix/licenses/PAPPL-NOTICE"
/usr/bin/install -m 644 "$openssl_prefix/LICENSE.txt" "$prefix/licenses/OpenSSL-LICENSE"
