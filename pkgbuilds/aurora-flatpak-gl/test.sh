#!/bin/bash
set -euo pipefail

PKG_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

bash -n "$PKG_DIR/aurora-flatpak-gl"
bash -n "$PKG_DIR/build-extension.sh"
bash -n "$PKG_DIR/validate-repo.sh"
bash -n "$PKG_DIR/aurora-flatpak-gl.install"
bash -n "$PKG_DIR/aurora-flatpak-gl.sh"
python3 -B -c 'import ast, pathlib, sys; [ast.parse(pathlib.Path(p).read_text()) for p in sys.argv[1:]]' \
  "$PKG_DIR/user-gl.py" "$PKG_DIR/validate-repository.py"

python3 -B - "$PKG_DIR" <<'PY'
import importlib.util
import json
import struct
import sys
import tempfile
from pathlib import Path
from unittest import mock

pkg_dir = Path(sys.argv[1])

def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

user_gl = load_module("user_gl", pkg_dir / "user-gl.py")
validator = load_module("validate_repository", pkg_dir / "validate-repository.py")

# 1. Verify user-gl.py mirrors only the three aarch64 GL keys and respects user overrides.
with tempfile.TemporaryDirectory(prefix="aurora-flatpak-gl-test-") as td:
    tmp = Path(td)
    system = tmp / "system-global"
    target = tmp / "user-global"
    state = tmp / ".aurora-gl-defaults"
    system.write_text(
        "[Environment]\n"
        "LD_LIBRARY_PATH=/app/lib/should-not-copy\n"
        "LIBGL_DRIVERS_PATH=/usr/lib/aarch64-linux-gnu/GL/aurora/lib/dri:/usr/lib/aarch64-linux-gnu/GL/lib/dri\n"
        "__EGL_VENDOR_LIBRARY_FILENAMES=/usr/lib/aarch64-linux-gnu/GL/glvnd/egl_vendor.d/50_mesa.json\n"
        "VK_DRIVER_FILES=/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/asahi_icd.aarch64.json:/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/lvp_icd.aarch64.json\n"
        "UNRELATED=should-not-copy\n"
    )
    target.write_text("[Environment]\nVK_DRIVER_FILES=/custom/icd.json\n")

    captured = []
    def fake_run(cmd, check=False):
        captured.append(cmd)
        # Simulate flatpak override writing the lines to target
        env_lines = [arg.removeprefix("--env=") for arg in cmd if arg.startswith("--env=")]
        with target.open("a") as fh:
            for line in env_lines:
                fh.write(line + "\n")

    with mock.patch.object(user_gl.subprocess, "run", side_effect=fake_run):
        user_gl.sync(target, state, system)

    assert len(captured) == 1, f"expected one flatpak override call, got {captured}"
    args = captured[0]
    assert not any("VK_DRIVER_FILES=" in a for a in args), "overwrote user VK_DRIVER_FILES"
    assert not any("LD_LIBRARY_PATH=" in a for a in args), "mirrored LD_LIBRARY_PATH"
    assert not any("UNRELATED=" in a for a in args), "copied unrelated env var"
    assert any("LIBGL_DRIVERS_PATH=/usr/lib/aarch64-linux-gnu/GL/aurora/lib/dri:/usr/lib/aarch64-linux-gnu/GL/lib/dri" in a for a in args)
    assert any("__EGL_VENDOR_LIBRARY_FILENAMES=/usr/lib/aarch64-linux-gnu/GL/glvnd/egl_vendor.d/50_mesa.json" in a for a in args)

    # Stopping removes only owned lines and preserves user's VK_DRIVER_FILES.
    user_gl.sync(target, state, None)
    assert not state.exists(), "state file not cleaned up"
    remaining = target.read_text()
    assert "VK_DRIVER_FILES=/custom/icd.json" in remaining
    assert "LIBGL_DRIVERS_PATH=" not in remaining
    assert "__EGL_VENDOR_LIBRARY_FILENAMES=" not in remaining

    # Unsetting one Aurora GL key system-wide still mirrors the other two (F12).
    system_custom = tmp / "system-global-custom"
    target_custom = tmp / "user-global-custom"
    state_custom = tmp / ".aurora-gl-defaults-custom"
    system_custom.write_text(
        "[Context]\n"
        "unset-environment=LIBGL_DRIVERS_PATH;\n"
        "[Environment]\n"
        "__EGL_VENDOR_LIBRARY_FILENAMES=/usr/lib/aarch64-linux-gnu/GL/glvnd/egl_vendor.d/50_mesa.json\n"
        "VK_DRIVER_FILES=/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/asahi_icd.aarch64.json:/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/lvp_icd.aarch64.json\n"
    )
    captured.clear()
    with mock.patch.object(user_gl.subprocess, "run", side_effect=lambda cmd, check=False: captured.append(cmd)):
        user_gl.sync(target_custom, state_custom, system_custom)
    assert len(captured) == 1, f"expected one flatpak override call, got {captured}"
    custom_args = captured[0]
    assert not any("LIBGL_DRIVERS_PATH=" in a for a in custom_args), "mirrored unset LIBGL_DRIVERS_PATH"
    assert any("__EGL_VENDOR_LIBRARY_FILENAMES=" in a for a in custom_args), "failed to mirror EGL vendor"
    assert any("VK_DRIVER_FILES=" in a for a in custom_args), "failed to mirror VK_DRIVER_FILES"

