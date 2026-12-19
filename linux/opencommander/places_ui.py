"""Local shortcut presentation and ordering; dragging never transfers files."""
import json
import os
import re
from functools import lru_cache
from pathlib import Path

from PySide6.QtCore import Qt, QMimeData, QSize, QTimer
from PySide6.QtGui import QDrag, QIcon, QPainter, QColor, QPen
from PySide6.QtWidgets import QApplication, QPushButton, QStyle


PLACE_MIME = 'application/x-opencommander-place'


def load_order(value):
    try:
        rows = json.loads(value)
    except (ValueError, TypeError):
        return []
    return list(dict.fromkeys(row for row in rows if isinstance(row, str))) if isinstance(rows, list) else []


def ordered_places(rows, order):
    rank = {key: index for index, key in enumerate(order)}
    return sorted(rows, key=lambda row: rank.get(row['key'], len(rank)))


def provider_icon(kind):
    if kind == 'webdav':
        return QApplication.style().standardIcon(QStyle.SP_DriveNetIcon)
    # Bundled vector artwork works without a desktop icon theme or network access.
    kind = {'ftps': 'ftp'}.get(kind, kind)
    if kind not in {'onedrive', 'drive', 'dropbox', 'iclouddrive', 'pcloud', 'ftp', 'sftp'}:
        return QIcon()
    path = Path(__file__).parent / 'assets' / 'providers' / (str(kind) + '.svg')
    return QIcon(str(path)) if path.is_file() else QIcon()



@lru_cache(maxsize=1)
def _windows_portable_icon():
    import ctypes
    from ctypes import wintypes
    from PySide6.QtGui import QImage, QPixmap

    class StockIconInfo(ctypes.Structure):
        _fields_ = [('cbSize', wintypes.DWORD), ('hIcon', wintypes.HICON),
                    ('iSysImageIndex', ctypes.c_int), ('iIcon', ctypes.c_int),
                    ('szPath', wintypes.WCHAR * wintypes.MAX_PATH)]

    icon = StockIconInfo(cbSize=ctypes.sizeof(StockIconInfo))
    get_icon = ctypes.windll.shell32.SHGetStockIconInfo
    get_icon.argtypes = [ctypes.c_int, wintypes.UINT, ctypes.POINTER(StockIconInfo)]
    get_icon.restype = ctypes.c_long
    # SIID_DEVICECELLPHONE, SHGSI_ICON
    if get_icon(99, 0x100, ctypes.byref(icon)) != 0 or not icon.hIcon:
        return QIcon.fromTheme(QIcon.ThemeIcon.Phone)
    try:
        return QIcon(QPixmap.fromImage(QImage.fromHICON(icon.hIcon)))
    finally:
        destroy_icon = ctypes.windll.user32.DestroyIcon
        destroy_icon.argtypes = [wintypes.HICON]
        destroy_icon.restype = wintypes.BOOL
        destroy_icon(icon.hIcon)


def drive_icon(style, kind):
    if os.name == 'nt' and kind == 'USB':
        removable = QIcon(str(Path(__file__).parent / 'assets' / 'usb-drive.svg'))
        if not removable.isNull():
            return removable
    if os.name == 'nt' and kind == 'MTP':
        portable = _windows_portable_icon()
        if not portable.isNull():
            return portable
    icon = {'DVD': QStyle.SP_DriveCDIcon, 'Network': QStyle.SP_DriveNetIcon}.get(kind, QStyle.SP_DriveHDIcon)
    return style.standardIcon(icon)


def local_provider_kind(path):
    name = Path(path).name.casefold()
    return next((kind for prefix, kind in [('onedrive', 'onedrive'), ('dropbox', 'dropbox'),
        ('google drive', 'drive'), ('icloud', 'iclouddrive'), ('pcloud', 'pcloud')]
        if name == prefix or name.startswith(prefix + ' ') or name.startswith(prefix + '-')), None)


def external_place_name(profile, language):
    name = profile['name']
    if not re.fullmatch(r'oc_[0-9a-f]{32}', name):
        return name
    provider = {'onedrive': 'OneDrive', 'drive': 'Google Drive', 'dropbox': 'Dropbox',
                'iclouddrive': 'iCloud Drive', 'pcloud': 'pCloud'}.get(profile.get('kind'), 'Cloud')
    suffix = 'extern' if language == 'de' else 'external'
    return f'{provider} ({suffix}, {name[-6:]})'


class PlaceButton(QPushButton):
    def __init__(self, main, title, key):
        super().__init__(title.replace('&', '&&'), main)
        self.setAccessibleName(title)
        self.main = main
        self.place_key = key
        self.press_position = None
        self.dragged = False
        self.drop_before = None
        self.setAcceptDrops(True)
        self.setIconSize(QSize(24, 24))

    def mousePressEvent(self, event):
        self.press_position = event.position().toPoint() if event.button() == Qt.LeftButton else None
        self.dragged = False
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event):
        if (event.buttons() & Qt.LeftButton and self.press_position is not None and
                (event.position().toPoint() - self.press_position).manhattanLength() >= QApplication.startDragDistance()):
            hotspot = self.press_position
            self.press_position = None
            self.dragged = True
            self.setDown(False)
            mime = QMimeData()
            mime.setData(PLACE_MIME, self.place_key.encode())
            drag = QDrag(self)
            drag.setMimeData(mime)
            drag.setPixmap(self.grab())
            drag.setHotSpot(hotspot)
            self.main.place_drag_active = True
            try:
                drag.exec(Qt.MoveAction)
            finally:
                drag.deleteLater()
                self.main.place_drag_active = False
                if getattr(self.main, 'places_update_pending', False):
                    self.main.places_update_pending = False
                    QTimer.singleShot(0, self.main.update_places)
            return
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event):
        self.press_position = None
        if self.dragged:
            self.setDown(False)
            event.accept()
            return
        super().mouseReleaseEvent(event)

    def accepts(self, event):
        source = event.source()
        return (isinstance(source, PlaceButton) and source.main is self.main and source is not self and
                event.mimeData().hasFormat(PLACE_MIME) and
                bytes(event.mimeData().data(PLACE_MIME)) == source.place_key.encode())

    def dragEnterEvent(self, event):
        self.dragMoveEvent(event)

    def dragMoveEvent(self, event):
        if self.accepts(event):
            self.drop_before = event.position().x() < self.width() / 2
            event.setDropAction(Qt.MoveAction)
            event.accept()
        else:
            self.drop_before = None
            event.ignore()
        self.update()

    def dragLeaveEvent(self, event):
        self.drop_before = None
        self.update()
        event.accept()

    def dropEvent(self, event):
        if self.accepts(event):
            self.main.reorder_place(event.source().place_key, self.place_key,
                                    event.position().x() < self.width() / 2)
            event.setDropAction(Qt.MoveAction)
            event.accept()
        else:
            event.ignore()
        self.drop_before = None
        self.update()

    def paintEvent(self, event):
        super().paintEvent(event)
        if self.drop_before is not None:
            painter = QPainter(self)
            painter.setPen(QPen(QColor('#4389ed'), 3))
            x = 2 if self.drop_before else self.width() - 3
            painter.drawLine(x, 4, x, self.height() - 4)
