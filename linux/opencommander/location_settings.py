import os
from pathlib import Path
from PySide6.QtCore import Qt, QMimeData
from PySide6.QtGui import QAction, QDrag, QKeySequence
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QTableWidget,
    QTableWidgetItem, QPushButton, QLabel, QFileDialog, QComboBox, QCheckBox,
    QAbstractItemView, QHeaderView, QInputDialog, QMessageBox, QLineEdit, QRubberBand)
from shiboken6 import isValid

from .controls import ActionRow, size_desktop_dialog
from .i18n import language_choices
from .location_preferences import location_identity, location_path, smb_location, smb_name
from .places_ui import PLACE_MIME, ordered_places


class LocationOrderTable(QTableWidget):
    def __init__(self, dialog):
        super().__init__(0, 3, dialog)
        self.dialog = dialog
        self.drag_path = None
        self.setDragDropMode(QAbstractItemView.DragDrop)
        self.setDropIndicatorShown(False)
        self.marker = QRubberBand(QRubberBand.Line, self.viewport())
        self.marker.setAttribute(Qt.WA_TransparentForMouseEvents)

    def startDrag(self, _actions):
        row = self.dialog.selected_row()
        if row < 0 or self.dialog.search.text().strip():
            return
        self.drag_path = self.dialog.rows[row]['path']
        mime = QMimeData()
        mime.setData(PLACE_MIME, os.fsencode(self.drag_path))
        drag = QDrag(self)
        drag.setMimeData(mime)
        rect = self.visualItemRect(self.item(row, 0)).united(self.visualItemRect(self.item(row, 2)))
        rect = rect.intersected(self.viewport().rect())
        if rect.isValid():
            drag.setPixmap(self.viewport().grab(rect))
        try:
            drag.exec(Qt.MoveAction)
        finally:
            self.drag_path = None
            if isValid(self):
                self.marker.hide()

    def accepts_order(self, event):
        return (event.source() is self and self.drag_path is not None and not self.dialog.search.text().strip() and
                event.mimeData().hasFormat(PLACE_MIME) and bytes(event.mimeData().data(PLACE_MIME)) == os.fsencode(self.drag_path))

    def dragEnterEvent(self, event):
        if self.accepts_order(event):
            event.setDropAction(Qt.MoveAction)
            event.accept()
        else:
            event.ignore()

    def dragMoveEvent(self, event):
        self.marker.hide()
        if not self.accepts_order(event):
            event.ignore()
            return
        super().dragMoveEvent(event)
        point = event.position().toPoint()
        index = self.indexAt(point)
        if index.isValid():
            rect = self.visualRect(index)
            y = rect.top() if point.y() < rect.center().y() else rect.bottom()
            self.marker.setGeometry(0, y, self.viewport().width(), 3)
            self.marker.show()
            self.marker.raise_()
        event.setDropAction(Qt.MoveAction)
        event.accept()

    def dragLeaveEvent(self, event):
        self.marker.hide()
        super().dragLeaveEvent(event)

    def dropEvent(self, event):
        self.marker.hide()
        point = event.position().toPoint()
        index = self.indexAt(point)
        if self.accepts_order(event) and index.isValid():
            before = point.y() < self.visualRect(index).center().y()
            if self.dialog.reorder_location(self.drag_path, index.row(), before):
                event.setDropAction(Qt.MoveAction)
                event.accept()
                return
        event.ignore()


