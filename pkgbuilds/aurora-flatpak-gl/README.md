# aurora-flatpak-gl

Builds and installs the `aarch64` Flatpak GL extension
`org.freedesktop.Platform.GL.aurora//26.08` from the exact `omacom/mesa` commit
shipped by `pkgbuilds/mesa-aurora` (enforced by `tests/aurora-flatpak-gl-lockstep.sh`),
giving Flatpak apps hardware OpenGL/EGL and Vulkan (Borealis/Honeykrisp)
acceleration on Apple Silicon running `linux-aurora` 7.3.

## How activation works

- `aurora-flatpak-gl.install` runs `/usr/lib/aurora-flatpak-gl/aurora-flatpak-gl enable`,
  which registers a local read-only OSTree remote (`aurora-gl` at
  `file:///usr/share/aurora-flatpak-gl/repo`), installs
  `runtime/org.freedesktop.Platform.GL.aurora/aarch64/26.08` into the system
  Flatpak installation, pins it so `flatpak uninstall --unused` keeps it, and
  writes the three system-wide driver environment overrides (`VK_DRIVER_FILES`,
  `__EGL_VENDOR_LIBRARY_FILENAMES`, `LIBGL_DRIVERS_PATH`) while preserving any
  administrator-customized override keys. `LD_LIBRARY_PATH` is intentionally
  not set globally so apps' own `finish-args` `LD_LIBRARY_PATH` entries are
  preserved (`GL.aurora`'s `priority=10` places its Mesa libraries ahead of
  `GL.default` in `ld.so.cache` via `add-ld-path`; a Mesa-only symlink
  directory at `/usr/lib/aarch64-linux-gnu/GL/aurora/lib/mesa` remains
  available for per-app overrides if an app bundles its own Mesa in `/app/lib`).
- `/usr/lib/environment.d/60-aurora-flatpak-gl.conf` and
  `/etc/profile.d/aurora-flatpak-gl.sh` default `FLATPAK_GL_DRIVERS` to
  `aurora:default:host` so Flatpak mounts `GL.aurora` (priority 10) ahead of
  Flathub's `GL.default`.
- `aurora-flatpak-gl-user.service` runs `user-gl.py` in user sessions to mirror
  those three driver defaults into per-user Flatpak overrides (leaving explicit
  user choices untouched) and removes them cleanly on stop.

## Build-environment note

`build()` runs `flatpak-builder`, which invokes `bwrap` (bubblewrap) to create
unprivileged user/mount namespaces. A default unprivileged Docker container
(`bin/build`'s standard `docker run --rm`) blocks `unshare(CLONE_NEWUSER)`
(`bwrap: Creating new namespace failed: Operation not permitted`), so building
this recipe requires either a native `aarch64` host or a builder container with
user-namespace creation permitted (`--security-opt seccomp=unconfined
--security-opt apparmor=unconfined` or `--privileged`).