# 2. Verify validate-repository.py accepts a valid synthetic 26.08 aarch64 payload
#    and rejects a wrong Mesa commit.
with tempfile.TemporaryDirectory(prefix="aurora-flatpak-gl-val-") as td:
    tmp = Path(td)
    repo = tmp / "repo"
    repo.mkdir()
    commit = "b55088aa4ee3004f99764d6f066a40623d61b243"
    (repo / "aurora-mesa-commit.26.08").write_text(commit + "\n")

    elf_a64 = b"\x7fELF\x02\x01" + b"\x00" * 12 + struct.pack("<H", 183)

    def fake_checkout(ref, tree):
        assert ref == "runtime/org.freedesktop.Platform.GL.aurora/aarch64/26.08"
        tree = Path(tree)
        files = tree / "files"
        (files / "lib/dri").mkdir(parents=True)
        (files / "lib/mesa").mkdir(parents=True)
        (files / "vulkan/icd.d").mkdir(parents=True)
        (files / "glvnd/egl_vendor.d").mkdir(parents=True)
        (files / "share/drirc.d").mkdir(parents=True)
        (tree / "metadata").write_text(
            "[Runtime]\nname=org.freedesktop.Platform.GL.aurora\n\n"
            "[ExtensionOf]\nref=runtime/org.freedesktop.Platform/aarch64/26.08\npriority=10\n"
        )
        (files / ".aurora-mesa-commit").write_text(commit + "\n")
        (files / "lib/libvulkan_asahi.so").write_bytes(
            elf_a64 + f"Mesa 27.0.0-devel (git-{commit[:10]}), Borealis".encode()
        )
        for rel in (
            "lib/libvulkan_lvp.so",
            "lib/libEGL_mesa.so.0",
            "lib/libGLX_mesa.so.0",
            "lib/libgbm.so.1",
            "lib/libgallium-27.0.0-devel.so",
            "lib/libLLVM.so.22.1",
            "lib/dri/aurora_dri.so",
            "lib/dri/asahi_dri.so",
            "lib/dri/zink_dri.so",
            "lib/dri/swrast_dri.so",
        ):
            (files / rel).write_bytes(elf_a64)
        for so in ("libEGL_mesa.so.0", "libGLX_mesa.so.0", "libgbm.so.1", "libgallium-27.0.0-devel.so"):
            (files / "lib/mesa" / so).symlink_to(f"../{so}")
        (files / "vulkan/icd.d/asahi_icd.aarch64.json").write_text(
            json.dumps({"ICD": {"library_path": "/usr/lib/aarch64-linux-gnu/GL/aurora/lib/libvulkan_asahi.so"}})
        )
        (files / "vulkan/icd.d/lvp_icd.aarch64.json").write_text(
            json.dumps({"ICD": {"library_path": "/usr/lib/aarch64-linux-gnu/GL/aurora/lib/libvulkan_lvp.so"}})
        )
        (files / "glvnd/egl_vendor.d/50_mesa.json").write_text(
            json.dumps({"ICD": {"library_path": "/usr/lib/aarch64-linux-gnu/GL/aurora/lib/libEGL_mesa.so.0"}})
        )
        (files / "share/drirc.d/00-hk-defaults.conf").write_text("<option name='hk_report_honeykrisp_driver_id' value='true'/>\n")

    icd = validator.validate(repo, commit, checkout=fake_checkout)
    assert icd == "asahi_icd.aarch64.json", f"unexpected ICD {icd}"

    try:
        validator.validate(repo, "0" * 40, checkout=fake_checkout)
    except ValueError:
        pass
    else:
        raise AssertionError("validator accepted wrong commit")

print("PASS: aurora-flatpak-gl unit tests")
PY

# 3. Verify aurora-flatpak-gl enable/disable/remove_overrides/installed_icd_mode
#    behavior with a stub flatpak binary.
tmp_gl=$(mktemp -d -t aurora-flatpak-gl-sh-XXXXXX)
trap 'rm -rf "$tmp_gl"' EXIT
mkdir -p "$tmp_gl/bin" "$tmp_gl/repo/objects" \
  "$tmp_gl/repo/refs/heads/runtime/org.freedesktop.Platform.GL.aurora/aarch64" \
  "$tmp_gl/installed/files/vulkan/icd.d"
