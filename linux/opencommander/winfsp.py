"""Detect the WinFsp user-mode runtime without installing or starting a driver."""
import os
import platform
from pathlib import Path

DOWNLOAD = 'https://winfsp.dev/rel/'


class WinFspUnavailable(RuntimeError):
    def __init__(self, *, unreadable=False, incomplete=False):
        self.unreadable = unreadable
        self.incomplete = incomplete
        if unreadable:
            message = ('WinFsp-Registrierung konnte nicht gelesen werden. / Could not read the WinFsp registration.')
        elif incomplete:
            message = ('Die WinFsp-Installation ist unvollständig. Installiere WinFsp erneut. / '
                       'The WinFsp installation is incomplete. Reinstall WinFsp.')
        else:
            message = ('WinFsp fehlt für das Einbinden als Laufwerk. / Install WinFsp to mount a drive.')
        super().__init__(message)


def runtime():
    """Return a compatible runtime from either registry view or the default install."""
    import winreg

    machine = platform.machine().lower()
    dlls = {'arm64': ('winfsp-a64.dll', 'winfsp-x64.dll'),
            'aarch64': ('winfsp-a64.dll', 'winfsp-x64.dll'),
            'amd64': ('winfsp-x64.dll',), 'x86_64': ('winfsp-x64.dll',),
            'x86': ('winfsp-x86.dll',)}.get(machine, ('winfsp-x64.dll',))
    registered = unreadable = False
    candidates = []
    for view in (winreg.KEY_WOW64_32KEY, winreg.KEY_WOW64_64KEY):
        try:
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r'SOFTWARE\WinFsp', 0, winreg.KEY_READ | view) as key:
                registered = True
                directory, _ = winreg.QueryValueEx(key, 'InstallDir')
                if isinstance(directory, str):
                    path = Path(os.path.expandvars(directory))
                    if path.is_absolute() and not path.drive.startswith('\\\\'):
                        candidates.append(path)
        except FileNotFoundError:
            continue
        except OSError:
            unreadable = True

    # MSIX may show a different HKLM\Software view. Keep the lookup local and
    # check the actual DLL in the standard installation before reporting missing.
    for name in ('ProgramFiles(x86)', 'ProgramW6432', 'ProgramFiles'):
        directory = os.environ.get(name)
        if directory:
            candidates.append(Path(directory) / 'WinFsp')
    for directory in dict.fromkeys(candidates):
        for dll in dlls:
            binary = directory / 'bin' / dll
            try:
                if binary.is_file():
                    return binary
            except OSError:
                unreadable = True
    raise WinFspUnavailable(unreadable=unreadable, incomplete=registered)
