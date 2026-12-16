#!/usr/bin/python3
# SPDX-License-Identifier: MIT
"""Apply the host's Aurora driver defaults to user-installed Flatpaks at login."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile

GL = '/usr/lib/aarch64-linux-gnu/GL'
KEYS = ('LIBGL_DRIVERS_PATH', '__EGL_VENDOR_LIBRARY_FILENAMES', 'VK_DRIVER_FILES')


def environment(text):
    values = {}
    section = ''
    for line in text.splitlines():
        line = line.strip()
        if line.startswith('['):
            section = line.strip()
        key, sep, value = line.partition('=')
        key = key.strip()
        if sep and section == '[Environment]' and key in KEYS:
            values[key] = value
        if sep and section == '[Context]' and key == 'unset-environment':
            for unset in value.split(';'):
                values[unset] = None
    return values


def remove_owned(target, state):
    if state.is_symlink() or not state.is_file():
        return
    if target.is_file() and not target.is_symlink():
        owned = set(state.read_text().splitlines())
        text = target.read_text()
        lines = []
        section = ''
        for line in text.splitlines(keepends=True):
            if line.lstrip().startswith('['):
                section = line.strip()
            if section == '[Environment]' and line.rstrip('\n') in owned and line.partition('=')[0] in KEYS:
                continue
            lines.append(line)
        if ''.join(lines) != text:
            if not any(line.strip() and not line.startswith('[') for line in lines):
                target.unlink()
            else:
                with tempfile.NamedTemporaryFile(mode='w', dir=target.parent, delete=False) as new:
                    new.writelines(lines)
                os.replace(new.name, target)
    state.unlink()


def is_aurora_sentinel(defaults):
    for key in KEYS:
        value = defaults.get(key)
        if not value:
            continue
        paths = value.split(':')
        if any(
            p.startswith(GL + '/aurora/')
            or p in (
                GL + '/vulkan/icd.d/asahi_icd.aarch64.json',
                GL + '/vulkan/icd.d/aurora_icd.aarch64.json',
            )
            for p in paths
        ):
            return True
    return False


def sync(target, state, system):
    if state.is_symlink() or target.is_symlink() or target.parent.is_symlink():
        return
    remove_owned(target, state)
    if system is None or not system.is_file():
        return
    # Mirror only the three driver settings, never app permissions or unrelated
    # environment variables. Leave explicit user choices (including unsets) alone.
    defaults = environment(system.read_text())
    if not is_aurora_sentinel(defaults):
        return
    current = environment(target.read_text()) if target.exists() else {}
    lines = [f'{key}={defaults[key]}' for key in KEYS
             if key not in current and defaults.get(key) and
             all(path.startswith('/usr/lib/aarch64-linux-gnu/GL/')
                 for path in defaults[key].split(':'))]
    if not lines:
        return
    state.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    state.write_text(''.join(line + '\n' for line in lines))
    subprocess.run(['flatpak', 'override', '--user', *('--env=' + line for line in lines)], check=True)


if __name__ == '__main__':
    if os.geteuid() == 0 or sys.argv[1:] not in (['start'], ['stop']):
        sys.exit('run as the desktop user with start or stop')
    os.umask(0o077)
    data = Path(os.environ.get('XDG_DATA_HOME') or Path.home() / '.local/share')
    directory = Path(os.environ.get('FLATPAK_USER_DIR') or data / 'flatpak')
    enabled = 'aurora' in os.environ.get('FLATPAK_GL_DRIVERS', 'aurora').split(':')
    sync(directory / 'overrides/global', directory / '.aurora-gl-defaults',
         Path('/var/lib/flatpak/overrides/global') if enabled and sys.argv[1] == 'start' else None)
