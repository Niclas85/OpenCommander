#!/bin/sh
# Register this portable directory in the current user's application menu.
# Keep the directory in place after installation; rerun this script after moving it.
set -eu
task_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ ! -x "$task_root/opencommander" ]; then
    printf '%s\n' 'Run this script from the extracted portable package.' >&2
    exit 1
fi
python3 - "$task_root" <<'PY'
from pathlib import Path
import os, sys, re
from tempfile import NamedTemporaryFile
root = Path(sys.argv[1])
if any(ord(character) < 32 for character in str(root)):
    raise SystemExit('The package path must not contain control characters.')
data = Path(os.environ.get('XDG_DATA_HOME', ''))
if not data.is_absolute():
    data = Path.home() / '.local/share'
applications = data / 'applications'
applications.mkdir(parents=True, exist_ok=True)
# Desktop Entry Exec has its own escaping rules, independent of shell quoting.
def exec_quote(value):
    if re.fullmatch(r'[A-Za-z0-9_./-]+', value):
        return value
    return '"' + value.replace('\\', '\\\\\\\\').replace('"', '\\\\"').replace('`', '\\\\`').replace('$', '\\\\$').replace('%', '%%') + '"'
icon = root / '_internal/opencommander/assets/opencommander.png'
entry = '[Desktop Entry]\nType=Application\nName=OpenCommander\nComment=Two-pane file manager\n'
executable = str(root / 'opencommander')
# GIO checks the first Exec token before expanding Desktop Entry field codes.
# Use a literal launcher token when the binary path itself contains a percent.
command = ('/usr/bin/env -- ' if '%' in executable else '') + exec_quote(executable)
entry += 'Exec=' + command + ' %u\n'
entry += 'Icon=' + str(icon).replace('\\', '\\\\') + '\n'
entry += 'Terminal=false\nMimeType=inode/directory;\nCategories=System;FileManager;\n'
entry += 'StartupNotify=true\nStartupWMClass=OpenCommander\n'
path = applications / 'opencommander.desktop'
staged = None
try:
    with NamedTemporaryFile(mode='w', encoding='utf-8', dir=applications, prefix='.opencommander-', delete=False) as output:
        staged = Path(output.name)
        output.write(entry)
    os.replace(staged, path)
finally:
    if staged is not None:
        staged.unlink(missing_ok=True)
print('Desktop launcher:', path)
PY
