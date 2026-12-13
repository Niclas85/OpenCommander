from functools import lru_cache
import json
import os
from pathlib import Path


TEXT = {
'en': {
 'mkdir':'New folder', 'copy':'Copy', 'duplicate':'Duplicate', 'move':'Move', 'rename':'Rename', 'trash':'Remove', 'zip':'Create ZIP',
 'extract':'Extract', 'undo':'Undo', 'history':'History', 'new_folder':'New folder', 'new_file':'New text file', 'new_file_default':'New document.txt', 'archive':'Archive',
 'open':'Open', 'preview':'Preview', 'refresh':'Refresh', 'hidden':'Hidden files',
 'open_with':'Open with …', 'open_failed':'Could not open file', 'open_default_failed':'The desktop could not open this file with its default application.',
 'cloud_open_save':'Save a copy to open',
 'cloud_open_local_destination':'Choose a local folder for the editable copy.',
 'cloud_open_copy_changed':'The saved copy or its destination changed. Choose a destination again.',
 'cloud_open_reserved':'A saved transfer uses this file or destination. Resume or cancel it first.',
 'cloud_properties_location_changed':'The file pane changed. Open Properties again for the current location.',
 'drag_prepare_cloud':'Preparing online files', 'drag_prepare_archive':'Preparing archive files',
 'drag_keep_holding':'Keep holding the mouse button…',
 'open_handed_off':'File handed to the application', 'open_cancelled':'Cancelled', 'open_timeout':'The desktop did not confirm the launch in time.',
 'dark':'Dark', 'light':'Light', 'help':'Help', 'folder':'Choose folder', 'root':'Filesystem',
 'home':'Home', 'downloads':'Downloads', 'tree':'Folders', 'files':'Files', 'name':'Name',
 'size':'Size', 'type':'Type', 'modified':'Modified', 'date_column':'Date', 'directory':'Folder', 'file':'File',
 'link':'Link', 'filter':'Filter files…', 'ready':'Ready', 'loading':'Loading…',
 'empty':'This folder is empty.', 'error':'Operation stopped', 'cancel':'Cancel',
 'working':'Working…', 'done':'Completed', 'selected':'selected', 'items':'items',
 'left':'LEFT', 'right':'RIGHT', 'active':'ACTIVE', 'mode':'Drag action',
 'conflict':'Some names already exist in the destination. Keep both or replace?',
 'transfer_conflicts_count':'{count} entries already have the same name in the destination.',
 'transfer_cancelled':'Transfer cancelled.',
 'keep':'Keep both', 'replace':'Replace', 'confirm_trash':'Move the selected items to OpenCommander recovery folders? Use Undo to restore them. This does not use the system Trash.',
 'provider_trash':'Move to provider trash', 'confirm_provider_trash':'Move the selected items to the cloud provider’s trash? Restore them on the provider website.',
 'restore_provider_trash':'Open provider website', 'provider_trash_use_online':'Open the connected online location or the provider website to move these items to its trash.',
 'saved_location_disconnected':'Location is disconnected. Reconnect to open this folder.',
 'connection_actions':'Actions', 'connection_reconnect':'Reconnect',
 'connection_repair':'Sign in again…', 'connection_provider_site':'Open provider website',
 'connection_upload_files':'Upload files…', 'connection_upload_folder':'Upload folder…',
 'connection_selection':'Selected items', 'connection_disconnect':'Disconnect',
 'connection_disconnecting':'Disconnecting…', 'connection_disconnected':'Disconnected. The location is saved.',
 'connection_disconnect_failed':'Location is busy and could not be disconnected.',
 'connection_changed':'The connection changed. Reopen the location.',
 'connection_transfer_in_use':'An active or saved transfer uses this location.',
 'connection_operation_busy':'Wait for the current file operation or connection.',
 'clipboard_copy_files':'Copy to clipboard', 'clipboard_cut_files':'Cut', 'clipboard_paste_files':'Paste',
 'saved_location_credentials':'Open this server from Locations to enter its password.',
 'path_invalid':'Enter an absolute folder or archive path. Use Connections for server addresses.',
 'path_label':'Current folder path', 'path_back':'Back', 'path_forward':'Forward', 'path_up':'Parent folder',
 'path_checking':'Checking path…', 'path_cancel':'Cancel path check', 'path_cancelled':'Path check cancelled.',
 'path_missing':'The path does not exist.', 'path_not_folder':'The path is neither a folder nor a supported archive.',
 'path_denied':'Access to this path was denied.', 'path_unavailable':'The path could not be checked.',
 'path_timeout':'The path did not respond in time. Check the location and try again.',
 'name_prompt':'Name:', 'zip_name':'Archive name:', 'choose_target':'Choose destination folder',
 'zip_save':'Save ZIP archive',
 'archive_batch_failed':'Could not extract {count} archive(s). See History for details.',
 'zip_cloud_inputs':'Preparing online files for ZIP',
 'clipboard':'Copied to clipboard', 'cut':'Cut', 'paste':'Paste', 'info':'Properties',
 'zip_readonly':'Archive contents are read-only. Use Extract or Copy to unpack them.',
 'no_selection':'Select files or folders first.', 'no_history':'No operations to undo.',
 'undo_backup_changed':'Undo stopped: replaced file changed.',
 'undo_target_changed':'Undo stopped: file changed or cannot be verified.',
 'undo_source_occupied':'Undo stopped: original path is occupied.',
 'undo_interrupted':'Undo interrupted.',
 'quit_busy':'Wait for the current operation to finish, or cancel it first.',
 'preview_large':'Preview is limited to 2 MiB of text and images up to 64 MiB decoded.',
 'preview_text_unsupported':'A text preview is unavailable for this file.',
 'preview_text_truncated':'This preview shows the first 2 MiB.',
 'preview_file_changed':'The file changed while loading. Open the preview again.',
 'preview_read_failed':'The file could not be read.',
 'preview_read_timeout':'The file did not respond in time. Open the preview again to retry.',
 'preview_remove_pending':'Removing the selected file. This may wait for an overlapping transfer.',
 'preview_remove_changed':'The selected file changed. Open its preview again before removing it.',
 'preview_remove_unverified':'Open the file from an available folder to verify it for removal.',
 'close':'Close',
 'pdf_previous':'Previous page', 'pdf_next':'Next page',
 'pdf_zoom':'Zoom', 'pdf_fit_page':'Fit page', 'pdf_fit_width':'Fit width',
 'pdf_password':'PDF password', 'pdf_password_invalid':'Incorrect PDF password. Try again.',
 'pdf_cannot_read':'The PDF preview could not be opened.',
 'open_external':'Open in default application', 'archive_copy':'An extracted copy is opened. The archive stays unchanged.',
 'recovery':'Recovery folders are retained on their volume. They consume disk space until you remove them manually.',
 'help_text': 'Two panes, each with its own folder tree and file list. Double-click to open. Ctrl-click or Shift-click selects multiple items. F5 copies to the other pane; F6 moves. Drag files between panes or from another application. The toolbar determines Copy or Move. Ctrl-C/X/V uses the desktop clipboard. ZIP contents can be browsed and extracted.\n\nCtrl-L: path · Alt-Up: parent · Alt-Left/Right: history · F2: rename · Ctrl-Shift-N: new folder · Delete: recoverable removal · Ctrl-Z: undo · Space: preview · Ctrl-H: hidden files · Ctrl-R: refresh.\n\nModified files and occupied original paths stop Undo. Removed copies are retained in hidden .OpenCommanderUndo-* folders. Removal uses .OpenCommanderTrash-* recovery folders, not the desktop Trash. History persists in your user data directory. Recovery does not replace a backup. Connections provides USB mounting/ejection, SMB/SFTP/WebDAV connections and Google Drive/OneDrive setup through Linux Online Accounts. Mounted drives, including NTFS and provider-mounted cloud folders, use Linux permissions and drivers. No driver installation or permission escalation is performed.',
},
'de': {
 'mkdir':'Neuer Ordner', 'copy':'Kopieren', 'duplicate':'Duplizieren', 'move':'Verschieben', 'rename':'Umbenennen', 'trash':'Entfernen', 'zip':'ZIP erstellen',
 'extract':'Entpacken', 'undo':'Rückgängig', 'history':'Historie', 'new_folder':'Neuer Ordner', 'new_file':'Neue Textdatei', 'new_file_default':'Neues Dokument.txt', 'archive':'Archiv',
 'open':'Öffnen', 'preview':'Vorschau', 'refresh':'Aktualisieren', 'hidden':'Versteckte Dateien',
 'open_with':'Öffnen mit …', 'open_failed':'Datei konnte nicht geöffnet werden', 'open_default_failed':'Der Desktop konnte diese Datei mit der Standardanwendung nicht öffnen.',
 'cloud_open_save':'Kopie zum Öffnen speichern',
 'cloud_open_local_destination':'Wähle für die bearbeitbare Kopie einen lokalen Ordner.',
 'cloud_open_copy_changed':'Die gespeicherte Kopie oder ihr Ziel hat sich geändert. Wähle den Speicherort erneut.',
 'cloud_open_reserved':'Ein gespeicherter Auftrag verwendet diese Datei oder das Ziel. Setze ihn zuerst fort oder brich ihn ab.',
 'cloud_properties_location_changed':'Der Dateibereich hat sich geändert. Öffne die Eigenschaften am aktuellen Ort erneut.',
 'drag_prepare_cloud':'Online-Dateien werden vorbereitet', 'drag_prepare_archive':'Archivdateien werden vorbereitet',
 'drag_keep_holding':'Maustaste gedrückt halten…',
 'open_handed_off':'Datei an die Anwendung übergeben', 'open_cancelled':'Abgebrochen', 'open_timeout':'Der Desktop hat den Start der Anwendung nicht rechtzeitig bestätigt.',
 'dark':'Dunkel', 'light':'Hell', 'help':'Hilfe', 'folder':'Ordner wählen', 'root':'Dateisystem',
 'home':'Persönlicher Ordner', 'downloads':'Downloads', 'tree':'Ordner', 'files':'Dateien', 'name':'Name',
 'size':'Größe', 'type':'Typ', 'modified':'Geändert', 'date_column':'Datum', 'directory':'Ordner', 'file':'Datei',
 'link':'Verknüpfung', 'filter':'Dateien filtern…', 'ready':'Bereit', 'loading':'Wird geladen…',
 'empty':'Dieser Ordner ist leer.', 'error':'Vorgang gestoppt', 'cancel':'Abbrechen',
 'working':'In Arbeit…', 'done':'Abgeschlossen', 'selected':'ausgewählt', 'items':'Elemente',
 'left':'LINKS', 'right':'RECHTS', 'active':'AKTIV', 'mode':'Ziehen',
 'conflict':'Einige Namen sind am Ziel bereits vorhanden. Beide behalten oder ersetzen?',
 'transfer_conflicts_count':'Am Ziel gibt es bereits {count} gleichnamige Einträge.',
 'transfer_cancelled':'Übertragung abgebrochen.',
 'keep':'Beide behalten', 'replace':'Ersetzen', 'confirm_trash':'Ausgewählte Elemente in OpenCommander-Wiederherstellungsordner verschieben? Mit Rückgängig lassen sie sich wiederherstellen. Der System-Papierkorb wird dabei nicht verwendet.',
 'provider_trash':'In den Anbieter-Papierkorb verschieben', 'confirm_provider_trash':'Ausgewählte Elemente in den Papierkorb des Cloud-Dienstes verschieben? Dort lassen sie sich auf der Website wiederherstellen.',
 'restore_provider_trash':'Website des Anbieters öffnen', 'provider_trash_use_online':'Öffne den verbundenen Online-Ort oder die Website des Anbieters, um diese Elemente in seinen Papierkorb zu verschieben.',
 'saved_location_disconnected':'Ort ist getrennt. Verbinde ihn erneut, um den Ordner zu öffnen.',
 'connection_actions':'Aktionen', 'connection_reconnect':'Erneut verbinden',
 'connection_repair':'Erneut anmelden…', 'connection_provider_site':'Website des Anbieters öffnen',
 'connection_upload_files':'Dateien hochladen…', 'connection_upload_folder':'Ordner hochladen…',
 'connection_selection':'Ausgewählte Elemente', 'connection_disconnect':'Verbindung trennen',
 'connection_disconnecting':'Verbindung wird getrennt…', 'connection_disconnected':'Verbindung getrennt. Der Ort bleibt gespeichert.',
 'connection_disconnect_failed':'Ort noch in Benutzung. Die Verbindung konnte nicht getrennt werden.',
 'connection_changed':'Die Verbindung hat sich geändert. Öffne den Ort erneut.',
 'connection_transfer_in_use':'Ein laufender oder gespeicherter Auftrag verwendet diesen Ort.',
 'connection_operation_busy':'Warte, bis der laufende Dateivorgang oder Verbindungsaufbau abgeschlossen ist.',
 'clipboard_copy_files':'In Zwischenablage kopieren', 'clipboard_cut_files':'Ausschneiden', 'clipboard_paste_files':'Einfügen',
 'saved_location_credentials':'Öffne den Server über Orte, um sein Passwort einzugeben.',
 'path_invalid':'Gib einen absoluten Ordner- oder Archivpfad ein. Öffne Serveradressen über Verbindungen.',
 'path_label':'Aktueller Ordnerpfad', 'path_back':'Zurück', 'path_forward':'Vorwärts', 'path_up':'Übergeordneter Ordner',
 'path_checking':'Pfad wird geprüft …', 'path_cancel':'Pfadprüfung abbrechen', 'path_cancelled':'Pfadprüfung abgebrochen.',
 'path_missing':'Der Pfad ist nicht vorhanden.', 'path_not_folder':'Der Pfad führt zu keinem Ordner oder unterstützten Archiv.',
 'path_denied':'Der Zugriff auf diesen Pfad wurde verweigert.', 'path_unavailable':'Der Pfad konnte nicht geprüft werden.',
 'path_timeout':'Der Pfad antwortet nicht rechtzeitig. Prüfe den Ort und versuche es erneut.',
 'name_prompt':'Name:', 'zip_name':'Archivname:', 'choose_target':'Zielordner wählen',
 'zip_save':'ZIP-Archiv speichern',
 'archive_batch_failed':'Beim Entpacken sind {count} Archive fehlgeschlagen. Details stehen in der Historie.',
 'zip_cloud_inputs':'Online-Dateien für das ZIP vorbereiten',
 'clipboard':'In die Zwischenablage kopiert', 'cut':'Ausschneiden', 'paste':'Einfügen', 'info':'Eigenschaften',
 'zip_readonly':'Archivinhalt ist schreibgeschützt. Mit Entpacken oder Kopieren kannst du ihn entnehmen.',
 'no_selection':'Zuerst Dateien oder Ordner auswählen.', 'no_history':'Keine Vorgänge zum Rückgängigmachen.',
 'undo_backup_changed':'Rückgängig gestoppt. Die gesicherte Datei wurde geändert.',
 'undo_target_changed':'Rückgängig gestoppt. Die Datei wurde geändert oder lässt sich nicht prüfen.',
 'undo_source_occupied':'Rückgängig gestoppt. Der ursprüngliche Pfad ist belegt.',
 'undo_interrupted':'Rückgängig wurde unterbrochen.',
 'quit_busy':'Warte auf den laufenden Vorgang oder brich ihn zuerst ab.',
 'preview_large':'Die Vorschau ist auf 2 MiB Text und 64 MiB dekodierte Bilddaten begrenzt.',
 'preview_text_unsupported':'Für diese Datei ist keine Textvorschau verfügbar.',
 'preview_text_truncated':'Die Vorschau zeigt die ersten 2 MiB.',
 'preview_file_changed':'Die Datei wurde beim Laden geändert. Öffne die Vorschau erneut.',
 'preview_read_failed':'Die Datei konnte nicht gelesen werden.',
 'preview_read_timeout':'Die Datei antwortet nicht rechtzeitig. Öffne die Vorschau erneut.',
 'preview_remove_pending':'Die Datei wird entfernt, sobald laufende Übertragungen den Pfad freigeben.',
 'preview_remove_changed':'Die ausgewählte Datei wurde geändert. Öffne ihre Vorschau erneut, bevor du sie entfernst.',
 'preview_remove_unverified':'Öffne die Datei aus einem verfügbaren Ordner, damit sie vor dem Entfernen geprüft werden kann.',
 'close':'Schließen',
 'pdf_previous':'Vorherige Seite', 'pdf_next':'Nächste Seite',
 'pdf_zoom':'Zoom', 'pdf_fit_page':'Ganze Seite', 'pdf_fit_width':'Seitenbreite',
 'pdf_password':'PDF-Passwort', 'pdf_password_invalid':'Falsches PDF-Passwort. Versuche es erneut.',
 'pdf_cannot_read':'Die PDF-Vorschau konnte nicht geöffnet werden.',
 'open_external':'Mit Standardanwendung öffnen', 'archive_copy':'Eine entpackte Kopie wird geöffnet. Das Archiv bleibt unverändert.',
 'recovery':'Wiederherstellungsordner bleiben auf dem jeweiligen Laufwerk erhalten und belegen bis zur manuellen Entfernung Speicherplatz.',
 'help_text': 'Zwei Bereiche mit eigenem Ordnerbaum und eigener Dateiliste. Doppelklick öffnet. Strg-Klick oder Umschalt-Klick wählt mehrere Elemente. F5 kopiert in die andere Seite, F6 verschiebt. Dateien lassen sich zwischen den Seiten oder aus anderen Anwendungen hineinziehen. Die Werkzeugleiste bestimmt Kopieren oder Verschieben. Strg-C/X/V nutzt die Desktop-Zwischenablage. ZIP-Inhalte lassen sich durchsuchen und entpacken.\n\nStrg-L: Pfad · Alt-Auf: übergeordneter Ordner · Alt-Links/Rechts: Verlauf · F2: umbenennen · Strg-Umschalt-N: neuer Ordner · Entf: wiederherstellbar entfernen · Strg-Z: rückgängig · Leertaste: Vorschau · Strg-H: versteckte Dateien · Strg-R: aktualisieren.\n\nGeänderte Dateien und belegte Ursprungspfade stoppen Rückgängig. Zurückgenommene Kopien bleiben in versteckten .OpenCommanderUndo-*-Ordnern erhalten. Entfernen nutzt .OpenCommanderTrash-*-Wiederherstellungsordner, nicht den Desktop-Papierkorb. Die Historie bleibt im persönlichen Datenverzeichnis gespeichert. Wiederherstellung ersetzt kein Backup. Verbindungen bietet USB-Einbinden/Auswerfen, SMB/SFTP/WebDAV und Google Drive/OneDrive über Linux-Online-Konten. Eingebundene Laufwerke einschließlich NTFS und Cloud-Ordnern nutzen die Rechte und Treiber von Linux. Es werden keine Treiber installiert oder Rechte erhöht.',
}}


