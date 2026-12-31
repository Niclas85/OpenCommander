"""Integrated, modeless drawing comparison and vector-annotated PDF report."""
from functools import partial
import math
from pathlib import Path

from PySide6.QtCore import QIODevice, QPointF, QRectF, QSaveFile, Qt
from PySide6.QtGui import QColor, QPageLayout, QPageSize, QPainter, QPdfWriter, QPen
from PySide6.QtWidgets import (QCheckBox, QComboBox, QDialog, QFileDialog, QGridLayout, QHBoxLayout,
                               QLabel, QPushButton, QScrollArea, QSlider, QSpinBox, QVBoxLayout, QWidget)

from .drawing_compare import FORMATS, compare, displacement


def annotate(painter, moves, labels=True):
    color = QColor('#176ad0')
    pen = QPen(color, 2)
    pen.setCosmetic(True)
    painter.setPen(pen)
    painter.setBrush(color)
    scale = max(0.01, painter.worldTransform().m11())
    font = painter.font()
    font.setPixelSize(max(1, round(12 / scale)))
    painter.setFont(font)
    for old, new in moves:
        x, y, width, height = old
        dx, dy = displacement(old, new)
        start = QPointF(x + width/2, y + height/2)
        end = start + QPointF(dx, dy)
        painter.drawLine(start, end)
        angle = math.atan2(dy, dx)
        for offset in (-0.6, 0.6):
            painter.drawLine(end, end - QPointF(11*math.cos(angle+offset)/scale, 11*math.sin(angle+offset)/scale))
        if labels:
            painter.drawText(end + QPointF(5/scale, -6/scale), f'Δx {dx:+d} · Δy {dy:+d} px')


class Canvas(QWidget):
    def __init__(self, dialog):
        super().__init__()
        self.dialog = dialog
        self.setAccessibleName(dialog.tr('drawing_title'))

    def paintEvent(self, event):
        dialog = self.dialog
        result = dialog.result
        if result is None:
            return
        painter = QPainter(self)
        painter.fillRect(self.rect(), Qt.white)
        painter.setRenderHint(QPainter.SmoothPixmapTransform)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.scale(dialog.scale, dialog.scale)
        mode = dialog.mode.currentIndex()
        if mode == 0:
            painter.drawImage(0, 0, result.difference)
            annotate(painter, result.moves)
            if dialog.region >= 0:
                pen = QPen(QColor('#e68700'), 2, Qt.DashLine)
                pen.setCosmetic(True)
                painter.setPen(pen)
                painter.setBrush(Qt.NoBrush)
                painter.drawRect(QRectF(*result.regions[dialog.region]))
        elif mode == 1:
            painter.drawImage(0, 0, result.old)
            boundary = result.old.width() * dialog.slider.value() / 100
            painter.setClipRect(QRectF(boundary, 0, result.old.width() - boundary, result.old.height()))
            painter.drawImage(0, 0, result.new)
            painter.setClipping(False)
            painter.setPen(QPen(QColor('#176ad0'), 3))
            painter.drawLine(QPointF(boundary, 0), QPointF(boundary, result.old.height()))
        elif mode == 2:
            painter.drawImage(0, 0, result.old)
            painter.drawImage(result.old.width() + 4, 0, result.new)
        else:
            painter.drawImage(0, 0, result.old if mode == 3 else result.new)
        painter.end()


