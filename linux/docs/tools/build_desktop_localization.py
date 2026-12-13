"""Extract reusable Qt labels from the pinned OpenCommander macOS reference."""
import argparse
import json
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[3]
OUTPUT = ROOT / 'linux/opencommander/assets/desktop-localization.json'
REFERENCE = '0842dfc56d75f5acac60c99a8aecfd84a7b0affa'
SOURCE = 'ios/OpenCommander/'

# Use the reference only where the text describes the same action on both hosts.
KEYS = {
    'mkdir': 'new_folder', 'copy': 'copy', 'duplicate': 'duplicate', 'move': 'move', 'rename': 'rename_button',
    'trash': 'transfer_delete_title', 'zip': 'zip', 'extract': 'extract_archive', 'undo': 'undo', 'history': 'history_open',
    'new_folder': 'new_folder', 'new_file': 'new_file', 'new_file_default': 'new_file_default',
    'open': 'open', 'preview': 'preview', 'refresh': 'refresh', 'hidden': 'toggle_hidden', 'open_with': 'open_with',
    'open_failed': 'file_open_failed', 'dark': 'dark', 'light': 'light', 'help': 'help', 'folder': 'choose_folder',
    'root': 'properties_filesystem', 'home': 'home_folder', 'downloads': 'downloads_folder', 'tree': 'tree', 'files': 'files',
    'name': 'sort_name', 'size': 'sort_size', 'type': 'sort_type', 'date_column': 'sort_date', 'directory': 'folder_detail',
    'file': 'file', 'link': 'properties_link', 'filter': 'filter_names', 'ready': 'ready', 'empty': 'directory_empty',
    'error': 'transfer_failed', 'cancel': 'cancel', 'done': 'transfer_completed', 'active': 'connection_state_active',
    'replace': 'replace', 'provider_trash': 'move_to_trash', 'restore_provider_trash': 'cloud_open_provider_website',
    'provider_trash_use_online': 'cloud_trash_open_online', 'connection_repair': 'cloud_sign_in_again',
    'connection_provider_site': 'cloud_open_provider_website', 'connection_disconnect': 'media_disconnect',
    'clipboard_copy_files': 'copy', 'clipboard_cut_files': 'cut', 'clipboard_paste_files': 'paste',
    'path_back': 'back', 'path_forward': 'forward',
    'path_up': 'parent_folder', 'path_checking': 'transfer_preparing_paths', 'path_missing': 'path_not_found',
    'zip_save': 'zip_save_title', 'cut': 'cut', 'paste': 'paste', 'info': 'file_info', 'zip_readonly': 'zip_read_only',
    'no_selection': 'zip_no_selection', 'no_history': 'undo_empty', 'undo_target_changed': 'undo_changed',
    'close': 'cloud_share_close_link', 'location_settings': 'location_settings', 'transfers': 'transfer_queue',
    'connections': 'connections', 'places_bar': 'locations', 'manage_places': 'location_settings',
    'tools': 'commander_tools', 'new_menu': 'new_item', 'search': 'commander_search_button',
    'compare': 'commander_compare', 'multi_rename': 'commander_rename', 'mode_tooltip': 'operation_mode_title',
    'pause': 'transfer_pause', 'resume': 'transfer_resume', 'archive_folders': 'properties_archive_contents',
    'clear_filter': 'filter_clear', 'filter_no_matches': 'filter_no_matches', 'tab_new': 'tab_new', 'tab_close': 'tab_close',
    'settings_language': 'language', 'language_system': 'language_system', 'settings_dark': 'dark',
    'settings_filter_places': 'location_search_placeholder', 'settings_manage_online': 'cloud_online_accounts',
    'settings_manage_connections': 'location_manage_connections', 'settings_default_manager': 'folder_default_title',
    'settings_add_folder': 'choose_folder', 'settings_remove_shortcut': 'location_remove', 'settings_close': 'settings_done',
    'settings_add_place': 'location_add', 'settings_edit_place': 'location_edit', 'place_trash': 'trash',
    'place_move_left': 'location_move_left', 'place_move_right': 'location_move_right', 'place_edit': 'location_edit',
    'filter_count': 'filter_active_status', 'selected_count': 'selected_suffix',
}