DESKTOP_LABELS = {
    'location_settings': ('Settings / Locations', 'Einstellungen / Orte'),
    'transfers': ('Transfers', 'Übertragungen'),
    'connections': ('Connections …', 'Verbindungen …'),
    'places_bar': ('Locations:', 'Orte:'),
    'manage_places': ('Manage locations', 'Orte verwalten'),
    'tools': ('Tools', 'Werkzeuge'),
    'new_menu': ('New', 'Neu'),
    'search': ('Search', 'Suchen'),
    'compare': ('Compare folders', 'Ordner vergleichen'),
    'multi_rename': ('Multi-rename', 'Mehrfach umbenennen'),
    'mode_tooltip': ('Used for drag and drop. F5 always copies and F6 always moves.',
                     'Gilt für Drag & Drop. F5 kopiert, F6 verschiebt unabhängig davon.'),
    'pause': ('Pause', 'Pause'),
    'resume': ('Resume', 'Fortsetzen'),
    'archive_folders': ('Archive folders', 'Archivordner'),
    'clear_filter': ('Clear filter', 'Filter löschen'),
    'filter_no_matches': ('No matches for this filter.', 'Keine Treffer für diesen Filter.'),
    'filter_count': ('{shown} of {total} entries · Filter active', '{shown} von {total} Einträgen · Filter aktiv'),
    'selected_count': ('{count} selected', '{count} ausgewählt'),
    'tab_new': ('New folder tab (Ctrl+T)', 'Neuer Ordner-Tab (Strg+T)'),
    'tab_close': ('Close folder tab', 'Ordner-Tab schliessen'),
    'tab_list': ('Folder tabs', 'Ordner-Tabs'),
    'settings_language': ('Language', 'Sprache'),
    'language_system': ('System language', 'Systemsprache'),
    'settings_dark': ('Dark appearance', 'Dunkles Erscheinungsbild'),
    'settings_filter_places': ('Filter locations …', 'Orte filtern …'),
    'settings_manage_online': ('Manage online locations …', 'Online-Orte verwalten …'),
    'settings_manage_connections': ('Manage connections …', 'Verbindungen verwalten …'),
    'settings_default_manager': ('Default file manager …', 'Standard-Dateimanager …'),
    'settings_add_folder': ('Add folder…', 'Ordner hinzufügen…'),
    'settings_remove_shortcut': ('Remove shortcut only', 'Nur Verknüpfung entfernen'),
    'settings_close': ('Done', 'Fertig'),
    'settings_add_smb': ('Add SMB location …', 'SMB-Ort hinzufügen …'),
    'settings_edit_smb': ('Edit SMB address …', 'SMB-Adresse ändern …'),
    'settings_reorder': ('Drag locations into order or use Alt+↑ and Alt+↓.',
                         'Ziehe Orte in die gewünschte Reihenfolge oder verwende Alt+↑ und Alt+↓.'),
    'visible': ('Visible', 'Sichtbar'),
    'settings_path': ('Path', 'Pfad'),
    'place_trash': ('Trash', 'Papierkorb'),
    'place_move_left': ('Move left', 'Nach links'),
    'place_move_right': ('Move right', 'Nach rechts'),
    'place_edit': ('Edit …', 'Bearbeiten …'),
}


