"""Non-modal quick help and offline handbook entry points."""
from html import escape, unescape
import json
from pathlib import Path
import re
import sys

from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices, QImage, QKeySequence, QShortcut, QTextCursor, QTextDocument, QTextOption
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QPushButton, QLabel, QLineEdit,
                               QStackedWidget, QTextBrowser)


from . import __version__
from .i18n import language_preference


def online_help_url(language):
    code = language_preference(language) or 'en'
    prefix = '' if code == 'de' else code + '/'
    return f'https://opencommander.top/{prefix}docs/#handbuch'


def more_apps_url(language):
    return 'https://haenggi.vip/' if language == 'de' else 'https://haenggi.vip/en/'


def handbook_path(language='de'):
    root = Path(sys.executable).parent if getattr(sys, 'frozen', False) else Path(__file__).resolve().parents[1]
    directory = root / 'docs' / 'handbuch'
    english = directory / 'index.en.html'
    if language != 'de' and english.is_file():
        return english
    return directory / 'index.html'


class HandbookView(QTextBrowser):
    def __init__(self):
        super().__init__()
        self.path = None
        self.body = ""
        self.setOpenLinks(False)
        self.anchorClicked.connect(self.follow_anchor)
        self.setLayoutDirection(Qt.LeftToRight)

    def load(self, path):
        self.clear()
        self.path = None
        self.body = ""
        try:
            html = path.read_text(encoding='utf-8')
        except (OSError, UnicodeError):
            return False
        _, marker, body = html.partition('<main id="inhalt">')
        if not marker or '</main>' not in body:
            return False
        body = body.split('</main>', 1)[0]
        # The browser edition uses responsive CSS. Keep inline images inside the native view.
        body = re.sub(r'(<img\b[^>]*?) width="(\d+)" height="(\d+)"', self.fit_image, body)
        self.path = path
        body = re.sub(r'<span class="zoom-hint"[^>]*>[^<]*</span>', '', body)
        build = f'OpenCommander {escape(__version__)}'
        if getattr(sys, 'frozen', False):
            try:
                manifest = json.loads((path.parents[2] / 'SOURCE-REVISION.json').read_text(encoding='utf-8'))
                revision = manifest.get('commit') if isinstance(manifest, dict) else None
            except (OSError, ValueError):
                revision = None
            if isinstance(revision, str) and re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}', revision):
                build += f' · Git {revision[:12]}'
        self.body = f'<p><strong>{build}</strong></p>{body}'
        self.document().setBaseUrl(QUrl.fromLocalFile(str(path)))
        self.setHtml(self.body)
        return True

    @staticmethod
    def fit_image(match):
        prefix, width, height = match.groups()
        width, height = int(width), int(height)
        if width > 520:
            height = round(height * 520 / width)
            width = 520
        return f'{prefix} width="{width}" height="{height}"'

    def asset_path(self, address):
        if self.path and address.isLocalFile():
            asset = Path(address.toLocalFile()).resolve()
            if asset.is_relative_to(self.path.parent.resolve() / 'assets'):
                return asset
        return None

    def loadResource(self, kind, address):
        if self.asset_path(address) is not None:
            return super().loadResource(kind, address)
        return None

    def print_to(self, printer):
        document = QTextDocument()
        base = self.document().baseUrl()
        document.setBaseUrl(base)
        # The display theme uses pixels. Printer pixels are much smaller at
        # high resolution, so set the handbook's print font in physical points.
        font = self.document().defaultFont()
        font.setPointSizeF(11)
        document.setDefaultFont(font)
        print_options = document.defaultTextOption()
        print_options.setWrapMode(QTextOption.WrapAtWordBoundaryOrAnywhere)
        document.setDefaultTextOption(print_options)

        def prepare_image(match):
            tag, source = match.group(0), match.group(1)
            relative = QUrl(unescape(source))
            address = base.resolved(relative)
            asset = self.asset_path(address)
            image = QImage(str(asset)) if asset else QImage()
            if not image.isNull():
                # QTextDocument.print_ can clone the document for pagination.
                # Explicit image resources travel with the clone.
                document.addResource(QTextDocument.ImageResource, relative, image)
                document.addResource(QTextDocument.ImageResource, address, image)
                return tag
            alt = re.search(r'\balt="([^"]*)"', tag)
            return f'<span>{escape(unescape(alt[1]))}</span>' if alt else ''

        html = re.sub(r'<img\b[^>]*?\bsrc="([^"]+)"[^>]*>', prepare_image, self.body)
        document.setHtml(html)
        document.print_(printer)

    def follow_anchor(self, address):
        if address.hasFragment() and not address.host() and not address.path() and not address.scheme():
            self.scrollToAnchor(address.fragment())


