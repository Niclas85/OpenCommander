"""Portable names for new local copies. The source namespace stays unchanged."""
import hashlib
from pathlib import PureWindowsPath
import os
import unicodedata

from .platform_support import component_units, validate_component


def encode(name):
    end = len(name.rstrip('. '))
    reserved = PureWindowsPath(name).is_reserved() or name.startswith('._')
    out = []
    for index, ch in enumerate(name):
        if (index >= end or (index == 0 and reserved) or ch in '<>:"/\\|?*%' or ord(ch) < 32
                or 0xdc80 <= ord(ch) <= 0xdcff):
            out.extend(f'%{byte:02X}' for byte in os.fsencode(ch))
        else:
            out.append(ch)
    return ''.join(out)


def portable_names(names):
    """Use the same names throughout a resumed transfer, including case-insensitive collisions."""
    changed, used = {}, set()
    for name in names:
        value = encode(name)
        candidate = value
        number = 0
        while True:
            key = unicodedata.normalize('NFC', candidate).casefold()
            if key not in used and component_units(candidate, utf16=True) <= 255 and len(os.fsencode(candidate)) <= 255:
                break
            number += 1
            suffix = '~' + hashlib.sha256(os.fsencode(name)).hexdigest()[:12] + f'-{number}'
            prefix = value[:255 - len(suffix)]
            while len(os.fsencode(prefix + suffix)) > 255:
                prefix = prefix[:-1]
            candidate = prefix + suffix
        validate_component(candidate, budget=(255, True))
        used.add(key)
        if candidate != name:
            changed[name] = candidate
    return changed
