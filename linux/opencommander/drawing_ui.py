"""In-process DrawCompare window."""
from pathlib import Path
from threading import Event
from PySide6.QtCore import Qt, QRectF, QSaveFile, QIODevice, Slot
from PySide6.QtGui import QPixmap, QPainter, QPdfWriter, QColor, QPen, QPageLayout
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QPushButton, QLabel,
    QComboBox, QCheckBox, QGraphicsScene, QGraphicsView, QFileDialog, QSlider, QMessageBox)


def selection(main):
    def entries(pane):
        return [pane.entry_at(i) for i in sorted(pane.table.selectionModel().selectedRows(), key=lambda i: i.row())]

    active = entries(main.active)
    pair = [entries(p) for p in main.panes]
    chosen = active if len(active) == 2 else [s[0] if len(s) == 1 else None for s in pair]
    return [e.path if e and not (e.directory or e.member or e.error) else None for e in chosen]


def write_report(path, picture, header, caption):
    output = QSaveFile(str(path))
    if not output.open(QIODevice.WriteOnly):
        raise OSError(output.errorString())
    pdf = QPdfWriter(output)
    pdf.setResolution(144)
    if picture.width() > picture.height():
        pdf.setPageOrientation(QPageLayout.Landscape)
    pdf.setTitle('OpenCommander · DrawCompare')
    with QPainter(pdf) as p:
        w, h = pdf.width(), pdf.height()
        font = p.font()
        font.setPointSize(12)
        p.setFont(font)
        p.drawText(QRectF(12, 8, w-24, 100), Qt.AlignLeft | Qt.TextWordWrap, header)
        size = picture.size().scaled(w-24, h-250, Qt.KeepAspectRatio)
        p.drawImage(QRectF((w-size.width())/2, 110, size.width(), size.height()), picture)
        font.setPointSize(9)
        p.setFont(font)
        p.drawText(QRectF(12, h-125, w-24, 120), Qt.AlignLeft | Qt.TextWordWrap, caption)
    del pdf
    if not output.commit():
        raise OSError(output.errorString())


