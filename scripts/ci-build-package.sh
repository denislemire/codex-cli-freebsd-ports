#!/bin/sh
set -eu

test "$(uname -m)" = amd64
test "$(uname -r | cut -d. -f1)" = 16
: "${PORTS_REVISION:?}"

uname -a
sysctl hw.ncpu hw.physmem
df -h .

mkdir -p /tmp/ports /tmp/distfiles /tmp/packages /tmp/work
curl -fsSL --retry 3 \
    "https://codeload.github.com/freebsd/freebsd-ports/tar.gz/${PORTS_REVISION}" \
    -o /tmp/ports.tar.gz
tar -xf /tmp/ports.tar.gz -C /tmp/ports --strip-components 1
sudo env IGNORE_OSVERSION=yes pkg install -y \
    gn protobuf rust cmake-core pkgconf llvm21 ninja zstd alsa-lib dbus \
    oniguruma glib gettext-runtime bash ripgrep gmake python312

# V8's link is too large for the default release LTO setting on this executor.
export CARGO_PROFILE_RELEASE_LTO=false
make -C misc/codex PORTSDIR=/tmp/ports DISTDIR=/tmp/distfiles \
    WRKDIRPREFIX=/tmp/work PACKAGES=/tmp/packages BATCH=yes \
    MAKE_JOBS_NUMBER="$(sysctl -n hw.ncpu)" WITHOUT_LTO=yes package

version=$(make -C misc/codex PORTSDIR=/tmp/ports -V DISTVERSION)
cd /tmp/packages/All
package="codex-${version}.pkg"
test "$(pkg query -F "$package" '%n-%v')" = "codex-${version}"
sudo env IGNORE_OSVERSION=yes pkg add "$package"
test "$(codex --version)" = "codex-cli ${version}"
codex --help >/dev/null
sha256 "$package" | tee "$package.sha256"
# Keep each stored part small enough to finish within the storage proxy timeout.
split -b 8m "$package" "$package.part-"
mv "$package" ../