touch "$tmp_gl/repo/refs/heads/runtime/org.freedesktop.Platform.GL.aurora/aarch64/26.08"
printf '{"ICD":{"library_path":"/usr/lib/aarch64-linux-gnu/GL/aurora/lib/libvulkan_asahi.so"}}\n' \
  > "$tmp_gl/installed/files/vulkan/icd.d/asahi_icd.aarch64.json"

cat > "$tmp_gl/bin/flatpak" <<'STUB'
#!/bin/bash
set -euo pipefail
log=${STUB_FLATPAK_LOG:?}
state=${STUB_FLATPAK_STATE:?}
overrides=${AURORA_FLATPAK_GL_OVERRIDES:?}
printf '%s\n' "$*" >> "$log"
case "${1-}" in
  remotes)
    show_disabled=0
    for a in "$@"; do [ "$a" = "--show-disabled" ] && show_disabled=1; done
    if [ -f "$state/remote-enabled" ]; then
      echo "aurora-gl"
    elif [ -f "$state/remote-disabled" ] && [ "$show_disabled" -eq 1 ]; then
      echo "aurora-gl"
    fi
    ;;
  remote-add)
    [ ! -f "$state/remote-enabled" ] && [ ! -f "$state/remote-disabled" ] || {
      echo "remote aurora-gl already exists" >&2; exit 1
    }
    touch "$state/remote-enabled"
    ;;
  remote-modify)
    rm -f "$state/remote-disabled"
    touch "$state/remote-enabled"
    ;;
  remote-delete)
    rm -f "$state/remote-enabled" "$state/remote-disabled"
    ;;
  install)
    touch "$state/installed"
    ;;
  pin)
    if [[ " $* " == *" --remove "* ]]; then
      rm -f "$state/pinned"
    else
      touch "$state/pinned"
    fi
    ;;
  uninstall)
    rm -f "$state/installed"
    ;;
  list)
    if [ -f "$state/installed" ]; then
      echo "org.freedesktop.Platform.GL.aurora/aarch64/26.08"
    fi
    ;;
  info)
    echo "${STUB_FLATPAK_LOC:?}"
    ;;
  override)
    for a in "$@"; do
      case $a in
        --env=*)
          kv=${a#--env=}
          k=${kv%%=*}
          mkdir -p "$(dirname "$overrides")"
          if [ ! -f "$overrides" ]; then
            printf '[Environment]\n' > "$overrides"
          elif ! grep -qxF '[Environment]' "$overrides"; then
            printf '\n[Environment]\n' >> "$overrides"
          fi
          grep -v "^$k=" "$overrides" > "$overrides.tmp" || true
          mv "$overrides.tmp" "$overrides"
          printf '%s\n' "$kv" >> "$overrides"
          ;;
      esac
    done
    ;;
  *)
    echo "unexpected stub flatpak call: $*" >&2
    exit 1
    ;;
esac
STUB
chmod +x "$tmp_gl/bin/flatpak"

mkdir -p "$tmp_gl/state"
run_gl() {
  PATH="$tmp_gl/bin:$PATH" \
  STUB_FLATPAK_LOG="$tmp_gl/log" \
  STUB_FLATPAK_STATE="$tmp_gl/state" \
  STUB_FLATPAK_LOC="$tmp_gl/installed" \
  AURORA_FLATPAK_GL_REPO="$tmp_gl/repo" \
  AURORA_FLATPAK_GL_OVERRIDES="$tmp_gl/overrides/global" \
    "$PKG_DIR/aurora-flatpak-gl" "$@"
}

fail() { echo "FAIL: $*" >&2; exit 1; }

# 3a. Fresh enable installs, pins, and writes all 3 driver keys (asahi_icd layout),
#     without touching LD_LIBRARY_PATH so app finish-args LD_LIBRARY_PATH is preserved.
run_gl enable
[ -f "$tmp_gl/state/remote-enabled" ] || fail "3a: remote not enabled"
[ -f "$tmp_gl/state/installed" ] || fail "3a: ref not installed"
[ -f "$tmp_gl/state/pinned" ] || fail "3a: ref not pinned"
grep -qxF 'VK_DRIVER_FILES=/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/asahi_icd.aarch64.json:/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/lvp_icd.aarch64.json' "$tmp_gl/overrides/global" || fail "3a: missing VK_DRIVER_FILES"
grep -qxF 'LIBGL_DRIVERS_PATH=/usr/lib/aarch64-linux-gnu/GL/aurora/lib/dri:/usr/lib/aarch64-linux-gnu/GL/lib/dri' "$tmp_gl/overrides/global" || fail "3a: missing LIBGL_DRIVERS_PATH"
grep -qxF '__EGL_VENDOR_LIBRARY_FILENAMES=/usr/lib/aarch64-linux-gnu/GL/glvnd/egl_vendor.d/50_mesa.json' "$tmp_gl/overrides/global" || fail "3a: missing __EGL_VENDOR_LIBRARY_FILENAMES"
if grep -q '^LD_LIBRARY_PATH=' "$tmp_gl/overrides/global"; then
  fail "3a: unexpected global LD_LIBRARY_PATH override"