class DrawingDialog(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.cancel = Event()
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.resize(1030, 735)
        self.paths = selection(main)
        self.page, self.region = 1, -1
        self.result = self.running = None
        self.generation = 0
        self.setWindowTitle('OpenCommander  ·  DrawCompare')
        t = self.local
        layout = QVBoxLayout(self)

        def row():
            line = QHBoxLayout()
            layout.addLayout(line)
            return line

        def button(line, label, action):
            b = QPushButton(label)
            b.setAutoDefault(False)
            b.clicked.connect(action)
            line.addWidget(b)
            return b

        files = row()
        self.files = [button(files, '', lambda _, i=i: self.choose(i)) for i in range(2)]
        for b in self.files:
            files.setStretchFactor(b, 1)
        button(files, t('Tauschen', 'Swap'), self.swap)
        actions = row()
        self.mode = QComboBox()
        self.mode.addItems(t('Differenz|Schieber|Nebeneinander|Alt|Neu',
                             'Difference|Slider|Side by side|Old|New').split('|'))
        actions.addWidget(self.mode)
        self.mode.currentIndexChanged.connect(self.display)
        self.level = QComboBox()
        self.level.addItems(t('Fein|Normal|Grob', 'Fine|Normal|Coarse').split('|'))
        self.level.setCurrentIndex(1)
        actions.addWidget(self.level)
        self.level.currentIndexChanged.connect(self.refresh)
        self.align = QCheckBox(t('Versatz ausgleichen', 'Align sheets'))
        self.align.toggled.connect(self.refresh)
        actions.addWidget(self.align)
        actions.addStretch()
        button(actions, '−', lambda: self.zoom(.8))
        button(actions, t('Einpassen', 'Fit'), self.fit)
        button(actions, '+', lambda: self.zoom(1.25))
        self.export = button(actions, t('Seite als PDF', 'Page as PDF'), self.save)
        self.scene = QGraphicsScene(self)
        self.view = QGraphicsView(self.scene)
        self.view.setBackgroundBrush(QColor('#424953'))
        self.view.setDragMode(QGraphicsView.ScrollHandDrag)
        self.view.setRenderHint(QPainter.SmoothPixmapTransform)
        layout.addWidget(self.view, 1)
        self.slider = QSlider(Qt.Horizontal)
        self.slider.setRange(0, 100)
        self.slider.setValue(50)
        self.slider.valueChanged.connect(self.slide)
        layout.addWidget(self.slider)
        self.slider.hide()
        nav = row()
        self.prev = button(nav, '‹', lambda: self.turn(-1))
        self.number = QLabel()
        nav.addWidget(self.number)
        self.next = button(nav, '›', lambda: self.turn(1))
        nav.addStretch()
        self.back = button(nav, '↑', lambda: self.jump(-1))
        self.count = QLabel()
        nav.addWidget(self.count)
        self.forward = button(nav, '↓', lambda: self.jump(1))
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.PlainText)
        layout.addWidget(self.status)
        self.legend = t('Rot · heller     Grün · dunkler     Violett · Farbwechsel     Blau · Verschiebung',
                        'Red · lighter     Green · darker     Purple · colour change     Blue · movement')
        legend = QLabel(self.legend)
        layout.addWidget(legend)
        self.refresh()

    def local(self, de, en):
        return de if self.main.language == 'de' else en

    def choose(self, i):
        name, _ = QFileDialog.getOpenFileName(self, self.files[i].text(), '',
                                              'DrawCompare (*.pdf *.png *.jpg *.jpeg *.tif *.tiff *.svg *.dxf)')
        if name:
            self.paths[i] = Path(name)
            self.page = 1
            self.refresh()

    def swap(self):
        self.paths.reverse()
        self.refresh()

    def turn(self, step):
        self.page += step
        self.refresh()

    def refresh(self):
        self.generation += 1
        self.result = None
        self.scene.clear()
        self.slider.hide()
        self.status.setToolTip("")
        self.number.clear()
        self.count.clear()
        for b in (self.export, self.prev, self.next, self.back, self.forward):
            b.setEnabled(False)
        for i, (b, path) in enumerate(zip(self.files, self.paths)):
            name = path.name if path else self.local('Datei auswählen …', 'Choose file …')
            b.setText(self.local(('Alt','Neu')[i], ('Old','New')[i])+'   ·   '+b.fontMetrics().elidedText(name, Qt.ElideMiddle, 210))
            b.setToolTip(str(path or ''))
        if not all(self.paths):
            self.status.setText(self.local('Zwei lokale Dateien auswählen.', 'Select two local files.'))
            return
        self.status.setText(self.local('Vergleich läuft …', 'Comparing …'))
        if self.running is not None:
            return
        from .ui import Task
        self.running = self.generation
        args = (*self.paths, self.page, (0, 24, 72)[self.level.currentIndex()], self.align.isChecked())

        cancel = self.cancel

        def work():
            if cancel.is_set():
                return None
            from .drawing_compare import compare
            return compare(*args)

        task = Task(work)
        task.signals.result.connect(self.completed)
        self.main.start_background(task)

    @Slot(object, object)
    def completed(self, result, error):
        version, self.running = self.running, None
        if self.cancel.is_set():
            return
        if version != self.generation:
            self.refresh()
            return
        if error:
            self.status.setText(self.local(
                'Seite nicht lesbar. Lokale PDF-, TIFF-, PNG-, JPEG-, statische SVG- oder ASCII-DXF-Dateien verwenden. '
                'SVG/DXF maximal 16 MiB. Komplexe CAD-Dateien bitte als PDF exportieren.',
                'Cannot read page. Choose local PDF, TIFF, PNG, JPEG, static SVG or ASCII DXF. '
                'SVG/DXF up to 16 MiB. Export complex CAD files as PDF.'))
            self.prev.setEnabled(self.page > 1)
            return
        self.result = result
        self.region = -1
        self.prev.setEnabled(self.page > 1)
        self.next.setEnabled(self.page < max(result.pages))
        self.export.setEnabled(True)
        self.back.setEnabled(bool(result.regions))
        self.forward.setEnabled(bool(result.regions))
        self.number.setText(self.local('Seite ', 'Page ')+f'{self.page} / {max(result.pages)}')
        self.count.setText(f'{len(result.regions)} '+self.local('Bereiche', 'regions'))
        message = [f'{result.changed} px']
        for i, n in enumerate(result.pages):
            if self.page > n:
                message.append(self.local(('Alt','Neu')[i]+' fehlt', ('Old','New')[i]+' missing'))
        if self.align.isChecked():
            message.append(self.local('Ausgleich ', 'Alignment ')+str(result.shift)+' px')
        for _, _, dx, dy in result.moves:
            message.append(f'Δx {dx:+} px  Δy {dy:+} px')
        self.status.setText('   ·   '.join(message[:5]))
        self.status.setToolTip('\n'.join(message))
        self.display()

    def display(self):
        r = self.result
        if not r:
            return
        self.scene.clear()
        self.marker = None
        mode = self.mode.currentIndex()
        self.slider.setVisible(mode == 1)
        self.scene.addPixmap(QPixmap.fromImage([r.overlay, r.old, r.old, r.old, r.new][mode]))
        if mode == 2:
            self.scene.addPixmap(QPixmap.fromImage(r.new)).setX(r.old.width()+12)
        if mode == 1:
            self.cover = self.scene.addPixmap(QPixmap.fromImage(r.new))
            self.rule = self.scene.addLine(0, 0, 0, r.old.height(), QPen(QColor('#1680ff'), 3))
            self.slide()
        self.scene.setSceneRect(self.scene.itemsBoundingRect())
        self.fit()

    def slide(self):
        if self.result and self.mode.currentIndex() == 1:
            im = self.result.new
            x = round(im.width()*self.slider.value()/100)
            self.cover.setPixmap(QPixmap.fromImage(im.copy(x, 0, im.width()-x, im.height())) if x < im.width() else QPixmap())
            self.cover.setX(x)
            self.rule.setX(x)

    def showEvent(self, event):
        super().showEvent(event)
        if self.result:
            self.fit()

    def fit(self):
        self.view.fitInView(self.scene.sceneRect(), Qt.KeepAspectRatio)

    def zoom(self, scale):
        if .01 < self.view.transform().m11()*scale < 32:
            self.view.scale(scale, scale)

    def jump(self, step):
        self.mode.setCurrentIndex(0)
        regions = self.result.regions
        self.region = (self.region+step if self.region >= 0 else (0 if step > 0 else -1)) % len(regions)
        self.count.setText(f'{self.region+1} / {len(regions)}')
        if self.marker:
            self.scene.removeItem(self.marker)
        r = regions[self.region]
        self.marker = self.scene.addRect(r, QPen(QColor('#ff9500'), 2))
        self.view.fitInView(r.adjusted(-60, -60, 60, 60), Qt.KeepAspectRatio)

    def save(self):
        name, _ = QFileDialog.getSaveFileName(self, 'DrawCompare', 'DrawCompare.pdf', 'PDF (*.pdf)')
        if name:
            try:
                if any(Path(name).resolve() == p.resolve() for p in self.paths):
                    raise ValueError(self.local('Andere Zieldatei wählen.', 'Select another destination.'))
                write_report(name, self.result.overlay, 'DrawCompare  ·  '+self.number.text()+'  ·  '+
                             ' → '.join(p.name for p in self.paths), self.legend+'\n'+self.status.text())
            except Exception as exc:
                QMessageBox.warning(self, 'DrawCompare', str(exc))