class HelpDialog(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowModality(Qt.NonModal)
        self.main = main
        self.chapter = 'anfang'
        self.resize(820, 650)
        layout = QVBoxLayout(self)
        self.intro = QLabel()
        self.intro.setWordWrap(True)
        layout.addWidget(self.intro)
        chapters = QHBoxLayout()
        self.buttons = {}
        for anchor in ('anfang', 'tastatur', 'cloud', 'uebertragungen', 'drawcompare', 'probleme'):
            button = QPushButton()
            button.clicked.connect(lambda checked=False, anchor=anchor: self.open_chapter(anchor))
            self.buttons[anchor] = button
            chapters.addWidget(button)
        layout.addLayout(chapters)
        self.pages = QStackedWidget()
        self.handbook = HandbookView()
        self.handbook.setObjectName('offlineHandbook')
        self.pages.addWidget(self.handbook)
        self.shortcuts = QTextBrowser()
        self.shortcuts.setOpenExternalLinks(False)
        self.pages.addWidget(self.shortcuts)
        layout.addWidget(self.pages, 1)
        search = QHBoxLayout()
        self.query = QLineEdit()
        self.query.setClearButtonEnabled(True)
        self.query.setObjectName('handbookQuery')
        self.query.textChanged.connect(self.find_matches)
        self.query.returnPressed.connect(lambda: self.step_match(1))
        search.addWidget(self.query, 1)
        self.search_status = QLabel()
        search.addWidget(self.search_status)
        self.previous = QPushButton('↑')
        self.previous.clicked.connect(lambda: self.step_match(-1))
        search.addWidget(self.previous)
        self.next = QPushButton('↓')
        self.next.clicked.connect(lambda: self.step_match(1))
        search.addWidget(self.next)
        self.print_button = QPushButton()
        self.print_button.clicked.connect(self.print_handbook)
        search.addWidget(self.print_button)
        layout.addLayout(search)
        self.matches = []
        self.match_index = -1
        self.find_shortcut = QShortcut(QKeySequence.Find, self)
        self.find_shortcut.activated.connect(self.focus_search)
        self.notice = QLabel()
        self.notice.setWordWrap(True)
        self.notice.setTextFormat(Qt.PlainText)
        self.notice.setTextInteractionFlags(Qt.TextSelectableByMouse | Qt.TextSelectableByKeyboard)
        layout.addWidget(self.notice)
        row = QHBoxLayout()
        self.online_help = QPushButton()
        self.online_help.clicked.connect(lambda: self.open_website(online_help_url(self.main.language)))
        row.addWidget(self.online_help)
        self.more_apps = QPushButton()
        self.more_apps.clicked.connect(lambda: self.open_website(more_apps_url(self.main.language)))
        row.addWidget(self.more_apps)
        self.offline_browser = QPushButton()
        self.offline_browser.clicked.connect(self.open_in_browser)
        row.addWidget(self.offline_browser)
        row.addStretch()
        self.close_button = QPushButton()
        self.close_button.clicked.connect(self.close)
        row.addWidget(self.close_button)
        layout.addLayout(row)
        self.retranslate()

    def retranslate(self):
        de = self.main.language == 'de'
        tr = self.main.tr_key
        self.setLayoutDirection(self.main.layoutDirection())
        self.setWindowTitle(tr('help_handbook_title'))
        self.intro.setText(tr('help_handbook_intro'))
        titles = {'anfang': 'help_chapter_start',
                  'tastatur': 'help_chapter_shortcuts',
                  'cloud': 'help_chapter_cloud',
                  'uebertragungen': 'help_chapter_transfers',
                  'drawcompare': 'drawing_help',
                  'probleme': 'help_chapter_troubleshooting'}
        path = handbook_path(self.main.language)
        present = self.handbook.path == path and path.is_file()
        if not present:
            present = self.handbook.load(path)
            self.find_matches()
            if present and not self.matches:
                self.handbook.scrollToAnchor(self.chapter)
        self.pages.setCurrentWidget(self.handbook if present else self.shortcuts)
        for anchor, button in self.buttons.items():
            button.setText(tr(titles[anchor]))
            button.setEnabled(present)
        shortcuts = [('F5 / F6', 'In den anderen Bereich kopieren / verschieben', 'Copy / move to the other pane'),
                     ('Strg+D' if de else 'Ctrl+D', 'Auswahl im Ordner duplizieren', 'Duplicate selection in the same folder'),
                     ('Tab', 'Aus der Dateiliste zur anderen Seite wechseln', 'Switch panes from a file list'),
                     ('Strg+L' if de else 'Ctrl+L', 'Pfad eingeben', 'Enter a path'),
                     ('Strg+T / Strg+W' if de else 'Ctrl+T / Ctrl+W', 'Ordner-Tab öffnen / schliessen', 'Open / close a folder tab'),
                     ('Strg+Tab / Strg+Umschalt+Tab' if de else 'Ctrl+Tab / Ctrl+Shift+Tab',
                      'Zum nächsten / vorherigen Tab', 'Next / previous tab'),
                     ('Alt+↑', 'Eine Ebene höher; Herkunftsordner wird markiert', 'Go up and select the folder you came from'),
                     ('Strg+F / Ctrl+F', 'Dateien auch in Unterordnern suchen', 'Search files including subfolders'),
                     ('Strg+Alt+D' if de else 'Ctrl+Alt+D', 'DrawCompare öffnen', 'Open DrawCompare'),
                     ('Strg+K' if de else 'Ctrl+K', 'Serveradresse eingeben', 'Enter a server address'),
                     ('Strg+Umschalt+T' if de else 'Ctrl+Shift+T', 'Übertragungen öffnen und fokussieren', 'Open and focus transfers'),
                     ('↑ / ↓', 'In der Warteschlange die Auftragskarte wechseln', 'Select another card in the transfer queue'),
                     ('P / R / C', 'Fokussierten Auftrag pausieren / fortsetzen / abbrechen', 'Pause / resume / cancel the focused transfer'),
                     ('O / Entf' if de else 'O / Delete', 'Ziel öffnen / fertige Auftragskarte entfernen', 'Open destination / remove a finished transfer card'),
                     ('Esc', 'Dateiauswahl oder aktiven Dateifilter leeren', 'Clear the file selection or active filter'),
                     ('Leertaste / Space', 'Ausgewählte Datei in der Vorschau öffnen', 'Preview the selected file'),
                     ('Strg+, / Ctrl+,', 'Einstellungen und Orte', 'Settings and locations')]
        if sys.platform == 'linux':
            shortcuts += [('Umschalt+Entf' if de else 'Shift+Delete', 'Endgültig löschen mit Bestätigung',
                           'Confirm permanent deletion'),
                          ('Alt + Drag', 'Gezielt in einen Unterordner ziehen', 'Drop onto a specific subfolder')]
        rows = ''.join(f'<tr><td><b>{key}</b></td><td>{german if de else english}</td></tr>' for key, german, english in shortcuts)
        self.shortcuts.setHtml('<table cellpadding="7">' + rows + '</table>')
        self.notice.setText('' if present else tr('help_missing_handbook'))
        self.query.setPlaceholderText(tr('help_search_handbook'))
        self.query.setAccessibleName(self.query.placeholderText())
        self.previous.setToolTip(tr('help_previous_match'))
        self.previous.setAccessibleName(self.previous.toolTip())
        self.next.setToolTip(tr('help_next_match'))
        self.next.setAccessibleName(self.next.toolTip())
        self.print_button.setText(tr('help_print'))
        self.offline_browser.setText(tr('help_open_browser'))
        self.online_help.setText(tr('help_online_open'))
        self.more_apps.setText(tr('more_apps'))
        self.close_button.setText(tr('close'))
        self.update_handbook_controls()

    def update_handbook_controls(self):
        active = self.handbook.path is not None
        self.query.setEnabled(active)
        self.previous.setEnabled(active and bool(self.matches))
        self.next.setEnabled(active and bool(self.matches))
        self.print_button.setEnabled(active)
        self.offline_browser.setEnabled(active)
        if not active or not self.query.text().strip():
            self.search_status.clear()
        elif self.matches:
            self.search_status.setText(f'{self.match_index + 1} / {len(self.matches)}')
        else:
            self.search_status.setText(self.main.tr_key('help_no_matches'))

    def focus_search(self):
        if self.handbook.path is not None:
            self.query.setFocus()
            self.query.selectAll()

    def find_matches(self):
        self.matches = []
        needle = self.query.text().strip()
        if needle:
            document = self.handbook.document()
            cursor = document.find(needle)
            while not cursor.isNull():
                self.matches.append(cursor)
                cursor = document.find(needle, cursor)
        self.match_index = -1
        if self.matches:
            self.step_match(1)
        else:
            self.handbook.setTextCursor(QTextCursor(self.handbook.document()))
            self.update_handbook_controls()

    def step_match(self, offset):
        if self.matches:
            self.match_index = (self.match_index + offset) % len(self.matches)
            self.handbook.setTextCursor(self.matches[self.match_index])
            self.update_handbook_controls()

    def print_handbook(self):
        from PySide6.QtPrintSupport import QPrinter, QPrintPreviewDialog
        printer = QPrinter(QPrinter.HighResolution)
        preview = QPrintPreviewDialog(printer, self)
        preview.setWindowTitle(self.main.tr_key('help_print_preview'))
        preview.paintRequested.connect(self.handbook.print_to)
        preview.exec()

    def open_website(self, address):
        if QDesktopServices.openUrl(QUrl(address)):
            self.notice.setText('' if self.handbook.path else self.main.tr_key('help_missing_handbook'))
        else:
            self.notice.setText(self.main.tr_key('provider_browser_failed') + '\n' + address)

    def open_chapter(self, anchor):
        if anchor not in self.buttons or self.handbook.path is None:
            return
        self.chapter = anchor
        self.handbook.scrollToAnchor(anchor)

    def open_in_browser(self):
        if self.handbook.path is not None:
            url = QUrl.fromLocalFile(str(self.handbook.path))
            url.setFragment(self.chapter)
            self.open_website(url.toString())
