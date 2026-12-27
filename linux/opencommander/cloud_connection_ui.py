"""Windows cloud entry points that do not need a mounted filesystem."""
from threading import Event

from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (QDialog, QDialogButtonBox, QFormLayout, QHBoxLayout, QLabel,
                               QListWidget, QListWidgetItem, QProgressBar, QPushButton, QVBoxLayout)

from .cloud_properties import CloudProperties, PROVIDERS, read_properties
from .i18n import text


def _label(value=''):
    label = QLabel(value)
    label.setTextFormat(Qt.PlainText)
    label.setWordWrap(True)
    label.setTextInteractionFlags(Qt.TextSelectableByMouse)
    return label


class CloudDialog(QDialog):
    def __init__(self, main, profile):
        super().__init__(main)
        self.main = main
        self.profile = dict(profile)
        self.cancel = None
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.finished.connect(self.cancel_request)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.status = _label()
        self.refresh_button = QPushButton(self.t('refresh'))
        self.close_button = QPushButton(self.t('cloud_close'))
        self.close_button.clicked.connect(self.reject)

    def t(self, key):
        return text(self.main.language, key)

    def cancel_request(self, *_):
        if self.cancel is not None:
            self.cancel.set()
            self.cancel = None

    def request(self, work, apply):
        from .ui import Task
        self.cancel_request()
        cancel = self.cancel = Event()
        self.refresh_button.setEnabled(False)
        self.progress.show()
        self.status.setText(self.t('loading'))
        task = Task(lambda: work(cancel))

        def done(result, error):
            if cancel.is_set() or self.main.closing:
                return
            self.progress.hide()
            self.refresh_button.setEnabled(True)
            apply(result, error)

        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)


class CloudPropertiesDialog(CloudDialog):
    def __init__(self, main, profile):
        super().__init__(main, profile)
        self.setObjectName('cloudLocationProperties')
        self.setWindowTitle(self.t('cloud_location_properties'))
        self.resize(425, 290)
        body = QVBoxLayout(self)
        form = QFormLayout()
        self.setMinimumWidth(360)
        form.addRow(self.t('cloud_location'), _label(profile['name']))
        form.addRow(self.t('cloud_provider'), _label(PROVIDERS[profile['kind']]))
        self.values = {}
        for key in ('cloud_account', 'cloud_total', 'cloud_used', 'cloud_free', 'cloud_status'):
            label = _label(self.t('cloud_unavailable'))
            label.setObjectName(key)
            self.values[key] = label
            form.addRow(self.t(key), label)
        body.addLayout(form)
        body.addWidget(self.progress)
        body.addWidget(self.status)
        body.addStretch()
        row = QHBoxLayout()
        row.addWidget(self.refresh_button)
        row.addStretch()
        row.addWidget(self.close_button)
        body.addLayout(row)
        self.refresh_button.clicked.connect(self.reload)
        self.reload()

    def reload(self):
        for label in self.values.values():
            label.setText(self.t('cloud_unavailable'))
        self.request(lambda cancel: read_properties(self.main, self.profile, cancel), self.show_result)

    def show_result(self, result, error):
        from .ui import human_size
        result = result if error is None else CloudProperties()
        missing = self.t('cloud_unavailable')
        for key in ('total', 'used', 'free'):
            value = getattr(result, key)
            self.values['cloud_' + key].setText(human_size(value) if value is not None else missing)
        self.values['cloud_account'].setText(result.account or missing)
        status = ('cloud_reconfirm' if result.reconfirm_binding else 'cloud_sign_in' if result.repair_login
                  else 'cloud_online' if result.reachable else 'cloud_status_unknown')
        self.values['cloud_status'].setText(self.t(status))
        self.status.setText(self.t('cloud_properties_error') if error else '')


