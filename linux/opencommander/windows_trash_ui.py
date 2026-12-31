"""Windows-only deletion choices and receipt-scoped bin."""
from datetime import datetime
from hashlib import sha256
from pathlib import Path
import threading

from PySide6.QtCore import Qt, QUrl, QTimer
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (QAbstractItemView, QCheckBox, QComboBox, QDialog, QDialogButtonBox,
    QHBoxLayout, QLabel, QMenu, QMessageBox, QPushButton, QTreeWidget, QTreeWidgetItem, QVBoxLayout)
from shiboken6 import isValid
import win32file

from .operations import SafetyError
from .windows_recycle import (Plan, local_identity, inspect_tree, lexical_remote_location,
                              empty_helpers, cleanup, process, guard)


def question(parent, de, names):
    title = 'Endgültig löschen?' if de else 'Delete permanently?'
    warning = ('Diese Aktion kann nicht rückgängig gemacht werden.' if de else
               'This action cannot be undone.')
    box = QMessageBox(QMessageBox.Warning, title, warning + '\n\n' + names,
                      QMessageBox.Yes | QMessageBox.No, parent)
    box.button(QMessageBox.Yes).setText('Ja' if de else 'Yes')
    box.button(QMessageBox.No).setText('Nein' if de else 'No')
    box.setTextFormat(Qt.PlainText)
    box.setDefaultButton(QMessageBox.No)
    return box.exec() == QMessageBox.Yes


def preference(identifier):
    return 'deleteMode/' + sha256(identifier.encode()).hexdigest()


def check_location(main, owner, probe):
    """Keep synchronous Windows provider, volume and sync-root calls off the GUI thread."""
    from .ui import Task
    stopped = threading.Event()
    complete = threading.Event()
    result = []

    def work():
        try:
            result.append(probe(stopped))
        except Exception as exc:
            result.append(exc)
        finally:
            complete.set()

    main.start_background(Task(work))
    # Avoid flashing the waiting dialog for ordinary local selections.
    if not complete.wait(.020):
        de = main.language == 'de'
        wait = QDialog(owner)
        wait.setObjectName('deleteLocationCheck')
        wait.setWindowTitle('Löschen' if de else 'Delete')
        layout = QVBoxLayout(wait)
        layout.addWidget(QLabel('Speicherort wird geprüft …' if de else 'Checking location …'))
        cancel = QPushButton('Abbrechen' if de else 'Cancel')
        cancel.clicked.connect(wait.reject)
        layout.addWidget(cancel)
        tick = QTimer(wait)
        tick.timeout.connect(lambda: wait.accept() if complete.is_set() else None)
        tick.start(30)
        QTimer.singleShot(15000, wait, wait.reject)
        try:
            if wait.exec() != QDialog.Accepted or not complete.is_set():
                stopped.set()
                main.status.setText('Prüfung abgebrochen. Nichts gelöscht.' if de else
                                    'Check cancelled. Nothing deleted.')
                return None
        finally:
            tick.stop()
            wait.deleteLater()
    if main.closing or not isValid(owner):
        return None
    if isinstance(result[0], Exception):
        main.status.setText(str(result[0]))
        QMessageBox.information(owner, 'OpenCommander', str(result[0]))
        return None
    return result[0]


def classify(main, owner, entries, permanent):
    from .cloud_trash import provider_for, select, unavailable_message
    def probe(stopped):
        providers = []
        for entry in entries:
            if stopped.is_set():
                return
            providers.append(provider_for(main, entry.path))
        if not any(providers) or permanent:
            return providers, None
        if not all(providers):
            raise SafetyError(unavailable_message())
        return providers, [(select(main, entry), entry) for entry in entries]
    return check_location(main, owner, probe)


