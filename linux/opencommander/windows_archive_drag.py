"""Windows OLE export for archive entries that require exact nested names."""
import os
from pathlib import Path
import secrets
from struct import Struct, pack

import pythoncom
import pywintypes
from win32clipboard import RegisterClipboardFormat
import win32con
import winerror
from win32com import storagecon
from win32com.server.exception import COMException
from win32com.server.util import NewEnum, wrap
from win32com.shell import shell, shellcon

from .platform_support import native_path


_INTERNAL_FORMAT = 'OpenCommander Archive Drag'
INTERNAL_MIME = f'application/x-qt-windows-mime;value="{_INTERNAL_FORMAT}"'
# FILEDESCRIPTORW has MAX_PATH UTF-16 code units, including its terminator.
_DESCRIPTOR = Struct('<I32xI16xQII520s')
_FD_UNICODE = 0x80000000
_FILETIME_EPOCH = 116444736000000000


class ArchiveVirtualNameTooLong(ValueError):
    """A relative archive name does not fit in a Windows file descriptor."""


class ArchiveData:
    _com_interfaces_ = [pythoncom.IID_IDataObject]
    _public_methods_ = ['EnumFormatEtc', 'QueryGetData', 'GetData', 'SetData', 'GetDataHere',
                        'GetCanonicalFormatEtc', 'DAdvise', 'DUnadvise', 'EnumDAdvise']

    def __init__(self, rows):
        self.token = secrets.token_hex(16).encode('ascii')
        self.descriptor = RegisterClipboardFormat('FileGroupDescriptorW')
        self.contents = RegisterClipboardFormat('FileContents')
        preferred = RegisterClipboardFormat('Preferred DropEffect')
        internal = RegisterClipboardFormat(_INTERNAL_FORMAT)
        self.streams = {index: path for index, (path, _, size, _) in enumerate(rows) if size is not None}
        self.metadata = {self.descriptor: pack('<I', len(rows)) + b''.join(
            self.describe(name, size, modified) for _, name, size, modified in rows),
            preferred: pack('<I', shellcon.DROPEFFECT_COPY), internal: self.token}

    @staticmethod
    def describe(name, size, modified):
        flags = shellcon.FD_ATTRIBUTES | shellcon.FD_WRITESTIME | _FD_UNICODE
        if size is None:
            return _DESCRIPTOR.pack(flags, win32con.FILE_ATTRIBUTE_DIRECTORY, modified, 0, 0, name)
        return _DESCRIPTOR.pack(flags | shellcon.FD_FILESIZE, win32con.FILE_ATTRIBUTE_NORMAL, modified,
                                size >> 32, size & 0xffffffff, name)

    @classmethod
    def from_staging(cls, root):
        root = native_path(root)
        rows = []
        for current, dirs, files in os.walk(root, onerror=_raise_walk_error):
            directory = Path(current)
            for name, is_directory in [(n, True) for n in dirs] + [(n, False) for n in files]:
                path = directory / name
                encoded = str(path.relative_to(root)).encode('utf-16-le')
                if len(encoded) >= 520:
                    raise ArchiveVirtualNameTooLong(str(path.relative_to(root)))
                info = path.stat()
                modified = info.st_mtime_ns // 100 + _FILETIME_EPOCH
                rows.append((path, encoded, None if is_directory else info.st_size, modified))
        return cls(rows) if rows else None

    def EnumFormatEtc(self, direction):
        if direction != pythoncom.DATADIR_GET:
            raise COMException(scode=winerror.E_NOTIMPL)
        aspect = pythoncom.DVASPECT_CONTENT
        formats = [(kind, None, aspect, -1, pythoncom.TYMED_HGLOBAL) for kind in self.metadata]
        formats.extend((self.contents, None, aspect, index, pythoncom.TYMED_ISTREAM) for index in self.streams)
        return NewEnum(formats, iid=pythoncom.IID_IEnumFORMATETC)

    def QueryGetData(self, fmt):
        kind, _, aspect, index, medium = fmt
        if aspect != pythoncom.DVASPECT_CONTENT:
            raise COMException(scode=winerror.DV_E_DVASPECT)
        if kind == self.contents:
            if index not in self.streams:
                raise COMException(scode=winerror.DV_E_LINDEX)
            wanted = pythoncom.TYMED_ISTREAM
        elif kind in self.metadata:
            wanted = pythoncom.TYMED_HGLOBAL
        else:
            raise COMException(scode=winerror.DV_E_FORMATETC)
        if not medium & wanted:
            raise COMException(scode=winerror.DV_E_TYMED)

    def GetData(self, fmt):
        self.QueryGetData(fmt)
        kind, _, _, index, _ = fmt
        medium = pythoncom.STGMEDIUM()
        if kind == self.contents:
            stream = shell.SHCreateStreamOnFileEx(str(self.streams[index]),
                                                 storagecon.STGM_READ | storagecon.STGM_SHARE_DENY_NONE, 0, False)
            medium.set(pythoncom.TYMED_ISTREAM, stream)
        else:
            medium.set(pythoncom.TYMED_HGLOBAL, self.metadata[kind])
        return medium

    def SetData(self, fmt, medium, release):
        # OLE permits the receiver to return the performed drop effect.
        return None

    def GetDataHere(self, *args):
        raise COMException(scode=winerror.E_NOTIMPL)

    GetCanonicalFormatEtc = GetDataHere

    def DAdvise(self, *args):
        raise COMException(scode=winerror.OLE_E_ADVISENOTSUPPORTED)

    DUnadvise = EnumDAdvise = DAdvise

    def interface(self):
        return wrap(self, pythoncom.IID_IDataObject)

    def drag(self, closing):
        source = wrap(_DragSource(closing), pythoncom.IID_IDropSource)
        try:
            return pythoncom.DoDragDrop(self.interface(), source, shellcon.DROPEFFECT_COPY) == shellcon.DROPEFFECT_COPY
        except pywintypes.com_error as error:
            raise OSError(error.strerror) from error


def _raise_walk_error(error):
    raise error


class _DragSource:
    _com_interfaces_ = [pythoncom.IID_IDropSource]
    _public_methods_ = ['QueryContinueDrag', 'GiveFeedback']

    def __init__(self, closing):
        self.closing = closing

    def QueryContinueDrag(self, escape, keys):
        if escape or self.closing():
            return winerror.DRAGDROP_S_CANCEL
        if not keys & win32con.MK_LBUTTON:
            return winerror.DRAGDROP_S_DROP
        return winerror.S_OK

    def GiveFeedback(self, effect):
        return winerror.DRAGDROP_S_USEDEFAULTCURSORS
