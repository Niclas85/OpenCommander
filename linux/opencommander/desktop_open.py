"""Launch a selected document or offer the native application chooser."""
import shutil
import subprocess

from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import QDialog, QDialogButtonBox, QTextEdit, QVBoxLayout
from shiboken6 import isValid

from . import integrations
from .controls import size_desktop_dialog


def request_open(window, entry, *, choose=False, path=None, parent=None, finished=None):
    if window.closing:
        return
    uncertain_launch = False

    def attempt(target, pick):
        try:
            return integrations.invoke('open-with' if pick else 'open-default', str(target))
        except (integrations.DesktopHelperUnavailable, FileNotFoundError) as error:
            if not pick:
                return {'qt_fallback': True}
            return {'launched': False, 'reason': str(error)}
        except subprocess.TimeoutExpired:
            return {'launched': False, 'reason': window.tr_key('open_timeout'), 'uncertain': True}
        except (OSError, RuntimeError) as error:
            return {'launched': False, 'reason': str(error)}

    def complete(target, owned, launched):
        retain_copy = launched or uncertain_launch
        if owned and not retain_copy:
            shutil.rmtree(target.parent, ignore_errors=True)
        if launched:
            window.status.setText(window.tr_key('archive_copy' if entry.member else 'open_handed_off'))
        if finished:
            finished(retain_copy)

    def presented(target, owned, pick, result):
        nonlocal uncertain_launch
        uncertain_launch |= result.get('uncertain', False)
        launched = result.get('launched', False)
        if result.get('qt_fallback'):
            launched = QDesktopServices.openUrl(QUrl.fromLocalFile(str(target)))
        if launched:
            complete(target, owned, True)
            return
        reason = result.get('reason', '')
        if result.get('cancelled') or (pick and not reason):
            window.status.setText(window.tr_key('open_cancelled'))
            complete(target, owned, False)
            return
        window.status.setText(window.tr_key('open_failed') + ' · ' + entry.name)
        if pick:
            if reason:
                window.status.setText(window.status.text() + ' · ' + reason)
            complete(target, owned, False)
            return
        dialog = failure_dialog(window, parent, entry.name, reason)
        decided = False

        def decision(code):
            nonlocal decided
            decided = True
            if code == QDialog.Accepted and not window.closing:
                window.run_readonly(lambda: attempt(target, True), lambda reply: presented(target, owned, True, reply))
            else:
                window.status.setText(window.tr_key('open_cancelled'))
                complete(target, owned, False)

        dialog.finished.connect(decision)
        dialog.destroyed.connect(lambda: complete(target, owned, False) if not decided else None)
        dialog.open()

    def prepare():
        target = window.materialize(entry) if path is None else path
        return target, attempt(target, choose)

    def prepared(value):
        target, result = value
        presented(target, path is None and target != entry.path, choose, result)

    window.run_readonly(prepare, prepared)


def failure_dialog(window, parent, name, reason):
    dialog = QDialog(parent if parent is not None and isValid(parent) and parent.isVisible() else window)
    dialog.setObjectName('openFailureDialog')
    dialog.setAttribute(Qt.WA_DeleteOnClose)
    dialog.setWindowTitle(window.tr_key('open_failed'))
    dialog.setWindowModality(Qt.WindowModal)
    size_desktop_dialog(dialog, 480, 240)
    layout = QVBoxLayout(dialog)
    details = QTextEdit()
    details.setReadOnly(True)
    details.setPlainText(name + '\n\n' + (reason or window.tr_key('open_default_failed')))
    layout.addWidget(details)
    buttons = QDialogButtonBox()
    choose = buttons.addButton(window.tr_key('open_with'), QDialogButtonBox.AcceptRole)
    choose.setObjectName('chooseOtherApplication')
    buttons.addButton(window.tr_key('cancel'), QDialogButtonBox.RejectRole)
    buttons.accepted.connect(dialog.accept)
    buttons.rejected.connect(dialog.reject)
    layout.addWidget(buttons)
    return dialog
