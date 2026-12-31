import json

from PySide6.QtCore import QSize
from PySide6.QtGui import QImage, QPageSize
from PySide6.QtPdf import QPdfDocument
from PySide6.QtPrintSupport import QPrinter, QPrintPreviewDialog
from PySide6.QtWidgets import QApplication

from opencommander import __version__, help_ui
from opencommander.ui import MainWindow


def test_handbook_print_uses_local_image_and_package_revision(tmp_path, monkeypatch):
    app = QApplication.instance() or QApplication([])
    folder = tmp_path / 'files'
    folder.mkdir()
    window = MainWindow(tmp_path / 'profile', folder, folder)
    package = tmp_path / 'package'
    handbook = package / 'docs' / 'handbuch' / 'index.html'
    assets = handbook.parent / 'assets'
    assets.mkdir(parents=True)
    revision = 'a1234567890b' + 'c' * 28
    (package / 'SOURCE-REVISION.json').write_text(json.dumps({'commit': revision}))
    source = QImage(100, 60, QImage.Format_RGB32)
    source.fill('#cc2255')
    assert source.save(str(assets / 'sample.png'))
    handbook.write_text(
        '<main id="inhalt"><h1>Print fixture</h1>'
        '<p>Handbook body example. '
        + 'A readable phrase that wraps within the available width. ' * 8
        + 'LongLineEnd</p>'
        '<img src="assets/sample.png" width="100" height="60" alt="Available illustration">'
        '<span class="zoom-hint">Browser zoom label</span>'
        '<img src="assets/missing.png" width="100" height="60" alt="Unavailable illustration">'
        '</main>', encoding='utf-8',
    )
    monkeypatch.setattr(help_ui, 'handbook_path', lambda _language=None: handbook)
    monkeypatch.setattr(help_ui.sys, 'frozen', True, raising=False)
    pdf_path = tmp_path / 'handbook.pdf'

    def print_to_pdf(dialog):
        printer = dialog.printer()
        printer.setOutputFormat(QPrinter.PdfFormat)
        printer.setOutputFileName(str(pdf_path))
        printer.setPageSize(QPageSize(QPageSize.A4))
        dialog.paintRequested.emit(printer)
        return 0

    monkeypatch.setattr(QPrintPreviewDialog, 'exec', print_to_pdf)
    window.actions['help'].trigger()
    try:
        window.help_dialog.print_button.click()
        pdf = QPdfDocument()
        pdf.load(str(pdf_path))
        assert pdf.status() == QPdfDocument.Status.Ready
        text = pdf.getAllText(0).text()
        assert __version__ in text and revision[:12] in text
        assert 'Unavailable illustration' in text
        assert 'Browser zoom label' not in text
        assert pdf.pagePointSize(0).toSize() == QSize(595, 842)
        start = text.index('Handbook body example')
        body = pdf.getSelectionAtIndex(0, start, len('Handbook body example')).boundingRectangle()
        assert body.height() >= 7
        end = pdf.getSelectionAtIndex(0, text.index('LongLineEnd'), len('LongLineEnd')).boundingRectangle()
        assert end.top() > body.top() and end.right() < pdf.pagePointSize(0).width() - 20
        page = pdf.render(0, QSize(300, 425)).convertToFormat(QImage.Format_RGB888)
        pixels = bytes(page.bits())
        # Qt may encode opaque PDF images as JPEG, which shifts solid RGB slightly.
        colored = sum(abs(red - 204) <= 4 and abs(green - 34) <= 4 and abs(blue - 85) <= 4
                      for red, green, blue in zip(pixels[::3], pixels[1::3], pixels[2::3]))
        assert colored > 100
        pdf.close()
    finally:
        window.help_dialog.close()
        window.close()
        app.processEvents()
