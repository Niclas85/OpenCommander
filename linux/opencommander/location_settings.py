import json
from pathlib import Path
from PySide6.QtCore import Qt
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QTableWidget,
    QTableWidgetItem, QPushButton, QLabel, QFileDialog, QComboBox, QCheckBox,
    QAbstractItemView, QHeaderView)
from .controls import fit_to_work_area


class LocationSettingsDialog(QDialog):
    def __init__(self, main, locations):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowModality(Qt.NonModal)
        self.main = main
        self.rows = [dict(row) for row in main.location_preferences]
        self.de = main.language == 'de'
        self.setWindowTitle('Einstellungen / Orte' if self.de else 'Settings / Locations')
        self.resize(720, 420)
        for name, path in locations:
            path = str(path)
            if not any(row['path'] == path for row in self.rows):
                self.rows.append(dict(name=name, path=path, enabled=True, custom=False))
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
        self.table = QTableWidget(0, 3)
        self.table.setTabKeyNavigation(False)
        self.table.setSelectionBehavior(QAbstractItemView.SelectRows)
        self.table.setSelectionMode(QAbstractItemView.SingleSelection)
        self.table.horizontalHeader().setSectionResizeMode(0, QHeaderView.ResizeToContents)
        self.table.horizontalHeader().setSectionResizeMode(2, QHeaderView.Stretch)
        self.table.setColumnWidth(1, 190)
        self.table.setHorizontalHeaderLabels(['Sichtbar', 'Name', 'Pfad'] if self.de else ['Visible', 'Name', 'Path'])
        layout.addWidget(self.table)
        self.help_label = QLabel()
        self.help_label.setWordWrap(True)
        layout.addWidget(self.help_label)
        buttons = QHBoxLayout()
        self.buttons = []
        for callback in (self.add_folder, self.remove, self.accept):
            button = QPushButton()
            button.clicked.connect(callback)
            self.buttons.append(button)
            buttons.addWidget(button)
        layout.addLayout(buttons)
        self.online_button = QPushButton()
        self.online_button.clicked.connect(lambda: (self.accept(), main.online_locations(new_connection=True)))
        layout.addWidget(self.online_button)
        self.connections_button = QPushButton()
        self.connections_button.clicked.connect(lambda: (self.accept(), main.connections()))
        layout.addWidget(self.connections_button)
        self.retranslate()
        self.refresh()
        self.table.itemChanged.connect(self.save)
        self.table.itemSelectionChanged.connect(self.update_remove)
        self.update_remove()

    def change_language(self):
        self.main.change_language(self.language_combo.currentData())
        self.de = self.main.language == 'de'
        self.retranslate()
        fit_to_work_area(self)

    def retranslate(self):
        self.setWindowTitle('Einstellungen / Orte' if self.de else 'Settings / Locations')
        self.language_label.setText('Sprache' if self.de else 'Language')
        self.theme_checkbox.setText('Dunkles Erscheinungsbild' if self.de else 'Dark appearance')
        self.online_button.setText('Online-Orte verwalten …' if self.de else 'Manage online locations …')
        self.connections_button.setText('Verbindungen verwalten …' if self.de else 'Manage connections …')
        self.table.setHorizontalHeaderLabels(['Sichtbar', 'Name', 'Pfad'] if self.de else ['Visible', 'Name', 'Path'])
        self.help_label.setText('Orte oben durch Ziehen oder per Rechtsklick umsortieren.\n'
                               'Nur Verknüpfungen werden geändert; Dateien bleiben erhalten.' if self.de
                               else 'Reorder places in the top bar by dragging or right-clicking.\n'
                               'Only shortcuts are changed; files are preserved.')
        compact = self.screen().availableGeometry().width() < 720
        if self.de:
            titles = ('Ordner hinzufügen…', 'Verknüpfung entfernen' if compact else 'Nur Verknüpfung entfernen', 'Fertig')
        else:
            titles = ('Add folder…', 'Remove shortcut' if compact else 'Remove shortcut only', 'Done')
        for button, title in zip(self.buttons, titles):
            button.setText(title)
        self.update_remove()

    def update_remove(self):
        index = self.table.currentRow()
        removable = 0 <= index < len(self.rows) and self.rows[index]['custom']
        self.buttons[1].setEnabled(removable)
        self.buttons[1].setToolTip(('Selbst hinzugefügte Verknüpfung entfernen; Dateien bleiben erhalten.' if removable else
                                   'Nur selbst hinzugefügte Orte sind entfernbar. Andere Orte über „Sichtbar“ ausblenden.') if self.de else
                                  ('Remove this custom shortcut; files are preserved.' if removable else
                                   'Only custom locations can be removed. Hide other locations using Visible.'))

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
        self.update_remove()

    def save(self, *args):
        for index, row in enumerate(self.rows):
            row['enabled'] = self.table.item(index, 0).checkState() == Qt.Checked
            row['name'] = self.table.item(index, 1).text().strip() or row['path']
        self.main.location_preferences = [dict(row) for row in self.rows]
        self.main.settings.setValue('locations', json.dumps(self.rows, ensure_ascii=False))
        self.main.settings.sync()
        self.main.update_places()

    def add_folder(self):
        path = QFileDialog.getExistingDirectory(self, 'Ordner hinzufügen' if self.de else 'Add folder')
        if path and not any(row['path'] == path for row in self.rows):
            self.rows.append(dict(name=Path(path).name or path, path=path, enabled=True, custom=True))
            self.refresh(); self.save()

    def remove(self):
        index = self.table.currentRow()
        if index >= 0 and self.rows[index]['custom']:
            self.rows.pop(index)
            self.refresh(); self.save()