class LocationSettingsDialog(QDialog):
    def __init__(self, main, locations):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowModality(Qt.NonModal)
        self.main = main
        self.de = main.language == 'de'
        size_desktop_dialog(self, 720, 520)
        self.rows = []
        layout = QVBoxLayout(self)
        language_row = QHBoxLayout()
        self.language_label = QLabel()
        language_row.addWidget(self.language_label)
        self.language_combo = QComboBox()
        self.language_combo.setObjectName('SettingsLanguageDropdown')
        self.language_label.setBuddy(self.language_combo)
        self.language_combo.addItem('', '')
        for code, name in language_choices():
            self.language_combo.addItem(name, code)
        self.language_combo.setCurrentIndex(self.language_combo.findData(main.language_preference))
        self.language_combo.currentIndexChanged.connect(self.change_language)
        language_row.addWidget(self.language_combo)
        language_row.addStretch()
        self.theme_checkbox = QCheckBox()
        self.theme_checkbox.setChecked(main.dark)
        self.theme_checkbox.toggled.connect(lambda checked: main.toggle_theme() if checked != main.dark else None)
        language_row.addWidget(self.theme_checkbox)
        layout.addLayout(language_row)
        self.places_heading = QLabel()
        self.places_heading.setObjectName('placesHeading')
        layout.addWidget(self.places_heading)
        self.search = QLineEdit()
        layout.addWidget(self.search)
        self.table = LocationOrderTable(self)
        self.table.setObjectName('locationOrderTable')
        self.table.verticalHeader().hide()
        self.places_heading.setBuddy(self.table)
        self.table.setSelectionBehavior(QAbstractItemView.SelectRows)
        self.table.setSelectionMode(QAbstractItemView.SingleSelection)
        self.table.horizontalHeader().setSectionResizeMode(0, QHeaderView.ResizeToContents)
        self.table.horizontalHeader().setSectionResizeMode(2, QHeaderView.Stretch)
        self.table.setColumnWidth(1, 190)
        self.search.textChanged.connect(self.filter_locations)
        self.search.returnPressed.connect(self.table.setFocus)
        layout.addWidget(self.table, 1)
        self.help_label = QLabel()
        self.help_label.setWordWrap(True)
        layout.addWidget(self.help_label)
        buttons = ActionRow()
        self.buttons = []
        for callback in (self.add_folder, self.remove, self.accept):
            button = QPushButton()
            button.clicked.connect(callback)
            self.buttons.append(button)
            buttons.addWidget(button)
        layout.addLayout(buttons)
        self.smb_button = QPushButton()
        self.smb_button.clicked.connect(self.add_smb)
        self.smb_edit_button = QPushButton()
        self.smb_edit_button.clicked.connect(self.edit_smb)
        management_actions = ActionRow()
        if os.name != 'nt':
            management_actions.addWidget(self.smb_button)
            management_actions.addWidget(self.smb_edit_button)
        else:
            self.smb_button.hide()
            self.smb_edit_button.hide()
        self.online_button = QPushButton()
        self.online_button.clicked.connect(lambda: (self.accept(), main.online_locations()))
        management_actions.addWidget(self.online_button)
        self.connections_button = QPushButton()
        self.connections_button.clicked.connect(lambda: (self.accept(), main.connections()))
        management_actions.addWidget(self.connections_button)
        if os.name != 'nt':
            from .desktop import show_default_manager
            self.default_manager_button = QPushButton()
            self.default_manager_button.setObjectName('DefaultManagerSettings')
            self.default_manager_button.clicked.connect(lambda: (self.accept(), show_default_manager(main)))
            management_actions.addWidget(self.default_manager_button)
        layout.addLayout(management_actions)
        for sequence, callback, widget in [('Ctrl+F', self.search.setFocus, self),
                                            ('Ctrl+N', self.add_folder, self),
                                            ('Esc', self.leave_search, self.search),
                                            ('Space', self.toggle_selected_visibility, self.table),
                                            ('Alt+Up', lambda: self.move_selected(-1), self.table),
                                            ('Alt+Down', lambda: self.move_selected(1), self.table),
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
        tr = self.main.tr_key
        self.setLayoutDirection(self.main.layoutDirection())
        self.setWindowTitle(tr('location_settings'))
        self.language_label.setText(tr('settings_language'))
        self.language_combo.setItemText(self.language_combo.findData(''), tr('language_system'))
        self.theme_checkbox.setText(tr('settings_dark'))
        self.search.setPlaceholderText(tr('settings_filter_places'))
        self.search.setAccessibleName(tr('settings_filter_places').rstrip(' …'))
        if self.main.language in ('en', 'de'):
            self.smb_button.setText(tr('settings_add_smb'))
            self.smb_edit_button.setText(tr('settings_edit_smb'))
        else:
            self.smb_button.setText(f"{tr('settings_add_place').rstrip(' …')} (SMB)…")
            self.smb_edit_button.setText(f"{tr('settings_edit_place').rstrip(' …')} (SMB)…")
        self.online_button.setText(tr('settings_manage_online'))
        self.connections_button.setText(tr('settings_manage_connections'))
        if hasattr(self, 'default_manager_button'):
            self.default_manager_button.setText(tr('settings_default_manager'))
        self.table.setHorizontalHeaderLabels([tr(key) for key in ('visible', 'name', 'settings_path')])
        self.help_label.setText(tr('settings_reorder'))
        self.update_places_heading()
        for button, key in zip(self.buttons, ('settings_add_folder', 'settings_remove_shortcut', 'settings_close')):
            button.setText(tr(key))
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

    def update_places_heading(self):
        title = self.main.tr_key('places_bar').rstrip(' :：')
        self.places_heading.setText(f'{title} ({sum(row["enabled"] for row in self.rows)} / {len(self.rows)})')

    def move_selected(self, offset):
        row = self.selected_row()
        if row >= 0:
            self.reorder_location(self.rows[row]['path'], row + offset, before=offset < 0)

    def reorder_location(self, path, target, before):
        if self.search.text().strip() or not 0 <= target < len(self.rows):
            return False
        source = next((index for index, row in enumerate(self.rows) if row['path'] == path), -1)
        if source < 0 or source == target:
            return False
        insertion = target + (not before) - (source < target)
        if insertion == source:
            return False
        self.rows.insert(insertion, self.rows.pop(source))
        self.main.save_place_order([self.main.place_key(row['path']) for row in self.rows], source=self)
        self.main.update_places()
        self.refresh()
        self.select_path(path)
        self.table.scrollToItem(self.table.item(insertion, 1))
        return True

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
        self.table.setDragEnabled(not terms)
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
            visible.setFlags(Qt.ItemIsEnabled | Qt.ItemIsSelectable | Qt.ItemIsUserCheckable | Qt.ItemIsDragEnabled)
            visible.setCheckState(Qt.Checked if row['enabled'] else Qt.Unchecked)
            path = QTableWidgetItem(row['path'])
            path.setToolTip(row['path'])
            path.setFlags(Qt.ItemIsEnabled | Qt.ItemIsSelectable | Qt.ItemIsDragEnabled)
            self.table.setItem(index, 0, visible)
            self.table.setItem(index, 1, QTableWidgetItem(row['name']))
            self.table.setItem(index, 2, path)
        self.table.blockSignals(False)
        self.update_places_heading()
        self.filter_locations()

    def save(self, *args):
        for index, row in enumerate(self.rows):
            row['enabled'] = self.table.item(index, 0).checkState() == Qt.Checked
            row['name'] = self.table.item(index, 1).text().strip() or row['path']
        self.main.save_location_preferences(self.rows, source=self)
        self.update_places_heading()
        self.filter_locations()

    def select_path(self, path, *, reveal=True):
        index = next((index for index, row in enumerate(self.rows) if row['path'] == path), -1)
        if index >= 0:
            if self.table.isRowHidden(index):
                if not reveal:
                    return False
                self.search.clear()
            self.table.selectRow(index)
        return index >= 0

    def reload_locations(self, locations):
        previous = self.selected_row()
        selected = self.rows[previous]['path'] if 0 <= previous < len(self.rows) else None
        missing = {location_identity(row['path']): dict(row) for row in self.main.location_preferences}
        rows, seen = [], set()
        for name, path in locations:
            path = location_path(str(path))
            key = location_identity(path)
            if path is None or key in seen:
                continue
            row = missing.pop(key, dict(name=name, path=path, enabled=True, custom=False))
            rows.append(row)
            seen.add(key)
        rows.extend(missing.values())
        self.rows = [item['row'] for item in ordered_places(
            [dict(key=self.main.place_key(row['path']), row=row) for row in rows], self.main.place_order)]
        self.refresh()
        # A background rescan may change a mount label. Keep the user's
        # filter and the visible selection chosen by filter_locations().
        self.select_path(selected, reveal=False)

    def add_folder(self):
        title = self.main.tr_key('settings_add_folder').rstrip(' …')
        path = QFileDialog.getExistingDirectory(self, title)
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
        keep_account = identity == location_identity(old_path)
        if not keep_account and (account := selected.get('smb_account')):
            prompt = ('Gespeicherten Benutzernamen und die Domäne für die neue SMB-Adresse übernehmen?'
                      if self.de else 'Keep the saved username and domain for the new SMB address?')
            choice = QMessageBox.question(self, 'SMB', prompt,
                                          QMessageBox.Yes | QMessageBox.No | QMessageBox.Cancel, QMessageBox.No)
            if choice == QMessageBox.Cancel:
                return
            keep_account = choice == QMessageBox.Yes
            selected = next((row for row in self.rows if row['path'] == old_path), None)
            if selected is None or selected.get('smb_account') != account:
                return
        if any(row is not selected and location_identity(row['path']) == identity for row in self.rows):
            QMessageBox.warning(self, 'SMB', 'Dieser Ort ist bereits gespeichert.' if self.de else 'This location is already saved.')
            return
        if selected['name'] == smb_name(old_path):
            selected['name'] = smb_name(uri)
        selected['path'] = uri
        if not keep_account:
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
