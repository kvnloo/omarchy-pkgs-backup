#!/bin/bash
set -euo pipefail

# aurora-flatpak-gl builds the aarch64 Flatpak GL extension from the same
# omacom/mesa commit that mesa-aurora ships on the host, so Flatpak apps and
# host apps stay on the same DRM UAPI and driver fixes while allowing
# independent pkgrel rebuilds.

REPO_ROOT=$(realpath "$(dirname -- "${BASH_SOURCE[0]}")/..")
PKGBUILDS=${1:-"$REPO_ROOT/pkgbuilds"}
MESA="$PKGBUILDS/mesa-aurora"
FLATPAK_GL="$PKGBUILDS/aurora-flatpak-gl"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

recipe() {
  (CARCH=aarch64; source "$1/PKGBUILD"; eval "$2")
}

mesa_epoch=$(recipe "$MESA" 'echo "${epoch:-0}"')
mesa_ver=$(recipe "$MESA" 'echo "$pkgver"')
mesa_commit=$(recipe "$MESA" 'echo "$_commit"')

gl_epoch=$(recipe "$FLATPAK_GL" 'echo "${epoch:-0}"')
gl_ver=$(recipe "$FLATPAK_GL" 'echo "$pkgver"')
gl_commit=$(recipe "$FLATPAK_GL" 'echo "$_commit"')

[[ $gl_epoch == "$mesa_epoch" ]] || fail "aurora-flatpak-gl epoch is $gl_epoch, mesa-aurora is $mesa_epoch"
[[ $gl_ver == "$mesa_ver" ]] || fail "aurora-flatpak-gl pkgver is $gl_ver, mesa-aurora is $mesa_ver"
[[ $gl_commit == "$mesa_commit" ]] || fail "aurora-flatpak-gl _commit is $gl_commit, mesa-aurora is $mesa_commit"

grep -q 'https://codeload.github.com/omacom/mesa/tar.gz/@COMMIT@' \
  "$FLATPAK_GL/org.freedesktop.Platform.GL.aurora.yml.in" || \
  fail "aurora-flatpak-gl manifest does not fetch Mesa from omacom/mesa"

echo "PASS: aurora-flatpak-gl $gl_epoch:$gl_ver ($gl_commit) matches mesa-aurora"
