"""Read-only PDF preview for the shared Qt desktop interface."""

from PySide6.QtCore import QPointF, QTimer
from PySide6.QtPdf import QPdfDocument
from PySide6.QtPdfWidgets import QPdfView
from PySide6.QtWidgets import QComboBox, QHBoxLayout, QLabel, QLineEdit, QPushButton, QVBoxLayout, QWidget


class PdfPreview(QWidget):
    def __init__(self, path, translate):
        super().__init__()
        self.setObjectName('pdfPreview')
        self.path = path
        self.translate = translate
        self.document = QPdfDocument(self)
        self.view = QPdfView(self)
        self.view.setPageMode(QPdfView.PageMode.MultiPage)
        self.view.setZoomMode(QPdfView.ZoomMode.FitInView)
        self.view.setDocument(self.document)
        navigator = self.view.pageNavigator()

        self.previous = QPushButton(translate('pdf_previous'))
        self.following = QPushButton(translate('pdf_next'))
        self.page = QLabel()
        for step, button in ((-1, self.previous), (1, self.following)):
            button.setAutoDefault(False)
            button.clicked.connect(lambda _, step=step: navigator.jump(
                navigator.currentPage() + step, QPointF(), self.view.zoomFactor()))
        navigator.currentPageChanged.connect(self.update_page)
        command_bar = QHBoxLayout()
        command_bar.addWidget(self.previous)
        command_bar.addWidget(self.page)
        command_bar.addWidget(self.following)
        command_bar.addStretch()
        self.zoom = QComboBox()
        self.zoom.setAccessibleName(translate('pdf_zoom'))
        self.zoom.addItem(translate('pdf_fit_page'), QPdfView.ZoomMode.FitInView)
        self.zoom.addItem(translate('pdf_fit_width'), QPdfView.ZoomMode.FitToWidth)
        for percent in (75, 100, 125, 150, 200):
            self.zoom.addItem(f'{percent} %', percent / 100)
        self.zoom.currentIndexChanged.connect(self.update_zoom)
        self.zoom_restore = QTimer(self)
        self.zoom_restore.setSingleShot(True)
        self.zoom_restore.timeout.connect(self.restore_zoom_page)
        command_bar.addWidget(self.zoom)
        self.navigation = QWidget()
        self.navigation.setLayout(command_bar)

        self.message = QLabel()
        self.message.setWordWrap(True)
        self.password = QLineEdit()
        self.password.setEchoMode(QLineEdit.EchoMode.Password)
        self.password.setPlaceholderText(translate('pdf_password'))
        self.password.setAccessibleName(translate('pdf_password'))
        self.password.returnPressed.connect(self.unlock)
        unlock = QPushButton(translate('open'))
        unlock.setAutoDefault(False)
        unlock.clicked.connect(self.unlock)
        password_bar = QHBoxLayout()
        password_bar.addWidget(self.password)
        password_bar.addWidget(unlock)
        self.password_prompt = QWidget()
        self.password_prompt.setLayout(password_bar)

        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.addWidget(self.navigation)
        layout.addWidget(self.view, 1)
        layout.addWidget(self.message)
        layout.addWidget(self.password_prompt)

    def update_page(self, index):
        count = self.document.pageCount()
        self.previous.setEnabled(index > 0)
        self.following.setEnabled(0 <= index < count - 1)
        self.page.setText(f'{index + 1} / {count}' if count else '')

    def update_zoom(self):
        zoom = self.zoom.currentData()
        if not self.zoom_restore.isActive():
            navigator = self.view.pageNavigator()
            self.zoom_destination = navigator.currentPage(), navigator.currentLocation()
        if isinstance(zoom, QPdfView.ZoomMode):
            self.view.setZoomMode(zoom)
        else:
            self.view.setZoomMode(QPdfView.ZoomMode.Custom)
            self.view.setZoomFactor(zoom)
        # The new zoom can resize the viewport when scrollbars appear.
        self.zoom_restore.start(0)

    def restore_zoom_page(self):
        page, location = self.zoom_destination
        navigator = self.view.pageNavigator()
        if page == navigator.currentPage():
            # QPdfView scrolls on currentPageChanged. Zoom can move the
            # page in the layout without changing the navigator's index.
            navigator.currentPageChanged.emit(page)
        else:
            navigator.jump(page, location, self.view.zoomFactor())

    def unlock(self):
        password = self.password.text()
        self.password.clear()
        self.load(password)

    def load(self, password=None):
        if password is not None:
            self.document.close()
            self.document.setPassword(password)
        error = self.document.load(str(self.path))
        ready = error == QPdfDocument.Error.None_ and self.document.pageCount() > 0
        self.navigation.setVisible(ready)
        self.view.setVisible(ready)
        self.message.setVisible(not ready)
        locked = error == QPdfDocument.Error.IncorrectPassword
        self.password_prompt.setVisible(locked)
        if ready:
            self.update_page(self.view.pageNavigator().currentPage())
        elif locked:
            self.message.setText(self.translate('pdf_password' if password is None else 'pdf_password_invalid'))
            self.password.setFocus()
        else:
            self.message.setText(self.translate('pdf_cannot_read'))

    def release(self):
        self.zoom_restore.stop()
        self.document.close()