def choose(main, owner, paths, permanent=False):
    from .ui import Task, human_size
    de = main.language == 'de'
    title = 'Löschen' if de else 'Delete'
    names = main.file_confirmation_names(paths, full=True)
    try:
        for path in paths:
            guard(path)
        remote = check_location(main, owner, lambda _: [lexical_remote_location(p) for p in paths])
        if remote is None:
            return None
        if any(remote):
            if permanent or not all(remote):
                raise SafetyError('Nur getrennt in den Papierkorb legen / Use trash separately for each location')
            return ((paths, None) if QMessageBox.question(owner, 'OpenCommander-Papierkorb' if de else
                    'OpenCommander Trash', main.trash_confirmation(paths), QMessageBox.Yes | QMessageBox.No,
                    QMessageBox.No) == QMessageBox.Yes else None)
        def identify(stopped):
            identities = []
            for path in paths:
                if stopped.is_set():
                    return
                identities.append(local_identity(path))
            return identities, all(win32file.GetDriveType(p.anchor) == 3 for p in paths)
        checked = check_location(main, owner, identify)
        if not checked:
            return None
        identities, fixed = checked
    except Exception as error:
        QMessageBox.warning(owner, title, str(error))
        return None

    key = preference(identities[0][0]) if len({item[0] for item in identities}) == 1 else None
    dialog = QDialog(owner)
    dialog.setObjectName('deleteChoice')
    dialog.setWindowTitle(title)
    dialog.setMinimumWidth(490)
    layout = QVBoxLayout(dialog)
    details = QLabel(main.file_confirmation_names(paths) + '\n' + str(paths[0].parent))
    details.setTextFormat(Qt.PlainText)
    details.setWordWrap(True)
    details.setAccessibleDescription(names)
    details.setTextInteractionFlags(Qt.TextSelectableByMouse)
    details.setToolTip(names)
    layout.addWidget(details)
    size = QLabel('Grösse wird ermittelt …' if de else 'Calculating size …')
    size.setWordWrap(True)
    size.setTextFormat(Qt.PlainText)
    layout.addWidget(size)
    options = QComboBox()
    if fixed:
        options.addItem('Windows-Papierkorb' if de else 'Windows Recycle Bin', 'recycle')
    else:
        options.addItem('OpenCommander-Papierkorb' if de else 'OpenCommander Trash', 'private')
    options.addItem('Endgültig löschen' if de else 'Delete permanently', 'permanent')
    remember = QCheckBox('Auswahl für dieses Laufwerk merken' if de else 'Remember choice for this drive')
    remember.setVisible(bool(key) and not permanent)
    if key and not permanent:
        selected = options.findData(main.settings.value(key, ''))
        if selected >= 0:
            options.setCurrentIndex(selected)
            remember.setChecked(True)
    if permanent:
        options.setCurrentIndex(1)
        options.setEnabled(False)
    layout.addWidget(options)
    layout.addWidget(remember)
    buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
    ok = buttons.button(QDialogButtonBox.Ok)
    ok.setEnabled(False)
    ok.setText('Weiter' if de else 'Continue')
    buttons.button(QDialogButtonBox.Cancel).setText('Abbrechen' if de else 'Cancel')
    buttons.button(QDialogButtonBox.Cancel).setDefault(True)
    buttons.accepted.connect(dialog.accept)
    buttons.rejected.connect(dialog.reject)
    layout.addWidget(buttons)
    stopped = threading.Event()
    trees = []

    def check():
        if stopped.is_set():
            raise SafetyError('Cancelled')

    def ready(value, error):
        if stopped.is_set() or not isValid(dialog):
            return
        if error:
            size.setText(str(error))
        else:
            trees.extend(value)
            size.setText(f'{len(paths)} · {human_size(sum(row[0] for row in trees))}')
            ok.setEnabled(True)

    task = Task(lambda: [inspect_tree(path, check) for path in paths])
    task.signals.result.connect(ready, Qt.QueuedConnection)
    main.start_background(task)
    try:
        if dialog.exec() != QDialog.Accepted or len(trees) != len(paths):
            return None
        mode = options.currentData()
        if mode == 'permanent' and not question(owner, de, names):
            return None
        if key and not permanent:
            if remember.isChecked():
                main.settings.setValue(key, mode)
            else:
                main.settings.remove(key)
        return paths, Plan(tuple(paths), identities, mode, trees)
    finally:
        stopped.set()
        dialog.deleteLater()