@lru_cache(maxsize=1)
def desktop_locales():
    try:
        path = Path(__file__).with_name('assets') / 'desktop-localization.json'
        return json.loads(path.read_text(encoding='utf-8'))['locales']
    except (OSError, ValueError, KeyError, TypeError):
        return {}


def language_choices():
    return [(code, locale['name']) for code, locale in desktop_locales().items()] or [('de', 'Deutsch'), ('en', 'English')]


def language_preference(value):
    return value if value in TEXT or value in desktop_locales() else ''


def interface_language(preference):
    if configured := language_preference(preference):
        return configured
    from PySide6.QtCore import QLocale
    locale = (os.environ.get('LC_ALL') or os.environ.get('LC_MESSAGES') or os.environ.get('LANG') or
              QLocale.system().name())
    parts = locale.split('.', 1)[0].split('@', 1)[0].replace('-', '_').lower().split('_')
    language = parts[0]
    if language == 'zh' and not {'hant', 'tw', 'hk', 'mo'}.intersection(parts):
        language = 'zh-Hans'
    return language_preference(language) or 'en'


def text(language, key):
    labels = desktop_locales().get(language, {}).get('messages', {})
    pair = DESKTOP_LABELS.get(key)
    if language in TEXT and pair is not None:
        value = pair[1 if language == 'de' else 0]
    else:
        value = TEXT.get(language, {}).get(key) or labels.get(key) or TEXT['en'].get(key) or (pair[0] if pair else key)
    from .platform_support import WINDOWS
    if WINDOWS and key == 'help_text':
        value = value.replace('Linux-Online-Konten', 'Online-Orte (WinFsp benötigt)').replace('Linux Online Accounts', 'Online locations (requires WinFsp)')
        value = value.replace('von Linux', 'von Windows').replace('Linux permissions', 'Windows permissions')
    return value