fi

# 3b. Re-enable with disabled remote re-enables via remote-modify --enable, and preserves
#     both admin custom env values and [Context] unset-environment=.
rm -f "$tmp_gl/state/remote-enabled"
touch "$tmp_gl/state/remote-disabled"
cat > "$tmp_gl/overrides/global" <<'EOF'
[Context]
unset-environment=VK_DRIVER_FILES;OTHER_VAR;

[Environment]
LIBGL_DRIVERS_PATH=/custom/dri
EOF
: > "$tmp_gl/log"
run_gl enable
[ -f "$tmp_gl/state/remote-enabled" ] || fail "3b: remote not re-enabled"
[ ! -f "$tmp_gl/state/remote-disabled" ] || fail "3b: remote still disabled"
grep -q 'remote-modify --system --enable' "$tmp_gl/log" || fail "3b: missing remote-modify --enable"
if grep -q '^VK_DRIVER_FILES=' "$tmp_gl/overrides/global"; then
  fail "3b: admin unset-environment=VK_DRIVER_FILES was overwritten"
fi
grep -qxF 'LIBGL_DRIVERS_PATH=/custom/dri' "$tmp_gl/overrides/global" || fail "3b: admin custom LIBGL_DRIVERS_PATH lost"
grep -qxF '__EGL_VENDOR_LIBRARY_FILENAMES=/usr/lib/aarch64-linux-gnu/GL/glvnd/egl_vendor.d/50_mesa.json' "$tmp_gl/overrides/global" || fail "3b: missing EGL override"

# 3c. Disable removes only managed lines, preserves custom/unset-environment, and deletes
#     even a disabled remote.
rm -f "$tmp_gl/state/remote-enabled"
touch "$tmp_gl/state/remote-disabled"
run_gl disable
[ ! -f "$tmp_gl/state/remote-disabled" ] || fail "3c: disabled remote not deleted"
[ ! -f "$tmp_gl/state/installed" ] || fail "3c: ref still installed"
[ ! -f "$tmp_gl/state/pinned" ] || fail "3c: ref still pinned"
grep -qxF 'LIBGL_DRIVERS_PATH=/custom/dri' "$tmp_gl/overrides/global" || fail "3c: admin custom LIBGL_DRIVERS_PATH removed"
grep -qxF 'unset-environment=VK_DRIVER_FILES;OTHER_VAR;' "$tmp_gl/overrides/global" || fail "3c: unset-environment removed"
if grep -q '^__EGL_VENDOR_LIBRARY_FILENAMES=' "$tmp_gl/overrides/global"; then
  fail "3c: managed EGL override not removed"
fi

# 3d. Disable removes the overrides file completely when only managed lines remain.
rm -f "$tmp_gl/overrides/global"
run_gl enable
[ -f "$tmp_gl/overrides/global" ] || fail "3d: overrides not created"
run_gl disable
[ ! -e "$tmp_gl/overrides/global" ] || fail "3d: empty overrides file not removed"

# 3e. Masked and unmasked aurora_icd layouts both emit aurora_icd:lvp (never the shadow mask).
printf '{"ICD":{"library_path":"/usr/lib/aarch64-linux-gnu/GL/aurora/lib/libvulkan_aurora.so"}}\n' \
  > "$tmp_gl/installed/files/vulkan/icd.d/aurora_icd.aarch64.json"
printf '{"comment":"Masked by org.freedesktop.Platform.GL.aurora"}\n' \
  > "$tmp_gl/installed/files/vulkan/icd.d/asahi_icd.aarch64.json"
run_gl enable
grep -qxF 'VK_DRIVER_FILES=/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/aurora_icd.aarch64.json:/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/lvp_icd.aarch64.json' "$tmp_gl/overrides/global" || fail "3e: masked layout emitted wrong VK_DRIVER_FILES"
run_gl disable

rm -f "$tmp_gl/installed/files/vulkan/icd.d/asahi_icd.aarch64.json"
run_gl enable
grep -qxF 'VK_DRIVER_FILES=/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/aurora_icd.aarch64.json:/usr/lib/aarch64-linux-gnu/GL/vulkan/icd.d/lvp_icd.aarch64.json' "$tmp_gl/overrides/global" || fail "3e: unmasked layout emitted wrong VK_DRIVER_FILES"
run_gl disable

echo "PASS: aurora-flatpak-gl shell lifecycle tests"