class DirectCloudDialog(CloudDialog):
    """Read-only folder navigation, separate from the mounted file action model."""
    def __init__(self, main, profile, relative=''):
        super().__init__(main, profile)
        self.setObjectName('directCloudListing')
        self.setWindowTitle(f"{self.t('cloud_direct')} · {profile['name']}")
        self.resize(640, 470)
        self.parts = tuple(part for part in relative.split('/') if part and part not in ('.', '..'))
        body = QVBoxLayout(self)
        body.addWidget(_label(self.t('cloud_read_only')))
        self.path = _label()
        body.addWidget(self.path)
        self.files = QListWidget()
        self.files.itemActivated.connect(self.open_folder)
        body.addWidget(self.files, 1)
        body.addWidget(self.progress)
        body.addWidget(self.status)
        row = QHBoxLayout()
        self.up = QPushButton(self.t('cloud_up'))
        self.up.clicked.connect(self.parent_folder)
        row.addWidget(self.up)
        row.addWidget(self.refresh_button)
        row.addStretch()
        row.addWidget(self.close_button)
        body.addLayout(row)
        self.refresh_button.clicked.connect(self.reload)
        self.reload()

    def reload(self):
        from .external_cloud import root_for
        from .online_ui import list_cloud
        self.path.setText('/' + '/'.join(self.parts))
        self.up.setEnabled(bool(self.parts))
        self.files.clear()
        directory = root_for(self.main, self.profile).joinpath(*self.parts)
        self.request(lambda cancel: list_cloud(self.main, self.profile, directory, cancel), self.show_result)

    def parent_folder(self):
        self.parts = self.parts[:-1]
        self.reload()

    def open_folder(self, item):
        name = item.data(Qt.UserRole)
        if name:
            self.parts = (*self.parts, name)
            self.reload()

    def show_result(self, entries, error):
        if error:
            self.status.setText(str(error))
            return
        self.status.setText(getattr(entries, 'warning', '') or self.t('cloud_online'))
        if not entries:
            self.files.addItem(self.t('empty'))
        for entry in sorted(entries, key=lambda item: (not item.directory, item.name.casefold())):
            item = QListWidgetItem(entry.name)
            # Pass only safe, single path components to the existing cloud reader.
            if (entry.directory and '\\' not in entry.name and ':' not in entry.name
                    and entry.name.isprintable() and not entry.name.endswith((' ', '.'))):
                item.setData(Qt.UserRole, entry.name)
            self.files.addItem(item)


def show_winfsp_setup(main, error, retry, *, direct=None):
    from .winfsp import DOWNLOAD, WinFspUnavailable, runtime
    t = main.tr_key
    dialog = QDialog(main)
    dialog.setObjectName('winfspSetup')
    dialog.setAttribute(Qt.WA_DeleteOnClose)
    dialog.setWindowTitle(t('winfsp_setup'))
    dialog.resize(470, 210)
    layout = QVBoxLayout(dialog)
    explain = _label(str(error).split(' / ')[0 if main.language == 'de' else -1])
    layout.addWidget(explain)
    layout.addWidget(_label(t('winfsp_explain')))
    buttons = QDialogButtonBox(QDialogButtonBox.Cancel)
    buttons.button(QDialogButtonBox.Cancel).setText(t('cancel'))
    buttons.rejected.connect(dialog.reject)
    download = buttons.addButton(t('winfsp_download'), QDialogButtonBox.ActionRole)
    download.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(DOWNLOAD)))
    layout.addWidget(buttons)

    def recheck():
        try:
            runtime()
        except WinFspUnavailable as failure:
            explain.setText(str(failure).split(' / ')[0 if main.language == 'de' else -1])
            return
        dialog.accept()
        retry()

    buttons.addButton(t('winfsp_recheck'), QDialogButtonBox.ActionRole).clicked.connect(recheck)
    if direct:
        def open_direct():
            dialog.accept()
            direct()
        layout.addWidget(QLabel(t('winfsp_optional')))
        buttons.addButton(t('cloud_direct'), QDialogButtonBox.ActionRole).clicked.connect(open_direct)
    dialog.open()
    return dialog
