"""Explicit, per-user shell integration; never changes system-wide registry keys."""
import os
from pathlib import Path
import subprocess
import sys


def register():
    import winreg
    command = [sys.executable]
    if not getattr(sys, 'frozen', False):
        command.append(str(Path(__file__).resolve().parents[2] / 'windows/launcher.py'))
    # %1 must remain quoted even for paths with spaces and shell metacharacters.
    value = subprocess.list2cmdline(command) + ' "%1"'
    for kind in ('Directory', 'Drive'):
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf'Software\Classes\{kind}\shell\OpenCommander') as key:
            winreg.SetValueEx(key, '', 0, winreg.REG_SZ, 'OpenCommander')
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf'Software\Classes\{kind}\shell\OpenCommander\command') as key:
            winreg.SetValueEx(key, '', 0, winreg.REG_SZ, value)
    return value


def association_string(field, kind):
    from ctypes import POINTER, WinDLL, byref, create_unicode_buffer
    from ctypes.wintypes import DWORD, LONG, LPCWSTR, LPWSTR

    query = WinDLL('shlwapi').AssocQueryStringW
    query.argtypes = (DWORD, DWORD, LPCWSTR, LPCWSTR, LPWSTR, POINTER(DWORD))
    query.restype = LONG
    length = DWORD()
    query(0, field, kind, None, None, byref(length))
    if not 0 < length.value <= 32768:
        return None
    value = create_unicode_buffer(length.value)
    if query(0, field, kind, None, value, byref(length)) == 0:
        return value.value or None


def folder_command_matches(expected):
    import win32api

    if association_string(18, 'Directory'):  # ASSOCSTR_DELEGATEEXECUTE
        return False
    effective = association_string(1, 'Directory')  # ASSOCSTR_COMMAND, default verb
    if not effective:
        return False
    target = win32api.CommandLineToArgv(effective)
    requested = win32api.CommandLineToArgv(expected)
    return (target[1:] == requested[1:]
            and (os.path.normcase(target[0]) == os.path.normcase(requested[0])
                 or (Path(target[0]).is_file() and os.path.samefile(target[0], requested[0]))))


def notify_folder_association():
    from ctypes import WinDLL, c_void_p
    from ctypes.wintypes import LONG, UINT

    notify = WinDLL('shell32').SHChangeNotify
    notify.argtypes = (LONG, UINT, c_void_p, c_void_p)
    notify.restype = None
    notify(0x08000000, 0, None, None)  # SHCNE_ASSOCCHANGED, SHCNF_IDLIST


def ask_default(window):
    from PySide6.QtWidgets import QMessageBox
    import winreg
    settings = window.settings
    if settings.value('windows_default_prompted', False, type=bool):
        return
    de = window.language == 'de'
    prompt = QMessageBox(QMessageBox.Question, 'OpenCommander',
        'Ordner standardmäßig mit OpenCommander öffnen? Die Änderung gilt nur für dein Windows-Benutzerkonto. Rückgängig mit uninstall-local.ps1 im Anwendungspaket.' if de else
        'Open folders with OpenCommander by default? This applies only to your Windows account. Revert using uninstall-local.ps1 in the application package.',
        QMessageBox.Yes | QMessageBox.No, window)
    prompt.button(QMessageBox.Yes).setText('&Ja' if de else '&Yes')
    prompt.button(QMessageBox.No).setText('&Nein' if de else '&No')
    prompt.setDefaultButton(QMessageBox.No)
    prompt.setEscapeButton(QMessageBox.No)
    if prompt.exec() == QMessageBox.Yes:
        try:
            expected = register()
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, r'Software\Classes\Directory\shell') as key:
                try:
                    previous, previous_type = winreg.QueryValueEx(key, '')
                except FileNotFoundError:
                    previous, previous_type = None, winreg.REG_SZ
                if previous != 'OpenCommander':
                    with winreg.CreateKey(winreg.HKEY_CURRENT_USER, r'Software\OpenCommander') as backup:
                        if previous is None:
                            try:
                                winreg.DeleteValue(backup, 'PreviousDirectoryVerb')
                            except FileNotFoundError:
                                pass
                        else:
                            winreg.SetValueEx(backup, 'PreviousDirectoryVerb', 0, previous_type, previous)
                winreg.SetValueEx(key, '', 0, winreg.REG_SZ, 'OpenCommander')
                confirmed = False
                try:
                    notify_folder_association()
                    confirmed = folder_command_matches(expected)
                finally:
                    if not confirmed and previous != 'OpenCommander' and winreg.QueryValueEx(key, '')[0] == 'OpenCommander':
                        if previous is None:
                            winreg.DeleteValue(key, '')
                        else:
                            winreg.SetValueEx(key, '', 0, previous_type, previous)
                        notify_folder_association()
            if not confirmed:
                QMessageBox.warning(window, 'OpenCommander',
                    'Windows hat OpenCommander nicht als Standard für Ordner bestätigt. Prüfe die Ordnerzuordnung und versuche es erneut.'
                    if de else
                    'Windows did not confirm OpenCommander as the default for folders. Check the folder association and try again.')
                return
        except OSError as error:
            QMessageBox.warning(window, 'OpenCommander', str(error))
            return
        window.status.setText('Windows hat OpenCommander als Standard für Ordner bestätigt.' if de else
                              'Windows confirmed OpenCommander as the default for folders.')
    settings.setValue('windows_default_prompted', True)
    settings.sync()
