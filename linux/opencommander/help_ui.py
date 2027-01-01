"""Non-modal quick help and offline handbook entry points."""
from html import escape
from pathlib import Path
import sys

from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices, QKeySequence, QShortcut
from PySide6.QtWidgets import QDialog, QVBoxLayout, QHBoxLayout, QPushButton, QLabel, QLineEdit, QTextBrowser

from .controls import scrollable_dialog_layout


def handbook_path():
    root = Path(sys.executable).parent if getattr(sys, 'frozen', False) else Path(__file__).resolve().parents[1]
    return root / 'docs' / 'handbuch' / 'index.html'


class HelpDialog(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowModality(Qt.NonModal)
        self.main = main
        self.resize(720, 560)
        if sys.platform == 'win32':
            layout = scrollable_dialog_layout(self)
            self.layout().setContentsMargins(9, 9, 9, 9)
            layout.setContentsMargins(0, 0, 0, 0)
        else:
            layout = QVBoxLayout(self)
        self.intro = QLabel()
        self.intro.setWordWrap(True)
        layout.addWidget(self.intro)
        self.search = QLineEdit()
        self.search.setClearButtonEnabled(True)
        self.search.textChanged.connect(self.filter_help)
        layout.addWidget(self.search)
        self.search_shortcut = QShortcut(QKeySequence.Find, self)
        self.search_shortcut.activated.connect(self.search.setFocus)
        self.buttons = {}
        for anchor in ('anfang', 'tastatur', 'cloud', 'uebertragungen', 'probleme'):
            button = QPushButton()
            button.clicked.connect(lambda checked=False, anchor=anchor: self.open_chapter(anchor))
            self.buttons[anchor] = button
            layout.addWidget(button)
        self.shortcuts = QTextBrowser()
        self.shortcuts.setOpenExternalLinks(False)
        layout.addWidget(self.shortcuts, 1)
        self.no_matches = QLabel()
        layout.addWidget(self.no_matches, 1)
        self.notice = QLabel()
        self.notice.setWordWrap(True)
        self.notice.setTextFormat(Qt.PlainText)
        self.notice.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.notice)
        row = QHBoxLayout()
        self.online_help_button = QPushButton()
        self.online_help_button.clicked.connect(self.open_online_help)
        row.addWidget(self.online_help_button)
        self.more_apps_button = QPushButton()
        self.more_apps_button.clicked.connect(self.open_more_apps)
        row.addWidget(self.more_apps_button)
        row.addStretch()
        self.close_button = QPushButton()
        self.close_button.clicked.connect(self.close)
        row.addWidget(self.close_button)
        self.layout().addLayout(row)
        self.retranslate()

    def retranslate(self):
        de = self.main.language == 'de'
        self.setWindowTitle('Hilfe und Handbuch' if de else 'Help and handbook')
        self.intro.setText('Die Hilfe kann geöffnet bleiben, während du mit Dateien arbeitest. Das Handbuch öffnet sich offline im Browser.' if de else
                           'Keep this help open while working with files. The German handbook opens offline in your browser.')
        search_label = 'Hilfe durchsuchen' if de else 'Search help'
        self.search.setPlaceholderText(search_label)
        self.search.setAccessibleName(search_label)
        self.no_matches.setText('Keine passenden Hilfethemen oder Tastenkürzel.' if de else
                                'No matching help topics or keyboard shortcuts.')
        titles = {'anfang': ('Anwenderhandbuch öffnen', 'Open user handbook (German)'),
                  'tastatur': ('Tastenkürzel und Bedienung', 'Keyboard shortcuts and controls'),
                  'cloud': ('Cloud-Dienste verbinden', 'Connect cloud services'),
                  'uebertragungen': ('Kopieren, Pause und Fortsetzen', 'Copy, pause and resume'),
                  'probleme': ('Probleme lösen', 'Troubleshooting')}
        present = handbook_path().is_file()
        for anchor, button in self.buttons.items():
            button.setText(titles[anchor][0 if de else 1])
            button.setEnabled(present)
        shortcuts = [('F2', 'Ausgewählte Datei umbenennen', 'Rename the selected file'),
                     ('Ctrl+Z', 'Dateivorgang rückgängig machen', 'Undo the file operation'),
                     ('F5 / F6', 'In den anderen Bereich kopieren / verschieben', 'Copy / move to the other pane'),
                     ('Ctrl+L', 'Pfad eingeben', 'Enter a path'),
                     ('Alt+↑', 'Eine Ebene höher; Herkunftsordner wird markiert', 'Go up and select the folder you came from'),
                     ('Ctrl+F', 'Dateien auch in Unterordnern suchen', 'Search files including subfolders'),
                     ('Esc', 'Aktiven Dateifilter löschen (Fokus im Filterfeld)', 'Clear file filter (while the filter field is focused)'),
                     ('Space / Ctrl+Y', 'Ausgewählte Datei in der Vorschau öffnen', 'Preview the selected file'),
                     ('Ctrl+,', 'Einstellungen und Orte', 'Settings and locations')]
        if sys.platform == 'win32':
            shortcuts += [('Delete', 'Papierkorb oder endgültiges Löschen wählen', 'Choose recycle or permanent deletion'),
                          ('Shift+Delete', 'Endgültig löschen, mit Bestätigung', 'Delete permanently after confirmation'),
                          ('Shift + Drag', 'Beim Ziehen auf den Unterordner zielen', 'Drop into the indicated subfolder'),
                          ('Ctrl+Shift+T', 'Übertragungen öffnen', 'Open transfers'),
                          ('Tab / Shift+Tab', 'Übertragungskarten anwählen', 'Move between transfer cards'),
                          ('Space', 'Details der gewählten Übertragung umschalten', 'Toggle the focused transfer details'),
                          ('Esc', 'Übertragungen einklappen (Fokus bei den Übertragungen)', 'Collapse transfers (when focused)')]
        import os
        if os.name == 'nt':
            shortcuts = [*shortcuts, ('Ctrl+Alt+D', 'DrawCompare · Zeichnungen und Dokumente vergleichen. Zwei lokale Dateien markieren, über Werkzeuge öffnen und die aktuelle Differenz als PDF speichern.', 'DrawCompare · Compare drawings and documents. Select two local files, open from Tools and save the current difference as PDF.')]
        self.shortcut_rows = []
        for key, german, english in shortcuts:
            german_key = key.replace('Ctrl+', 'Strg+').replace('Shift+', 'Umschalt+').replace('Space', 'Leertaste').replace('Delete', 'Entf').replace('Shift + Drag', 'Umschalt + Ziehen')
            self.shortcut_rows.append((german_key if de else key, german if de else english, f'{key} {german_key}'))
        self.filter_help(self.search.text())
        self.notice.setText('' if present else ('Das Handbuch fehlt im Paket. Die Kurzhilfe oben bleibt verfügbar.' if de else
                                               'The handbook is missing from this package. Quick help remains available above.'))
        self.close_button.setText('Schließen' if de else 'Close')
        self.online_help_button.setText('Online-Handbuch öffnen' if de else 'Open online handbook')
        self.more_apps_button.setText('Weitere Apps auf haenggi.vip' if de else 'More apps at haenggi.vip')

    def filter_help(self, query):
        words = query.casefold().split()

        def matches(text):
            value = text.casefold()
            return all(word in value for word in words)

        matching_topics = [button for button in self.buttons.values() if matches(button.text())]
        for button in self.buttons.values():
            button.setVisible(button in matching_topics)
        rows = [f'<tr><td><b>{escape(key)}</b></td><td>{escape(description)}</td></tr>'
                for key, description, aliases in self.shortcut_rows if matches(f'{aliases} {description}')]
        self.shortcuts.setHtml('<table cellpadding="7">' + ''.join(rows) + '</table>')
        self.shortcuts.setVisible(bool(rows))
        self.no_matches.setVisible(not (rows or matching_topics))

    def open_online_help(self):
        platform = 'windows' if sys.platform == 'win32' else 'linux'
        if not QDesktopServices.openUrl(QUrl(f'https://opencommander.top/docs/#{platform}')):
            self.notice.setText('Online-Handbuch konnte nicht geöffnet werden.' if self.main.language == 'de' else
                                'Could not open the online handbook.')

    def open_more_apps(self):
        if not QDesktopServices.openUrl(QUrl('https://haenggi.vip/')):
            self.notice.setText('haenggi.vip konnte nicht geöffnet werden.' if self.main.language == 'de' else
                                'Could not open haenggi.vip.')

    def open_chapter(self, anchor):
        if anchor not in self.buttons:
            return
        url = QUrl.fromLocalFile(str(handbook_path()))
        url.setFragment(anchor)
        if not handbook_path().is_file() or not QDesktopServices.openUrl(url):
            self.notice.setText(('Handbuch konnte nicht geöffnet werden. Datei: ' if self.main.language == 'de' else
                                 'Could not open handbook. File: ') + str(handbook_path()))
