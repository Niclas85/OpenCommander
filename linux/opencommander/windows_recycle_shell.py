"""Windows Shell operations. Import only inside a dedicated STA worker."""
import os
from pathlib import Path
import time

import pythoncom
from win32com.client.dynamic import Dispatch
from win32com.server.exception import COMException
from win32com.server.policy import DesignatedWrapPolicy
from win32com.shell import shell, shellcon

from .operations import SafetyError, UndoConflict

FOFX_RECYCLEONDELETE = 0x00080000
FOFX_EARLYFAILURE = 0x00100000
TSF_DELETE_RECYCLE_IF_POSSIBLE = 0x80


class Receipt(DesignatedWrapPolicy):
    _com_interfaces_ = [shell.IID_IFileOperationProgressSink]
    _public_methods_ = ('StartOperations FinishOperations PreRenameItem PostRenameItem PreMoveItem '
                        'PostMoveItem PreCopyItem PostCopyItem PreDeleteItem PostDeleteItem PreNewItem '
                        'PostNewItem UpdateProgress ResetTimer PauseTimer ResumeTimer').split()

    def __init__(self):
        self._wrap_(self)
        self.target = None

    def noop(self, *args):
        pass

    StartOperations = FinishOperations = PreRenameItem = PostRenameItem = noop
    PreMoveItem = PostMoveItem = PreCopyItem = PostCopyItem = noop
    PreNewItem = PostNewItem = UpdateProgress = ResetTimer = PauseTimer = ResumeTimer = noop

    def PreDeleteItem(self, flags, item):
        if not flags & TSF_DELETE_RECYCLE_IF_POSSIBLE:
            raise COMException(scode=-2147467260)  # E_ABORT

    def PostDeleteItem(self, flags, item, result, created):
        if result >= 0 and created:
            self.target = created.GetDisplayName(shellcon.SIGDN_FILESYSPATH)


def shell_item(path):
    return shell.SHCreateItemFromParsingName(str(path), None, shell.IID_IShellItem)


def bin_item(path):
    pidl = shell.SHGetSpecialFolderLocation(0, shellcon.CSIDL_BITBUCKET)
    folder = shell.SHGetDesktopFolder().BindToObject(pidl, None, shell.IID_IShellFolder)
    for child in folder.EnumObjects(0, shellcon.SHCONTF_FOLDERS | shellcon.SHCONTF_NONFOLDERS):
        item = shell.SHCreateItemFromIDList(pidl + child, shell.IID_IShellItem)
        try:
            if Path(item.GetDisplayName(shellcon.SIGDN_FILESYSPATH)) == path:
                return item
        except pythoncom.com_error:
            continue
    raise SafetyError('Papierkorbeintrag fehlt / Recycle Bin item unavailable')


def execute(path, mode, source=None):
    pythoncom.CoInitializeEx(pythoncom.COINIT_APARTMENTTHREADED)
    try:
        if mode == 'restore':
            if os.path.lexists(source) or not source.parent.is_dir():
                raise UndoConflict('source_exists', source, 'Ziel belegt oder nicht verfügbar / Target unavailable')
            folder = Dispatch('Shell.Application').NameSpace(10)
            for item in folder.Items():
                if Path(item.Path) == path:
                    item.InvokeVerb('undelete')
                    break
            else:
                raise SafetyError('Papierkorbeintrag fehlt / Recycle Bin item unavailable')
            for _ in range(100):
                if not os.path.lexists(path) and os.path.lexists(source):
                    return
                time.sleep(.05)
            raise SafetyError('Wiederherstellung in Windows prüfen / Check restore in Windows')
        op = pythoncom.CoCreateInstance(shell.CLSID_FileOperation, None, pythoncom.CLSCTX_INPROC_SERVER,
                                       shell.IID_IFileOperation)
        flags = shellcon.FOF_SILENT | shellcon.FOF_NOERRORUI | FOFX_EARLYFAILURE
        if mode == 'recycle':
            receipt = Receipt()
            sink = pythoncom.WrapObject(receipt, shell.IID_IFileOperationProgressSink)
            op.SetOperationFlags(flags | FOFX_RECYCLEONDELETE | shellcon.FOF_WANTNUKEWARNING)
            op.DeleteItem(shell_item(path), sink)
        else:
            op.SetOperationFlags(flags)
            if mode == 'purge':
                op.SetOperationFlags(flags | shellcon.FOF_NOCONFIRMATION)
                op.DeleteItem(bin_item(path), None)
            else:
                raise ValueError(mode)
        op.PerformOperations()
        if op.GetAnyOperationsAborted() or os.path.lexists(path):
            raise SafetyError(f'Windows hat den Vorgang abgebrochen / Windows cancelled the operation: {path}')
        if mode == 'recycle':
            if not receipt.target:
                raise SafetyError('Windows-Papierkorb prüfen / Check Windows Recycle Bin')
            return Path(receipt.target)
    finally:
        pythoncom.CoUninitialize()
