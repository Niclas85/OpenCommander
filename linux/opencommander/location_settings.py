import os
from pathlib import Path
from PySide6.QtCore import Qt
from PySide6.QtGui import QAction, QKeySequence
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QTableWidget,
    QTableWidgetItem, QPushButton, QLabel, QFileDialog, QComboBox, QCheckBox,
    QAbstractItemView, QHeaderView, QInputDialog, QMessageBox, QLineEdit)

from .location_preferences import location_identity, smb_location, smb_name


class LocationSettingsDialog(QDialog):
    def __init__(self, main, locations):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowModality(Qt.NonModal)
        self.main = main
        self.de = main.language == 'de'
        self.setWindowTitle('Einstellungen / Orte' if self.de else 'Settings / Locations')
        self.resize(720, 420)
        self.rows = []
        layout = QVBoxLayout(self)
        language_row = QHBoxLayout()
        self.language_label = QLabel('Sprache' if self.de else 'Language')
        language_row.addWidget(self.language_label)
        self.language_combo = QComboBox()
        self.language_combo.setObjectName('SettingsLanguageDropdown')
        self.language_combo.addItem('Deutsch', 'de')
        self.language_combo.addItem('English', 'en')
        self.language_combo.setCurrentIndex(0 if self.de else 1)
        self.language_combo.currentIndexChanged.connect(self.change_language)
        language_row.addWidget(self.language_combo)
        language_row.addStretch()
        layout.addLayout(language_row)
        self.theme_checkbox = QCheckBox()
        self.theme_checkbox.setChecked(main.dark)
        self.theme_checkbox.toggled.connect(lambda checked: main.toggle_theme() if checked != main.dark else None)
        layout.addWidget(self.theme_checkbox)
        self.search = QLineEdit()
        layout.addWidget(self.search)
        self.table = QTableWidget(0, 3)
        self.table.setSelectionBehavior(QAbstractItemView.SelectRows)
        self.table.setSelectionMode(QAbstractItemView.SingleSelection)
        self.table.horizontalHeader().setSectionResizeMode(0, QHeaderView.ResizeToContents)
        self.table.horizontalHeader().setSectionResizeMode(2, QHeaderView.Stretch)
        self.table.setColumnWidth(1, 190)
        self.search.textChanged.connect(self.filter_locations)
        self.search.returnPressed.connect(self.table.setFocus)
        self.table.setHorizontalHeaderLabels(['Sichtbar', 'Name', 'Pfad'] if self.de else ['Visible', 'Name', 'Path'])
        layout.addWidget(self.table)
        self.help_label = QLabel()
        layout.addWidget(self.help_label)
        buttons = QHBoxLayout()
        self.buttons = []
        for title, callback in [('Ordner hinzufügen…' if self.de else 'Add folder…', self.add_folder),
                                ('Nur Verknüpfung entfernen' if self.de else 'Remove shortcut only', self.remove),
                                ('Fertig' if self.de else 'Done', self.accept)]:
            button = QPushButton(title)
            button.clicked.connect(callback)
            self.buttons.append(button)
            buttons.addWidget(button)
        layout.addLayout(buttons)
        self.smb_button = QPushButton()
        self.smb_button.clicked.connect(self.add_smb)
        self.smb_edit_button = QPushButton()
        self.smb_edit_button.clicked.connect(self.edit_smb)
        if os.name != 'nt':
            smb_actions = QHBoxLayout()
            smb_actions.addWidget(self.smb_button)
            smb_actions.addWidget(self.smb_edit_button)
            layout.addLayout(smb_actions)
        else:
            self.smb_button.hide()
            self.smb_edit_button.hide()
        self.online_button = QPushButton()
        self.online_button.clicked.connect(lambda: (self.accept(), main.online_locations()))
        layout.addWidget(self.online_button)
        self.connections_button = QPushButton()
        self.connections_button.clicked.connect(lambda: (self.accept(), main.connections()))
        layout.addWidget(self.connections_button)
        if os.name != 'nt':
            from .desktop import show_default_manager
            self.default_manager_button = QPushButton()
            self.default_manager_button.setObjectName('DefaultManagerSettings')
            self.default_manager_button.clicked.connect(lambda: (self.accept(), show_default_manager(main)))
            layout.addWidget(self.default_manager_button)
        for sequence, callback, widget in [('Ctrl+F', self.search.setFocus, self),
                                            ('Ctrl+N', self.add_folder, self),
                                            ('Esc', self.leave_search, self.search),
                                            ('Space', self.toggle_selected_visibility, self.table),
                                            ('Delete', self.remove, self.table)]:
            action = QAction(widget)
            action.setShortcut(QKeySequence(sequence))
            if widget is not self:
                action.setShortcutContext(Qt.WidgetShortcut)
            action.triggered.connect(callback)
            widget.addAction(action)
        self.reload_locations(locations)
        self.retranslate()
        self.table.itemChanged.connect(self.save)
        self.table.itemSelectionChanged.connect(self.update_remove)
        self.update_remove()

    def change_language(self):
        self.main.change_language(self.language_combo.currentData())
        self.de = self.main.language == 'de'
        self.retranslate()

    def keyPressEvent(self, event):
        if event.key() in (Qt.Key_Return, Qt.Key_Enter) and self.focusWidget() in (self.search, self.table):
            event.accept()
            return
        super().keyPressEvent(event)

    def retranslate(self):
        self.setWindowTitle('Einstellungen / Orte' if self.de else 'Settings / Locations')
        self.language_label.setText('Sprache' if self.de else 'Language')
        self.theme_checkbox.setText('Dunkles Erscheinungsbild' if self.de else 'Dark appearance')
        self.search.setPlaceholderText('Orte filtern …' if self.de else 'Filter locations …')
        self.search.setAccessibleName('Orte filtern' if self.de else 'Filter locations')
        self.smb_button.setText('SMB-Ort hinzufügen …' if self.de else 'Add SMB location …')
        self.smb_edit_button.setText('SMB-Adresse ändern …' if self.de else 'Edit SMB address …')
        self.online_button.setText('Online-Orte verwalten …' if self.de else 'Manage online locations …')
        self.connections_button.setText('Verbindungen verwalten …' if self.de else 'Manage connections …')
        if hasattr(self, 'default_manager_button'):
            self.default_manager_button.setText('Standard-Dateimanager …' if self.de else 'Default file manager …')
        self.table.setHorizontalHeaderLabels(['Sichtbar', 'Name', 'Pfad'] if self.de else ['Visible', 'Name', 'Path'])
        self.help_label.setText('Orte oben durch Ziehen oder per Rechtsklick umsortieren.\n'
                               'Nur Verknüpfungen werden geändert; Dateien bleiben erhalten.' if self.de
                               else 'Reorder places in the top bar by dragging or right-clicking.\n'
                               'Only shortcuts are changed; files are preserved.')
        titles = ['Ordner hinzufügen…', 'Nur Verknüpfung entfernen', 'Fertig'] if self.de else ['Add folder…', 'Remove shortcut only', 'Done']
        for button, title in zip(self.buttons, titles):
            button.setText(title)
        self.update_remove()

    def update_remove(self):
        index = self.selected_row()
        removable = 0 <= index < len(self.rows) and self.rows[index]['custom']
        self.smb_edit_button.setEnabled(removable and self.rows[index]['path'].startswith('smb://'))
        self.buttons[1].setEnabled(removable)
        self.buttons[1].setToolTip(('Selbst hinzugefügte Verknüpfung entfernen; Dateien bleiben erhalten.' if removable else
                                   'Nur selbst hinzugefügte Orte sind entfernbar. Andere Orte über „Sichtbar“ ausblenden.') if self.de else
                                  ('Remove this custom shortcut; files are preserved.' if removable else
                                   'Only custom locations can be removed. Hide other locations using Visible.'))

    def selected_row(self):
        index = self.table.currentRow()
        return index if 0 <= index < len(self.rows) and not self.table.isRowHidden(index) else -1

    def leave_search(self):
        self.search.clear()
        self.table.setFocus()

    def toggle_selected_visibility(self):
        index = self.selected_row()
        if index >= 0:
            item = self.table.item(index, 0)
            item.setCheckState(Qt.Unchecked if item.checkState() == Qt.Checked else Qt.Checked)

    def filter_locations(self):
        terms = self.search.text().casefold().split()
        first = -1
        for index, row in enumerate(self.rows):
            value = (row['name'] + ' ' + row['path']).casefold()
            hidden = not all(term in value for term in terms)
            self.table.setRowHidden(index, hidden)
            if first < 0 and not hidden:
                first = index
        if self.selected_row() < 0 and first >= 0:
            self.table.selectRow(first)
        self.update_remove()

    def refresh(self):
        self.table.blockSignals(True)
        self.table.setRowCount(len(self.rows))
        for index, row in enumerate(self.rows):
            visible = QTableWidgetItem()
            visible.setFlags(Qt.ItemIsEnabled | Qt.ItemIsSelectable | Qt.ItemIsUserCheckable)
            visible.setCheckState(Qt.Checked if row['enabled'] else Qt.Unchecked)
            path = QTableWidgetItem(row['path'])
            path.setToolTip(row['path'])
            path.setFlags(Qt.ItemIsEnabled | Qt.ItemIsSelectable)
            self.table.setItem(index, 0, visible)
            self.table.setItem(index, 1, QTableWidgetItem(row['name']))
            self.table.setItem(index, 2, path)
        self.table.blockSignals(False)
        self.filter_locations()

    def save(self, *args):
        for index, row in enumerate(self.rows):
            row['enabled'] = self.table.item(index, 0).checkState() == Qt.Checked
            row['name'] = self.table.item(index, 1).text().strip() or row['path']
        self.main.save_location_preferences(self.rows, source=self)
        self.filter_locations()

    def select_path(self, path):
        index = next((index for index, row in enumerate(self.rows) if row['path'] == path), -1)
        if index >= 0:
            if self.table.isRowHidden(index):
                self.search.clear()
            self.table.selectRow(index)
        return index >= 0

    def reload_locations(self, locations):
        previous = self.selected_row()
        selected = self.rows[previous]['path'] if 0 <= previous < len(self.rows) else None
        self.rows = [dict(row) for row in self.main.location_preferences]
        known = {row['path'] for row in self.rows}
        for name, path in locations:
            path = str(path)
            if path not in known:
                self.rows.append(dict(name=name, path=path, enabled=True, custom=False))
                known.add(path)
        self.refresh()
        self.select_path(selected)

    def add_folder(self):
        path = QFileDialog.getExistingDirectory(self, 'Ordner hinzufügen' if self.de else 'Add folder')
        if path and not any(row['path'] == path for row in self.rows):
            self.rows.append(dict(name=Path(path).name or path, path=path, enabled=True, custom=True))
            self.refresh(); self.save()

    def remove(self):
        index = self.selected_row()
        if index >= 0 and self.rows[index]['custom']:
            self.rows.pop(index)
            self.refresh(); self.save()

    def add_smb(self):
        uri = self.smb_address_dialog()
        if uri is None:
            return
        existing = next((row for row in self.rows if location_identity(row['path']) == location_identity(uri)), None)
        if existing:
            self.select_path(existing['path'])
            return
        self.rows.append(dict(name=smb_name(uri), path=uri, enabled=True, custom=True))
        self.refresh()
        self.save()
        self.table.selectRow(len(self.rows) - 1)

    def edit_smb(self):
        index = self.selected_row()
        if not 0 <= index < len(self.rows):
            return
        old_path = self.rows[index]['path']
        if not old_path.startswith('smb://'):
            return
        uri = self.smb_address_dialog(old_path)
        if uri is None or uri == old_path:
            return
        # A background connection may have refreshed the table during the prompt.
        selected = next((row for row in self.rows if row['path'] == old_path), None)
        if selected is None:
            return
        identity = location_identity(uri)
        if any(row is not selected and location_identity(row['path']) == identity for row in self.rows):
            QMessageBox.warning(self, 'SMB', 'Dieser Ort ist bereits gespeichert.' if self.de else 'This location is already saved.')
            return
        if selected['name'] == smb_name(old_path):
            selected['name'] = smb_name(uri)
        selected['path'] = uri
        selected.pop('smb_account', None)
        self.refresh()
        self.save()
        self.select_path(uri)

    def smb_address_dialog(self, initial=''):
        address, accepted = QInputDialog.getText(
            self, 'SMB', 'Server oder Freigabe (nas.local/Public)' if self.de else
            'Server or share (nas.local/Public)', text=initial)
        if not accepted:
            return None
        uri = smb_location(address)
        if not uri:
            QMessageBox.warning(self, 'SMB', 'Gib eine gültige SMB-Adresse ein.' if self.de else 'Enter a valid SMB address.')
        return uri