class TrashDialog(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.de = de = main.language == 'de'
        self.setWindowTitle('Papierkorb' if de else 'Trash')
        self.resize(1060, 520)
        layout = QVBoxLayout(self)
        note = QLabel('Nur Löschungen aus diesem OpenCommander-Profil. Online-Dateien beim Anbieter wiederherstellen.'
                      if de else 'Only removals in this OpenCommander profile. Restore online files with their provider.')
        note.setWordWrap(True)
        layout.addWidget(note)
        self.items = QTreeWidget()
        self.items.setSelectionMode(QAbstractItemView.ExtendedSelection)
        self.items.setHeaderLabels(['Name', 'Ursprung' if de else 'Original path',
                                    'Gelöscht am' if de else 'Deleted on', 'Grösse' if de else 'Size',
                                    'Speicherort' if de else 'Location'])
        for i, width in enumerate((190, 340, 165, 105)):
            self.items.setColumnWidth(i, width)
        self.items.setAlternatingRowColors(True)
        self.items.setSortingEnabled(True)
        self.items.sortItems(2, Qt.DescendingOrder)
        layout.addWidget(self.items)
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.PlainText)
        layout.addWidget(self.status)
        for group in [
            [('Wiederherstellen' if de else 'Restore', lambda: self.change(False)),
             ('Endgültig löschen' if de else 'Delete permanently', lambda: self.change(True)),
             ('Angezeigte Einträge leeren' if de else 'Empty listed items', lambda: self.change(True, True))],
            [('Datenträger bereinigen' if de else 'Clean up drive', self.clean),
             ('Aktualisieren' if de else 'Refresh', self.refresh)]]:
            line = QHBoxLayout()
            layout.addLayout(line)
            for label, callback in group:
                button = QPushButton(label)
                button.setAutoDefault(False)
                button.clicked.connect(callback)
                line.addWidget(button)
        web = QPushButton('Online-Papierkörbe' if de else 'Online trash')
        menu = QMenu(web)
        for name, link in [('Google Drive', 'https://drive.google.com/drive/trash'),
                           ('OneDrive', 'https://onedrive.live.com/recycle'),
                           ('Dropbox', 'https://www.dropbox.com/deleted_files'),
                           ('iCloud Drive', 'https://www.icloud.com/iclouddrive/#/recently_deleted'),
                           ('pCloud', 'https://my.pcloud.com/#page=trash')]:
            menu.addAction(name, lambda checked=False, url=link: QDesktopServices.openUrl(QUrl(url)))
        web.setMenu(menu)
        line.addWidget(web)
        main.operation_finished.connect(self.done_operation)

    def refresh(self):
        from .ui import human_size
        self.items.clear()
        total = unknown = 0
        for op in reversed(self.main.engine.history):
            if op['label'] != 'trash' or op.get('undone'):
                continue
            for r in op['records']:
                if r.get('reverted'):
                    continue
                source, dest = r['source'], r['destination']
                location = 'Windows' if r.get('windows_bin') else 'OpenCommander'
                size = r.get('logical_size')
                total += size or 0
                unknown += size is None
                item = QTreeWidgetItem([Path(source).name, source,
                    datetime.fromtimestamp(op['time']).strftime('%Y-%m-%d %H:%M:%S'),
                    human_size(size) if size is not None else '—', location + ' · ' + Path(source).drive])
                item.setData(0, Qt.UserRole, (op['id'], source, dest))
                item.setToolTip(4, dest)
                item.setToolTip(1, source)
                self.items.addTopLevelItem(item)
        self.status.setText(f'{self.items.topLevelItemCount()}  ·  {human_size(total)}' +
                            (f'  +  {unknown} × ?' if unknown else ''))

    def restore(self):
        self.change(False)

    def change(self, purge, all_items=False):
        if self.main.busy:
            return
        items = ([self.items.topLevelItem(i) for i in range(self.items.topLevelItemCount())]
                 if all_items else self.items.selectedItems())
        rows = [tuple(item.data(0, Qt.UserRole)) for item in items]
        if not rows:
            self.status.setText(self.main.tr_key('no_selection'))
            return
        if purge and not question(self, self.de, f'{len(rows)}\n' + '\n'.join(r[1] for r in rows[:8])):
            return
        self.main.run_operation(lambda: process(self.main.engine, rows, purge))

    def clean(self):
        if self.main.busy:
            return
        def confirm(rows):
            if not self.isVisible():
                return
            if not rows:
                self.status.setText('Keine leeren Hilfsordner.' if self.de else 'No empty helper folders.')
                return
            text = ('Geprüfte leere Hilfsordner entfernen?' if self.de else 'Remove verified empty helper folders?')
            if QMessageBox.question(self, self.windowTitle(), f'{text} ({len(rows)})\n' +
                                    '\n'.join(row['path'] for row in rows[:5]),
                                    QMessageBox.Yes | QMessageBox.No, QMessageBox.No) == QMessageBox.Yes:
                self.main.run_operation(lambda: cleanup(self.main.engine, rows))
        self.main.run_readonly(lambda: empty_helpers(self.main.engine), confirm)

    def done_operation(self, error):
        self.refresh()
        if error:
            self.status.setText(str(error))
