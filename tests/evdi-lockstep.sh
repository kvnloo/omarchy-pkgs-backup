#!/bin/bash
set -euo pipefail

# The x86_64 modules recipes build one evdi release, so every Omarchy kernel
# loads the same module whichever of them is booted.

REPO_ROOT=$(realpath "${BASH_SOURCE[0]%/*}/..")
PKGBUILDS=${1:-"$REPO_ROOT/pkgbuilds"}
RECIPES=(linux-omarchy-modules linux-omarchy-eevdf-modules)

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Sourcing reads the recipes' variables without running any of their functions.
recipe() {
  (CARCH=x86_64; source "$1/PKGBUILD"; eval "$2")
}

version=$(recipe "$PKGBUILDS/${RECIPES[0]}" 'echo "$_evdiver"')
[[ -n $version ]] || fail "${RECIPES[0]} builds no evdi"

for name in "${RECIPES[@]:1}"; do
  found=$(recipe "$PKGBUILDS/$name" 'echo "$_evdiver"')
  [[ $found == "$version" ]] || fail "$name builds evdi ${found:-nothing}, ${RECIPES[0]} builds $version"
done

# Each kernel's evdi package must be built, put its module ahead of DKMS's for
# its kernel only, keep evdi-dkms off that kernel only, and hand that kernel,
# and no other, back to evdi-dkms when it is removed.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Runs a recipe's post_remove against a scratch tree holding its kernel and
# stock Arch's, with dkms stubbed to log calls and exit with $2.
run_post_remove() {
  local install=$1 status=$2 root="$scratch/root"
  rm -rf "$root"
  mkdir -p "$root/usr/src/evdi-$version" "$scratch/bin"
  touch "$root/usr/src/evdi-$version/dkms.conf"
  local k
  for k in "7.3.11-1-omarchy:$kernel" "7.3.11-arch1-1:linux"; do
    mkdir -p "$root/usr/lib/modules/${k%%:*}/build/include" "$root/usr/lib/modules/${k%%:*}/kernel"
    echo "${k#*:}" >"$root/usr/lib/modules/${k%%:*}/pkgbase"
  done
  printf '#!/bin/sh\necho "$*" >>"%s/dkms.log"\necho "dkms failed" >&2\nexit %s\n' "$scratch" "$status" >"$scratch/bin/dkms"
  chmod +x "$scratch/bin/dkms"
  : >"$scratch/dkms.log"
  (PATH="$scratch/bin:$PATH" EVDI_INSTALL_ROOT=$root; export PATH EVDI_INSTALL_ROOT
    source "$install"; post_remove) 2>"$scratch/stderr"
}

for name in "${RECIPES[@]}"; do
  kernel=${name%-modules}
  recipe "$PKGBUILDS/$name" "[[ \" \${pkgname[*]} \" == *\" $kernel-evdi \"* ]]" ||
    fail "$name does not build $kernel-evdi"
  body=$(recipe "$PKGBUILDS/$name" 'declare -f _package-evdi') ||
    fail "$name has no _package-evdi"
  grep -qF 'override evdi $kver extramodules' <<<"$body" &&
    grep -qF 'usr/lib/depmod.d/$_kernel-evdi.conf' <<<"$body" ||
    fail "$name: evdi has no depmod override for its kernel"
  grep -qF 'BUILD_EXCLUSIVE_KERNEL="^$"' <<<"$body" &&
    grep -qF 'etc/dkms/evdi--$kver.conf' <<<"$body" ||
    fail "$name: evdi does not keep evdi-dkms off its kernel"
  grep -qF 'install=evdi.install' <<<"$body" ||
    fail "$name: evdi has no removal scriptlet"

  install="$PKGBUILDS/$name/evdi.install"
  run_post_remove "$install" 0 || fail "$name: post_remove failed"
  expected="install evdi/$version -k 7.3.11-1-omarchy"
  [[ $(<"$scratch/dkms.log") == "$expected" ]] ||
    fail "$name: post_remove ran [$(paste -sd';' "$scratch/dkms.log")], expected [$expected] only"
  run_post_remove "$install" 1 || fail "$name: post_remove failed when dkms did"
  grep -q 'WARNING: evdi-dkms .* did not install for 7.3.11-1-omarchy' "$scratch/stderr" &&
    grep -q 'dkms failed' "$scratch/stderr" ||
    fail "$name: post_remove does not warn when evdi-dkms fails to install"
done

echo "evdi $version in step across ${#RECIPES[@]} modules recipes"