# These short labels are specific to the shared Qt view.
EXTRA_KEYS = ('left', 'right', 'items', 'visible', 'path_label', 'connection_actions', 'tab_list', 'settings_reorder')
EXTRA = {
    'fr': ('GAUCHE', 'DROITE', 'éléments', 'Visible', 'Chemin', 'Actions', 'Onglets de dossier', 'Faites glisser les emplacements ou utilisez Alt+↑ et Alt+↓ pour les réorganiser.'),
    'es': ('IZQUIERDA', 'DERECHA', 'elementos', 'Visible', 'Ruta', 'Acciones', 'Pestañas de carpetas', 'Arrastra las ubicaciones o pulsa Alt+↑ y Alt+↓ para ordenarlas.'),
    'it': ('SINISTRA', 'DESTRA', 'elementi', 'Visibile', 'Percorso', 'Azioni', 'Schede delle cartelle', 'Trascina le posizioni o usa Alt+↑ e Alt+↓ per riordinarle.'),
    'pt': ('ESQUERDA', 'DIREITA', 'itens', 'Visível', 'Caminho', 'Ações', 'Separadores de pastas', 'Arraste as localizações ou use Alt+↑ e Alt+↓ para as reordenar.'),
    'nl': ('LINKS', 'RECHTS', 'items', 'Zichtbaar', 'Pad', 'Acties', 'Maptabbladen', 'Sleep locaties of gebruik Alt+↑ en Alt+↓ om ze te verplaatsen.'),
    'zh-Hans': ('左侧', '右侧', '项', '显示', '路径', '操作', '文件夹标签页', '拖动位置，或按 Alt+↑ 和 Alt+↓ 调整顺序。'),
    'ja': ('左', '右', '項目', '表示', 'パス', '操作', 'フォルダータブ', '場所をドラッグするか、Alt+↑ と Alt+↓ で並べ替えます。'),
    'ko': ('왼쪽', '오른쪽', '개 항목', '표시', '경로', '작업', '폴더 탭', '위치를 끌거나 Alt+↑ 및 Alt+↓를 눌러 순서를 변경하세요.'),
    'ar': ('اليسار', 'اليمين', 'عناصر', 'ظاهر', 'المسار', 'الإجراءات', 'علامات تبويب المجلدات', 'اسحب المواقع أو استخدم Alt+↑ وAlt+↓ لتغيير ترتيبها.'),
    'hi': ('बायाँ', 'दायाँ', 'आइटम', 'दिखाएँ', 'पथ', 'कार्रवाइयाँ', 'फ़ोल्डर टैब', 'क्रम बदलने के लिए स्थानों को खींचें या Alt+↑ और Alt+↓ दबाएँ।'),
    'ru': ('СЛЕВА', 'СПРАВА', 'элементов', 'Показывать', 'Путь', 'Действия', 'Вкладки папок', 'Перетащите места или используйте Alt+↑ и Alt+↓ для изменения порядка.'),
    'tr': ('SOL', 'SAĞ', 'öğe', 'Görünür', 'Yol', 'İşlemler', 'Klasör sekmeleri', 'Konumları sürükleyin veya sıralamak için Alt+↑ ve Alt+↓ tuşlarını kullanın.'),
    'pl': ('LEWA', 'PRAWA', 'elementów', 'Widoczne', 'Ścieżka', 'Działania', 'Karty folderów', 'Przeciągnij lokalizacje albo użyj Alt+↑ i Alt+↓, aby zmienić kolejność.'),
    'id': ('KIRI', 'KANAN', 'item', 'Tampil', 'Jalur', 'Tindakan', 'Tab folder', 'Seret lokasi atau gunakan Alt+↑ dan Alt+↓ untuk mengubah urutannya.'),
    'vi': ('TRÁI', 'PHẢI', 'mục', 'Hiển thị', 'Đường dẫn', 'Thao tác', 'Thẻ thư mục', 'Kéo vị trí hoặc dùng Alt+↑ và Alt+↓ để sắp xếp lại.'),
    'th': ('ซ้าย', 'ขวา', 'รายการ', 'แสดง', 'พาธ', 'การทำงาน', 'แท็บโฟลเดอร์', 'ลากตำแหน่งหรือกด Alt+↑ และ Alt+↓ เพื่อจัดลำดับใหม่'),
    'uk': ('ЛІВОРУЧ', 'ПРАВОРУЧ', 'елементів', 'Показувати', 'Шлях', 'Дії', 'Вкладки тек', 'Перетягніть розташування або скористайтеся Alt+↑ та Alt+↓, щоб змінити порядок.'),
    'sv': ('VÄNSTER', 'HÖGER', 'objekt', 'Synlig', 'Sökväg', 'Åtgärder', 'Mappflikar', 'Dra platser eller använd Alt+↑ och Alt+↓ för att ändra ordningen.'),
}