class DrawingDialog(QDialog):
    def __init__(self, main, paths):
        super().__init__(main)
        self.main = main
        self.tr = main.tr_key
        self.paths = list(paths)
        self.result = None
        self.running = False
        self.revision = 0
        self.region = -1
        self.scale = 1.0
        self.fit = True
        self.setWindowTitle(self.tr('drawing_title'))
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.resize(1040, 750)
        layout = QVBoxLayout(self)
        files = QGridLayout()
        self.labels = []
        for side, key in enumerate(('drawing_old', 'drawing_new')):
            button = QPushButton(self.tr(key) + ' …')
            button.clicked.connect(partial(self.select_file, side))
            files.addWidget(button, side, 0)
            label = QLabel()
            label.setTextFormat(Qt.PlainText)
            label.setTextInteractionFlags(Qt.TextSelectableByMouse)
            label.setWordWrap(True)
            self.labels.append(label)
            files.addWidget(label, side, 1)
        swap = QPushButton(self.tr('drawing_swap'))
        swap.clicked.connect(self.swap)
        files.addWidget(swap, 0, 2, 2, 1)
        files.setColumnStretch(1, 1)
        layout.addLayout(files)
        controls = QHBoxLayout()
        self.mode = QComboBox()
        self.mode.addItems([self.tr('drawing_' + key) for key in ('diff', 'slider', 'side', 'old', 'new')])
        self.mode.setAccessibleName(self.tr('drawing_view'))
        controls.addWidget(self.mode)
        self.mode.currentIndexChanged.connect(self.refresh_view)
        self.tolerance = QComboBox()
        self.tolerance.addItems([self.tr('drawing_' + key) for key in ('fine', 'normal', 'coarse')])
        self.tolerance.setCurrentIndex(1)
        self.tolerance.setAccessibleName(self.tr('drawing_tolerance'))
        controls.addWidget(self.tolerance)
        self.tolerance.currentIndexChanged.connect(self.reload)
        self.align = QCheckBox(self.tr('drawing_align'))
        controls.addWidget(self.align)
        self.align.toggled.connect(self.reload)
        self.page = QSpinBox()
        self.page.setRange(1, 1)
        self.page.setPrefix(self.tr('drawing_page') + ' ')
        self.page.setAccessibleName(self.tr('drawing_page'))
        controls.addWidget(self.page)
        self.page.valueChanged.connect(self.reload)
        controls.addStretch()
        for label, handler in (('−', partial(self.zoom, 0.8)), ('+', partial(self.zoom, 1.25)),
                               (self.tr('drawing_fit'), self.fit_view)):
            button = QPushButton(label)
            button.clicked.connect(handler)
            controls.addWidget(button)
        layout.addLayout(controls)
        self.slider = QSlider(Qt.Horizontal)
        self.slider.setRange(0, 100)
        self.slider.setValue(50)
        self.slider.setAccessibleName(self.tr('drawing_slider'))
        layout.addWidget(self.slider)
        self.scroll = QScrollArea()
        self.scroll.setAlignment(Qt.AlignCenter)
        self.canvas = Canvas(self)
        self.scroll.setWidget(self.canvas)
        self.slider.valueChanged.connect(self.canvas.update)
        layout.addWidget(self.scroll, 1)
        footer = QHBoxLayout()
        self.status = QLabel()
        self.status.setTextFormat(Qt.PlainText)
        self.status.setWordWrap(True)
        footer.addWidget(self.status, 1)
        self.previous = QPushButton('‹')
        self.previous.setAccessibleName(self.tr('drawing_previous_region'))
        self.previous.clicked.connect(partial(self.go_region, -1))
        self.next = QPushButton('›')
        self.next.setAccessibleName(self.tr('drawing_next_region'))
        self.next.clicked.connect(partial(self.go_region, 1))
        self.report = QPushButton(self.tr('drawing_report'))
        self.report.clicked.connect(self.export)
        for widget in (self.previous, self.next, self.report):
            footer.addWidget(widget)
        layout.addLayout(footer)
        self.refresh_view()
        self.reload()

    def select_file(self, side):
        pattern = ' '.join('*' + ext for ext in sorted(FORMATS))
        filename, _ = QFileDialog.getOpenFileName(self, self.tr('drawing_title'),
                                                 str(Path(self.paths[side]).parent) if self.paths[side] else '',
                                                 f"{self.tr('drawing_formats')} ({pattern})")
        if filename:
            self.paths[side] = filename
            self.reset_page()

    def reset_page(self):
        self.page.blockSignals(True)
        self.page.setValue(1)
        self.page.blockSignals(False)
        self.reload()

    def swap(self):
        self.paths.reverse()
        self.reload()

    def reload(self, *_):
        self.revision += 1
        self.result = None
        self.region = -1
        for label, filename in zip(self.labels, self.paths):
            label.setText(str(filename) if filename else self.tr('drawing_choose'))
        self.refresh_view()
        if not self.running and all(self.paths):
            self.render_page()
        elif not all(self.paths):
            self.status.setText(self.tr('drawing_choose'))

    def render_page(self):
        from .ui import Task
        self.running = True
        self.status.setText(self.tr('drawing_loading'))
        old, new = self.paths
        index, tolerance, align = self.page.value()-1, (0, 24, 72)[self.tolerance.currentIndex()], self.align.isChecked()
        task = Task(partial(compare, old, new, index, tolerance, align))
        revision = self.revision

        def done(result, error):
            if not self.isVisible() or self.main.closing:
                return
            self.running = False
            if revision != self.revision:
                self.render_page()
                return
            if error:
                self.status.setText(str(error))
                return
            self.result = result
            self.page.setMaximum(max(result.pages))
            self.update_status()
            self.refresh_view()

        from shiboken6 import isValid
        task.signals.result.connect(lambda result, error: done(result, error) if isValid(self) else None,
                                    Qt.QueuedConnection)
        self.main.start_background(task)

    def update_status(self):
        result = self.result
        details = [self.tr('drawing_count').format(regions=len(result.regions), moves=len(result.moves))]
        if self.region >= 0:
            details.append(f'{self.region+1}/{len(result.regions)}')
        for index, count in enumerate(result.pages):
            if self.page.value() > count:
                details.append(self.tr('drawing_missing').format(side=self.tr(('drawing_old', 'drawing_new')[index])))
        if result.offset != (0, 0):
            details.append(f'Δx {result.offset[0]:+d} · Δy {result.offset[1]:+d} px')
        if result.notices:
            details.append(self.tr('drawing_dxf_notice').format(entities=', '.join(result.notices)))
        self.status.setText(' · '.join(details))

    def refresh_view(self, *_):
        self.slider.setVisible(self.mode.currentIndex() == 1)
        self.canvas.setVisible(self.result is not None)
        self.report.setEnabled(self.result is not None)
        has_regions = self.result is not None and bool(self.result.regions)
        self.previous.setEnabled(has_regions)
        self.next.setEnabled(has_regions)
        if self.result is not None:
            self.size_canvas()

    def size_canvas(self):
        width, height = self.result.old.width(), self.result.old.height()
        if self.mode.currentIndex() == 2:
            width = width * 2 + 4
        if self.fit:
            view = self.scroll.viewport()
            self.scale = max(0.01, min((view.width()-2)/width, (view.height()-2)/height))
        self.canvas.resize(max(1, round(width*self.scale)), max(1, round(height*self.scale)))
        self.canvas.update()

    def resizeEvent(self, event):
        super().resizeEvent(event)
        if self.result is not None and self.fit:
            self.size_canvas()

    def fit_view(self):
        self.fit = True
        self.refresh_view()

    def zoom(self, factor):
        self.fit = False
        self.scale = max(0.05, min(8.0, self.scale * factor))
        self.refresh_view()

    def go_region(self, direction):
        if self.result is None or not self.result.regions:
            return
        self.region = ((0 if direction == 1 else len(self.result.regions)-1) if self.region < 0
                       else (self.region + direction) % len(self.result.regions))
        self.mode.setCurrentIndex(0)
        x, y, width, height = self.result.regions[self.region]
        if self.fit:
            self.fit = False
            self.scale = max(self.scale, min(4.0, self.scroll.viewport().width() / max(width*2, 64),
                                            self.scroll.viewport().height() / max(height*2, 64)))
            self.size_canvas()
        self.scroll.ensureVisible(round((x+width/2)*self.scale), round((y+height/2)*self.scale),
                                  self.scroll.viewport().width()//2, self.scroll.viewport().height()//2)
        self.canvas.update()
        self.update_status()

    def export(self):
        filename, _ = QFileDialog.getSaveFileName(self, self.tr('drawing_report'), 'DrawCompare.pdf', 'PDF (*.pdf)')
        if not filename:
            return
        if not filename.lower().endswith('.pdf'):
            filename += '.pdf'
        if any(Path(filename).resolve() == Path(path).resolve() for path in self.paths):
            self.status.setText(self.tr('drawing_own_report'))
            return
        try:
            write_report(filename, self.result, self.windowTitle(), self.page.value(),
                         [Path(path).name for path in self.paths], self.status.text())
        except OSError as error:
            self.status.setText(str(error))
        else:
            self.status.setText(self.tr('drawing_report_saved').format(path=filename))


def write_report(filename, result, title, page, names, summary):
    target = QSaveFile(str(filename))
    if not target.open(QIODevice.WriteOnly):
        raise OSError(target.errorString())
    writer = QPdfWriter(target)
    writer.setTitle(title)
    writer.setResolution(144)
    writer.setPageSize(QPageSize(QPageSize.A4))
    writer.setPageOrientation(QPageLayout.Landscape)
    painter = QPainter(writer)
    if not painter.isActive():
        raise OSError(target.errorString())
    width, height = writer.width(), writer.height()
    painter.drawText(QRectF(0, 0, width, 96), Qt.TextWordWrap,
                     f"{title} · {page}\n{' → '.join(names)}\n{summary}")
    image = result.difference
    factor = min(width/image.width(), (height-100)/image.height())
    painter.translate((width-image.width()*factor)/2, 100)
    painter.scale(factor, factor)
    painter.setRenderHint(QPainter.SmoothPixmapTransform)
    painter.drawImage(0, 0, image)
    annotate(painter, result.moves)
    painter.end()
    del writer
    if not target.commit():
        raise OSError(target.errorString())
