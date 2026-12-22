from html import escape

from PySide6.QtCore import QRect, Signal, QSize, Qt
from PySide6.QtGui import QPainter, QColor, QPalette
from PySide6.QtWidgets import (QWidget, QHBoxLayout, QLayout, QLabel, QCheckBox, QLineEdit,
                               QStyle, QStyleOptionFrame, QStylePainter)


def desktop_window_size(screen, width, height):
    available = screen.availableGeometry()
    return QSize(min(width, available.width() - 24), min(height, available.height() - 42))


def size_desktop_dialog(dialog, width, height):
    dialog.resize(desktop_window_size(dialog.parentWidget().screen(), width, height))


def connection_path_label(path, connection):
    if connection is None:
        return None
    profile, root = connection
    if not path.is_relative_to(root):
        return None
    relative = path.relative_to(root).as_posix()
    return profile['name'] + ':/' + (relative if relative != '.' else '')


class ActionRow(QLayout):
    """Keep full action labels and wrap them on narrow desktop windows."""

    def __init__(self, *, align_right=False):
        super().__init__()
        self.items = []
        self.align_right = align_right
        self.setContentsMargins(0, 0, 0, 0)
        self.setSpacing(6)

    def addItem(self, item):
        self.items.append(item)

    def count(self):
        return len(self.items)

    def itemAt(self, index):
        return self.items[index] if 0 <= index < len(self.items) else None

    def takeAt(self, index):
        return self.items.pop(index) if 0 <= index < len(self.items) else None

    def minimumSize(self):
        result = QSize(0, 0)
        for item in self.items:
            if not item.isEmpty():
                result = result.expandedTo(item.minimumSize())
        return result

    def sizeHint(self):
        sizes = [item.sizeHint() for item in self.items if not item.isEmpty()]
        return QSize(sum(size.width() for size in sizes) + self.spacing() * max(0, len(sizes) - 1),
                     max((size.height() for size in sizes), default=0))

    def hasHeightForWidth(self):
        return True

    def heightForWidth(self, width):
        return self.arrange(QRect(0, 0, width, 0), measure=True)

    def setGeometry(self, rect):
        super().setGeometry(rect)
        self.arrange(rect)

    def arrange(self, rect, measure=False):
        spacing = self.spacing()
        parent = self.parentWidget()
        rtl = bool(parent and parent.layoutDirection() == Qt.RightToLeft)
        rows = [[]]
        used = 0
        for item in self.items:
            if item.isEmpty():
                continue
            size = item.sizeHint()
            width = min(rect.width(), size.width())
            if rows[-1] and used + spacing + width > rect.width():
                rows.append([])
                used = 0
            used += (spacing if rows[-1] else 0) + width
            rows[-1].append((item, width, size.height()))
        y = rect.y()
        for row in rows:
            if not row:
                break
            height = max(entry[2] for entry in row)
            x = rect.x()
            span = sum(entry[1] for entry in row) + spacing * (len(row) - 1)
            if self.align_right != rtl:
                x += rect.width() - span
            if rtl:
                x += span
            if not measure:
                for item, width, item_height in row:
                    if rtl:
                        x -= width
                    item.setGeometry(QRect(x, y + (height - item_height) // 2, width, item_height))
                    x += -spacing if rtl else width + spacing
            y += height + spacing
        return max(0, y - rect.y() - spacing)


class OptionalMessage(QLabel):
    def __init__(self):
        super().__init__()
        self.setTextFormat(Qt.PlainText)
        self.setWordWrap(True)
        self.hide()

    def setText(self, text):
        super().setText(text)
        self.setVisible(bool(text))

    def clear(self):
        self.setText('')


class LocationEdit(QLineEdit):
    def __init__(self):
        super().__init__()
        self.confirmed_path = ''
        self.location_label = ''

    def set_path(self, path):
        self.confirmed_path = path
        self.setText(path)

    def set_location_label(self, label):
        label = label or self.confirmed_path
        if label == self.location_label:
            return
        self.location_label = label
        self.setToolTip(f'<p>{escape(label)}</p>')
        self.setAccessibleDescription(label)
        self.update()

    def displayed_location(self, width):
        text = self.location_label if self.text() == self.confirmed_path else self.text()
        return self.fontMetrics().elidedText(text, Qt.ElideMiddle, max(0, width))

    def paintEvent(self, event):
        if self.hasFocus():
            super().paintEvent(event)
            return
        frame = QStyleOptionFrame()
        self.initStyleOption(frame)
        contents = self.style().subElementRect(QStyle.SE_LineEditContents, frame, self)
        margins = self.textMargins()
        contents.adjust(margins.left() + 3, margins.top(), -margins.right() - 3, -margins.bottom())
        text = self.displayed_location(contents.width())
        if text == self.text():
            super().paintEvent(event)
            return
        painter = QStylePainter(self)
        painter.drawPrimitive(QStyle.PE_PanelLineEdit, frame)
        painter.setPen(frame.palette.color(QPalette.Text))
        painter.drawText(contents, Qt.AlignLeft | Qt.AlignVCenter, text)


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