ARCHIVE = {
    'fr': 'Archive', 'es': 'Archivo comprimido', 'it': 'Archivio', 'pt': 'Arquivo', 'nl': 'Archief', 'zh-Hans': '压缩包',
    'ja': 'アーカイブ', 'ko': '압축 파일', 'ar': 'أرشيف', 'hi': 'संग्रह', 'ru': 'Архив', 'tr': 'Arşiv', 'pl': 'Archiwum',
    'id': 'Arsip', 'vi': 'Tệp lưu trữ', 'th': 'ไฟล์บีบอัด', 'uk': 'Архів', 'sv': 'Arkiv',
}


def snapshot(path):
    return subprocess.check_output(['git', 'show', f'{REFERENCE}:{SOURCE}{path}'], cwd=ROOT, text=True, encoding='utf-8')


def labels(swift, code):
    if code in ('en', 'de', 'fr', 'es', 'it', 'pt', 'nl'):
        start = swift.index(f'        "{code}": [')
        end = swift.index('\n        ],', start)
        return dict(re.findall(r'^\s{12}"([^"]+)": ("(?:\\.|[^"\\])*"),?$', swift[start:end], re.MULTILINE))
    return {key: json.dumps(value, ensure_ascii=False) for key, value in json.loads(snapshot(f'Localization-{code}.json')).items()}


def format_counts(value, fields):
    seen = []

    def substitute(match):
        position = int(match[1]) - 1 if match[1] else len(seen)
        seen.append(position)
        return '{' + fields[position] + '}'

    result = re.sub(r'%(?:(\d+)\$)?d', substitute, value)
    if sorted(seen) != list(range(len(fields))):
        raise ValueError(f'Unexpected count format: {value}')
    return result


def build():
    swift = snapshot('Localization.swift')
    picker = snapshot('ViewController+DialogsAndHistory.swift').split('static var languageChoices:', 1)[1].split('    func applyLanguage', 1)[0]
    names = {code: name for name, code in re.findall(r'\("([^"]+)", "([^"]+)"\)', picker)}
    if set(names) != {'en', 'de', *EXTRA}:
        raise ValueError('Qt language choices differ from the macOS reference.')
    locales = {}
    for code, name in names.items():
        source = labels(swift, code)
        messages = {key: json.loads(source[alias]) for key, alias in KEYS.items()}
        for key in ('name', 'size', 'type', 'date_column', 'history'):
            messages[key] = messages[key].rstrip(' ↕+−-')
        messages['filter_count'] = format_counts(messages['filter_count'], ('shown', 'total'))
        messages['selected_count'] = format_counts(messages['selected_count'], ('count',))
        if code in EXTRA:
            if len(EXTRA[code]) != len(EXTRA_KEYS):
                raise ValueError(f'Incomplete Qt labels for {code}')
            messages.update(zip(EXTRA_KEYS, EXTRA[code]))
            messages['archive'] = ARCHIVE[code]
            messages['settings_path'] = messages['path_label']
        if any(not value.strip() or re.search(r'%(?:\d+\$)?[ds@]', value) for value in messages.values()):
            raise ValueError(f'Invalid Qt label for {code}')
        locales[code] = {'name': name, 'messages': messages}
    return json.dumps({'reference': REFERENCE, 'locales': locales}, ensure_ascii=False, indent=2) + '\n'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='Verify the committed Qt catalog')
    arguments = parser.parse_args()
    catalog = build()
    if arguments.check:
        if OUTPUT.read_text(encoding='utf-8') != catalog:
            raise SystemExit('Qt localization catalog does not match the macOS reference.')
    else:
        OUTPUT.write_text(catalog, encoding='utf-8')
