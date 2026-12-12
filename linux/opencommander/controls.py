from PySide6.QtCore import QRect, Signal, QSize, Qt
from PySide6.QtGui import QPainter, QColor
from PySide6.QtWidgets import QWidget, QHBoxLayout, QLayout, QLabel, QCheckBox


def size_desktop_dialog(dialog, width, height):
    available = dialog.parentWidget().screen().availableGeometry()
    dialog.resize(min(width, available.width() - 24), min(height, available.height() - 42))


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
            if self.align_right:
                x += rect.width() - sum(entry[1] for entry in row) - spacing * (len(row) - 1)
            if not measure:
                for item, width, item_height in row:
                    item.setGeometry(QRect(x, y + (height - item_height) // 2, width, item_height))
                    x += width + spacing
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
