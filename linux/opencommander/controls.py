import os

from PySide6.QtCore import QObject, Signal, QSize, Qt, QTimer
from PySide6.QtGui import QPainter, QColor, QPalette
from PySide6.QtWidgets import (QWidget, QHBoxLayout, QVBoxLayout, QLabel, QCheckBox,
    QScrollArea, QLineEdit, QStyle, QStyleOptionFrame, QStylePainter)


def fit_to_work_area(widget):
    """Keep the window frame inside the work area of its current screen."""
    if widget.isMaximized() or widget.isFullScreen() or widget.windowHandle() is None:
        return
    area = widget.screen().availableGeometry()
    margins = widget.windowHandle().frameMargins()
    width = min(widget.width(), area.width() - margins.left() - margins.right())
    height = min(widget.height(), area.height() - margins.top() - margins.bottom())
    widget.resize(width, height)
    frame = widget.frameGeometry()
    widget.move(max(area.left(), min(frame.left(), area.right() + 1 - frame.width())),
                max(area.top(), min(frame.top(), area.bottom() + 1 - frame.height())))


class _DialogWorkArea(QObject):
    def __init__(self, dialog):
        super().__init__(dialog)
        self.dialog = dialog
        self.handle = None
        self.screen_connection = None
        self.area_connection = None

    def watch_window(self):
        handle = self.dialog.windowHandle()
        if handle is self.handle:
            return
        if self.screen_connection is not None:
            QObject.disconnect(self.screen_connection)
            self.screen_connection = None
        self.handle = handle
        if handle is not None:
            self.screen_connection = handle.screenChanged.connect(self.watch_screen)
        self.watch_screen(handle.screen() if handle is not None else None)

    def watch_screen(self, screen):
        if self.area_connection is not None:
            QObject.disconnect(self.area_connection)
            self.area_connection = None
        if screen is not None:
            self.area_connection = screen.availableGeometryChanged.connect(self.area_changed)
            self.area_changed()

    def area_changed(self):
        QTimer.singleShot(0, self, self.fit_visible_dialog)

    def fit_visible_dialog(self):
        if self.dialog.isVisible() and not self.dialog.isMinimized():
            fit_to_work_area(self.dialog)


def fit_dialog_to_work_area(dialog):
    if os.name == 'nt':
        watch = getattr(dialog, '_work_area_watch', None)
        if watch is None:
            watch = dialog._work_area_watch = _DialogWorkArea(dialog)
        watch.watch_window()
    fit_to_work_area(dialog)


def scrollable_dialog_layout(dialog):
    outer = QVBoxLayout(dialog)
    outer.setContentsMargins(0, 0, 0, 0)
    scroll = QScrollArea()
    scroll.setWidgetResizable(True)
    content = QWidget()
    content.setObjectName('scrollableDialogContent')
    layout = QVBoxLayout(content)
    scroll.setWidget(content)
    outer.addWidget(scroll)
    return layout


class ElidedLabel(QLabel):
    """Keep full accessible text while painting a single elided line."""
    elide_mode = Qt.ElideMiddle

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setFont(self.font())
        painter.setPen(self.palette().color(self.foregroundRole()))
        text = self.fontMetrics().elidedText(self.text(), self.elide_mode, self.contentsRect().width())
        painter.drawText(self.contentsRect(), Qt.AlignLeft | Qt.AlignVCenter, text)


class PathEdit(QLineEdit):
    """Keep the full editable path while shortening its unfocused display."""

    def paintEvent(self, event):
        if self.hasFocus() or self.hasSelectedText():
            super().paintEvent(event)
            return

        option = QStyleOptionFrame()
        self.initStyleOption(option)
        bounds = self.style().subElementRect(QStyle.SE_LineEditContents, option, self)
        bounds = bounds.marginsRemoved(self.textMargins()).adjusted(2, 0, -2, 0)
        path = self.text()
        metrics = self.fontMetrics()
        if metrics.horizontalAdvance(path) <= bounds.width():
            super().paintEvent(event)
            return

        # Reserve space for the destination component before shortening its parents.
        separator = max(path.rfind('\\'), path.rfind('/'))
        visible = metrics.elidedText(path, Qt.ElideMiddle, bounds.width())
        if 0 < separator < len(path) - 1:
            destination = path[separator:]
            remaining = bounds.width() - metrics.horizontalAdvance(destination)
            prefix = metrics.elidedText(path[:separator], Qt.ElideRight, max(0, remaining))
            root = path[:2] if path[1:2] == ':' or path.startswith('\\\\') else path[:1]
            if prefix.startswith(root):
                visible = prefix + destination

        painter = QStylePainter(self)
        painter.drawPrimitive(QStyle.PE_PanelLineEdit, option)
        painter.setClipRect(bounds)
        painter.setPen(option.palette.color(QPalette.Text))
        painter.drawText(bounds, Qt.AlignLeft | Qt.AlignVCenter, visible)


class Switch(QCheckBox):
    def sizeHint(self):
        return QSize(52, 28)

    def hitButton(self, position):
        return self.rect().contains(position)

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(Qt.NoPen)
        painter.setBrush(QColor('#238465' if self.isChecked() else '#326ab2'))
        painter.drawRoundedRect(2, 2, 48, 24, 12, 12)
        painter.setBrush(QColor('#ffffff'))
        painter.drawEllipse(28 if self.isChecked() else 6, 6, 16, 16)
        if self.hasFocus():
            painter.setPen(QColor('#e3b65d'))
            painter.setBrush(Qt.NoBrush)
            painter.drawRoundedRect(1, 1, 50, 26, 13, 13)


class ModeToggle(QWidget):
    changed = Signal()

    def __init__(self, parent=None):
        super().__init__(parent)
        row = QHBoxLayout(self)
        row.setContentsMargins(0, 0, 0, 0)
        self.copy_label, self.move_label = QLabel(), QLabel()
        self.switch = Switch()
        self.switch.setFixedSize(52, 28)
        self.switch.setObjectName('modeSwitch')
        self.switch.toggled.connect(self.changed)
        for widget in (self.copy_label, self.switch, self.move_label):
            row.addWidget(widget)

    def set_labels(self, copy, move):
        self.copy_label.setText(copy)
        self.move_label.setText(move)
        self.switch.setAccessibleName(copy + ' / ' + move)

    def currentData(self):
        return 'move' if self.switch.isChecked() else 'copy'

    def setCurrentIndex(self, index):
        self.switch.setChecked(index == 1)
