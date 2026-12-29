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
    'help_handbook_title': 'help_title', 'help_online_open': 'help_online_open', 'more_apps': 'more_apps',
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
    'cloud_copy_online_path': 'cloud_copy_online_path', 'cloud_share_selection': 'cloud_share_selection',
    'properties_unknown': 'properties_unknown', 'properties_yes': 'properties_yes', 'properties_no': 'properties_no',
    'properties_uri': 'properties_uri', 'properties_accessed': 'properties_accessed',
    'properties_owner': 'properties_owner', 'properties_group': 'properties_group',
    'properties_readable': 'properties_readable', 'properties_writable': 'properties_writable',
    'properties_filesystem': 'properties_filesystem', 'properties_readonly': 'properties_readonly',
    'properties_capacity': 'properties_capacity', 'properties_available': 'properties_available',
    'properties_link_target': 'properties_link_target', 'properties_folder_uncalculated': 'properties_folder_uncalculated',
    'properties_provider_note': 'properties_provider_note', 'properties_archive_entries': 'properties_archive_entries',
    'properties_compressed': 'properties_compressed', 'properties_zip_timestamp_note': 'properties_zip_timestamp_note',
    'calculate_folder_size': 'calculate_folder_size',
    'provider_trash_title': 'cloud_provider_trash', 'provider_trash_restore_hint': 'cloud_provider_restore',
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
    'connection_title': 'connections', 'connection_add': 'connections_add', 'connection_filter': 'connections_search_placeholder',
    'connection_server': 'connect_to_server', 'connection_open': 'connections_open',
    'connection_mount': 'mount_volume', 'connection_eject': 'eject_volume', 'connection_connect': 'connect',
    'connection_group_online': 'cloud_online_accounts', 'connection_group_synced': 'connections_synced_folders',
    'connection_group_servers': 'connections_servers', 'connection_protocol': 'server_setup_protocol',
    'connection_address': 'server_setup_address', 'connection_user': 'remote_user',
    'connection_password': 'server_setup_password', 'connection_connecting': 'server_setup_connecting',
    'connection_checking': 'connection_state_checking', 'connection_active': 'connection_state_active',
    'connection_needs_login': 'connection_state_repair', 'connection_unavailable': 'connection_state_unavailable',
    'connection_mounted': 'connection_state_mounted', 'connection_offline': 'connection_state_disconnected',
    'device_ntfs_readonly': 'volume_read_only', 'device_ntfs_writable': 'volume_read_write',
    'history_error_read_only': 'volume_read_only',
    'connection_setup': 'connection_state_disconnected', 'connection_webdav_invalid': 'remote_webdav_invalid',
    'connection_webdav_auth': 'remote_webdav_auth', 'connection_webdav_tls': 'remote_tls_failed',
    'connection_webdav_timeout': 'remote_webdav_timeout', 'connection_webdav_unavailable': 'server_connection_failed',
    'server_name': 'remote_name', 'server_ca': 'remote_tls_ca', 'server_choose_ca': 'media_select',
    'server_start_folder': 'remote_root', 'server_choose_key': 'remote_choose_key', 'server_port': 'remote_port',
    'server_saved_secret': 'remote_password',
    'tools_title_search': 'commander_search', 'tools_title_compare': 'commander_compare',
    'tools_title_rename': 'commander_rename', 'tools_changed_folder': 'folder_changed',
    'tools_search_folder_changed': 'folder_changed',
    'tools_apply': 'rename_button', 'tools_cancelled': 'history_error_cancelled',
    'tools_cancelling': 'transfer_cancelling', 'tools_missing_query': 'cloud_setup_field_required',
    'media_previous': 'media_previous', 'media_next': 'media_next', 'media_cancel_download': 'cancel',
    'media_retry': 'directory_retry', 'media_downloading': 'remote_download_phase',
    'media_download_cancelled': 'history_error_cancelled', 'media_cancelling_download': 'transfer_cancelling',
    'media_prepare_playback': 'remote_download_phase',
    'filter_count': 'filter_active_status', 'selected_count': 'selected_suffix',
    'transfer_filter_all': 'transfer_filter_all', 'transfer_filter_active': 'transfer_filter_active',
    'transfer_filter_paused': 'transfer_filter_paused', 'transfer_filter_failed': 'transfer_filter_failed',
    'transfer_filter_completed': 'transfer_filter_completed', 'transfer_filter_access': 'transfer_queue',
    'transfer_empty': 'transfer_empty', 'transfer_newer': 'transfer_newer', 'transfer_older': 'transfer_older',
    'transfer_page': 'transfer_page_status', 'transfer_parallel': 'transfer_parallel', 'transfer_clear_complete': 'transfer_remove_completed',
    'transfer_pause_all': 'transfer_pause_all', 'transfer_resume_all': 'transfer_resume_all',
    'transfer_summary_active': 'transfer_filter_active', 'transfer_summary_queued': 'transfer_queued',
    'transfer_summary_paused': 'transfer_filter_paused', 'transfer_summary_failed': 'transfer_filter_failed',
    'transfer_summary_completed': 'transfer_filter_completed',
    'transfer_copy_details': 'transfer_copy_details', 'transfer_details_paths': 'transfer_details_paths',
    'transfer_details_copied': 'transfer_copied_feedback',
    'transfer_state_queued': 'transfer_queued', 'transfer_state_waiting': 'transfer_waiting_paths',
    'transfer_state_running': 'transfer_running', 'transfer_state_pausing': 'transfer_pausing',
    'transfer_state_paused': 'transfer_paused', 'transfer_state_cancelling': 'transfer_cancelling',
    'transfer_state_cancelled': 'history_error_cancelled', 'transfer_state_blocked': 'transfer_failed',
    'transfer_state_blocked_compact': 'transfer_failed',
    'transfer_state_unconfirmed': 'transfer_sync_unconfirmed',
    'transfer_details': 'transfer_details', 'transfer_minimize': 'transfer_compact',
    'transfer_show_details': 'transfer_details', 'transfer_show_compact': 'transfer_compact',
    'transfer_pause_help': 'transfer_control_pending_help',
    'transfer_open_destination': 'transfer_open_destination', 'transfer_forget': 'transfer_forget',
    'phase_planning': 'transfer_phase_planning', 'phase_compressing': 'zip', 'phase_archive_download': 'remote_download_phase',
    'phase_archive_extract': 'extract_archive', 'phase_resuming': 'transfer_phase_verifying',
    'phase_copying': 'transfer_running', 'phase_moving': 'transfer_moving',
    'phase_check_partial': 'transfer_phase_checkingPartial', 'phase_verifying': 'transfer_phase_verifying_data',
    'phase_verify_provider': 'remote_verify_phase', 'phase_publish': 'transfer_phase_publishing',
    'phase_upload': 'remote_upload_phase',
    'transfer_remaining': 'transfer_remaining', 'transfer_files': 'transfer_files', 'transfer_active_time': 'transfer_active_time',
    'transfer_time': 'transfer_active_time', 'transfer_parallel_access': 'transfer_parallel',
    'transfer_verification': 'transfer_check_progress', 'transfer_already_copied': 'transfer_already_copied',
    'transfer_checked': 'transfer_checked', 'transfer_saved_files': 'transfer_files',
    'transfer_previous_error': 'transfer_previous_error', 'transfer_pause_pending': 'transfer_control_pending_help',
    'transfer_preparing_pause': 'transfer_pausing', 'history_archive_failed': 'transfer_failed',
    'transfer_wait': 'transfer_control_wait', 'transfer_waiting_jobs': 'transfer_waiting_for_jobs',
    'transfer_resolve_blockers': 'transfer_resolve_paused_blockers',
    'private_trash': 'private_trash_title', 'history_info': 'transfer_details', 'history_details': 'history_details',
    'history_undo_title': 'undo_progress', 'history_first': 'history_first', 'history_newer': 'history_newer',
    'history_older': 'history_older', 'history_last': 'history_last', 'history_empty': 'history_empty',
    'history_show': 'history_open',
    'history_error_label': 'transfer_filter_failed', 'history_undo_stopped': 'history_error_generic',
    'history_error_missing': 'history_error_missing', 'history_error_permission': 'history_error_permission',
    'history_error_exists': 'history_error_exists', 'history_error_space': 'history_error_space',
    'history_error_busy': 'history_error_busy', 'history_error_cancelled': 'history_error_cancelled',
    'history_undo_unavailable': 'history_undo_unavailable', 'history_trash_empty': 'directory_empty',
    'undo_backup_changed': 'undo_changed', 'undo_source_occupied': 'history_error_exists',
    'undo_interrupted': 'history_error_cancelled',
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

QUEUE_EXTRA_KEYS = ('transfer_destination_unverified', 'transfer_provider_verified', 'phase_export',
                    'history_saved', 'history_partial', 'history_provider_trash', 'history_partial_trash',
                    'history_source', 'history_destination', 'history_backup', 'history_recovery_hint')
QUEUE_EXTRA = {
    'fr': ('Destination non vérifiée', 'Somme de contrôle en ligne vérifiée', 'Préparation des fichiers en ligne',
           'Enregistré · annulation à vérifier', 'Partiellement terminé · annulation en attente', 'Dans la corbeille du service',
           'Partiellement placé dans la corbeille du service', 'Source', 'Destination', 'Version précédente conservée',
           'Utilisez Annuler pour restaurer les fichiers supprimés. Le lecteur d’origine doit être connecté.'),
    'es': ('Destino sin verificar', 'Suma de comprobación en línea verificada', 'Preparando archivos en línea',
           'Guardado · la reversión requiere verificación', 'Completado en parte · reversión pendiente', 'En la papelera del proveedor',
           'Movido en parte a la papelera del proveedor', 'Origen', 'Destino', 'Versión anterior conservada',
           'Usa Deshacer para restaurar los archivos eliminados. La unidad original debe estar conectada.'),
    'it': ('Destinazione non verificata', 'Checksum online verificato', 'Preparazione dei file online',
           'Salvato · annullamento da verificare', 'Completato in parte · annullamento in sospeso', 'Nel cestino del servizio',
           'Spostato in parte nel cestino del servizio', 'Origine', 'Destinazione', 'Versione precedente conservata',
           'Usa Annulla per ripristinare i file rimossi. L’unità originale deve essere collegata.'),
    'pt': ('Destino não verificado', 'Soma de verificação online confirmada', 'A preparar ficheiros online',
           'Guardado · anulação a verificar', 'Concluído em parte · anulação pendente', 'No lixo do fornecedor',
           'Movido em parte para o lixo do fornecedor', 'Origem', 'Destino', 'Versão anterior guardada',
           'Use Anular para restaurar os ficheiros removidos. A unidade original tem de estar ligada.'),
    'nl': ('Bestemming niet geverifieerd', 'Onlinecontrolesom geverifieerd', 'Onlinebestanden voorbereiden',
           'Opgeslagen · ongedaan maken vereist controle', 'Deels voltooid · herstel in afwachting', 'In prullenbak van aanbieder',
           'Deels verplaatst naar de prullenbak van de aanbieder', 'Bron', 'Bestemming', 'Vorige versie bewaard',
           'Gebruik Ongedaan maken om verwijderde bestanden te herstellen. Het oorspronkelijke station moet verbonden zijn.'),
    'zh-Hans': ('目标尚未验证', '已验证云端校验和', '正在准备在线文件', '已保存 · 撤销前需要验证', '部分完成 · 等待撤销',
                '已放入服务提供商的回收站', '部分项目已放入服务提供商的回收站', '来源', '目标', '已保留上一版本',
                '使用撤销恢复已移除的文件。请连接原始驱动器。'),
    'ja': ('宛先は未検証', 'クラウドのチェックサムを検証済み', 'オンラインファイルを準備中', '保存済み · 取り消し前に検証が必要',
           '一部完了 · 取り消し待ち', 'サービスのゴミ箱に移動済み', '一部をサービスのゴミ箱に移動済み',
           'コピー元', '宛先', '以前のバージョンを保持', '削除したファイルは「取り消す」で復元できます。元のドライブを接続してください。'),
    'ko': ('대상이 확인되지 않음', '클라우드 체크섬 확인 완료', '온라인 파일 준비 중', '저장됨 · 실행 취소 전 확인 필요',
           '일부 완료 · 실행 취소 대기 중', '서비스 휴지통에 있음', '일부 항목이 서비스 휴지통으로 이동됨',
           '원본', '대상', '이전 버전 보관됨', '실행 취소를 사용하여 삭제한 파일을 복원하세요. 원래 드라이브가 연결되어 있어야 합니다.'),
    'ar': ('الوجهة غير متحقَّق منها', 'تم التحقق من المجموع الاختباري السحابي', 'جارٍ تحضير الملفات عبر الإنترنت',
           'تم الحفظ · يلزم التحقق قبل التراجع', 'اكتمل جزئيًا · التراجع معلق', 'في سلة مهملات المزوّد',
           'نُقل جزء من العناصر إلى سلة مهملات المزوّد', 'المصدر', 'الوجهة', 'تم الاحتفاظ بالنسخة السابقة',
           'استخدم التراجع لاستعادة الملفات المحذوفة. يجب توصيل محرك الأقراص الأصلي.'),
    'hi': ('गंतव्य सत्यापित नहीं है', 'क्लाउड चेकसम सत्यापित है', 'ऑनलाइन फ़ाइलें तैयार हो रही हैं',
           'सहेजा गया · पूर्ववत करने से पहले सत्यापन आवश्यक है', 'आंशिक रूप से पूरा · पूर्ववत करना लंबित है',
           'सेवा प्रदाता के ट्रैश में', 'कुछ आइटम सेवा प्रदाता के ट्रैश में हैं', 'स्रोत', 'गंतव्य', 'पिछला संस्करण सुरक्षित है',
           'हटाई गई फ़ाइलें लौटाने के लिए पूर्ववत करें। मूल ड्राइव कनेक्ट होनी चाहिए।'),
    'ru': ('Место назначения не проверено', 'Контрольная сумма в облаке проверена', 'Подготовка онлайн-файлов',
           'Сохранено · для отмены нужна проверка', 'Выполнено частично · отмена ожидает', 'В корзине сервиса',
           'Часть объектов перемещена в корзину сервиса', 'Источник', 'Место назначения', 'Предыдущая версия сохранена',
           'Отмените действие, чтобы восстановить удалённые файлы. Исходный диск должен быть подключён.'),
    'tr': ('Hedef doğrulanmadı', 'Bulut sağlama toplamı doğrulandı', 'Çevrimiçi dosyalar hazırlanıyor',
           'Kaydedildi · geri almak için doğrulama gerekli', 'Kısmen tamamlandı · geri alma bekliyor', 'Sağlayıcının çöp kutusunda',
           'Öğelerin bir kısmı sağlayıcının çöp kutusuna taşındı', 'Kaynak', 'Hedef', 'Önceki sürüm saklandı',
           'Kaldırılan dosyaları Geri Al ile kurtarın. Orijinal sürücü bağlı olmalıdır.'),
    'pl': ('Miejsce docelowe niezweryfikowane', 'Suma kontrolna w chmurze zweryfikowana', 'Przygotowywanie plików online',
           'Zapisano · cofnięcie wymaga sprawdzenia', 'Częściowo ukończono · cofnięcie oczekuje', 'W koszu dostawcy',
           'Część elementów przeniesiono do kosza dostawcy', 'Źródło', 'Miejsce docelowe', 'Zachowano poprzednią wersję',
           'Użyj funkcji Cofnij, aby przywrócić usunięte pliki. Oryginalny dysk musi być podłączony.'),
    'id': ('Tujuan belum diverifikasi', 'Checksum cloud telah diverifikasi', 'Menyiapkan file online',
           'Tersimpan · pembatalan tindakan perlu verifikasi', 'Selesai sebagian · pengurungan tertunda', 'Di tempat sampah penyedia',
           'Sebagian dipindahkan ke tempat sampah penyedia', 'Sumber', 'Tujuan', 'Versi sebelumnya dipertahankan',
           'Gunakan Urungkan untuk memulihkan file yang dihapus. Drive asal harus terhubung.'),
    'vi': ('Chưa xác minh đích', 'Đã xác minh tổng kiểm tra đám mây', 'Đang chuẩn bị tệp trực tuyến',
           'Đã lưu · cần xác minh trước khi hoàn tác', 'Hoàn thành một phần · đang chờ hoàn tác', 'Trong thùng rác của nhà cung cấp',
           'Một phần đã được chuyển vào thùng rác của nhà cung cấp', 'Nguồn', 'Đích', 'Đã giữ phiên bản trước',
           'Dùng Hoàn tác để khôi phục tệp đã xoá. Ổ đĩa ban đầu phải được kết nối.'),
    'th': ('ยังไม่ได้ตรวจสอบปลายทาง', 'ตรวจสอบผลรวมตรวจสอบบนคลาวด์แล้ว', 'กำลังเตรียมไฟล์ออนไลน์',
           'บันทึกแล้ว · ต้องตรวจสอบก่อนเลิกทำ', 'เสร็จบางส่วน · รอเลิกทำ', 'อยู่ในถังขยะของผู้ให้บริการ',
           'ย้ายบางรายการไปยังถังขยะของผู้ให้บริการแล้ว', 'ต้นทาง', 'ปลายทาง', 'เก็บเวอร์ชันก่อนหน้าไว้แล้ว',
           'ใช้เลิกทำเพื่อกู้คืนไฟล์ที่นำออก ต้องเชื่อมต่อไดรฟ์เดิม'),
    'uk': ('Місце призначення не перевірено', 'Контрольну суму у хмарі перевірено', 'Підготовка онлайн-файлів',
           'Збережено · для скасування потрібна перевірка', 'Виконано частково · скасування очікує', 'У кошику сервісу',
           'Частину об’єктів переміщено до кошика сервісу', 'Джерело', 'Місце призначення', 'Попередню версію збережено',
           'Скасуйте дію, щоб відновити вилучені файли. Початковий диск має бути під’єднано.'),
    'sv': ('Målet har inte verifierats', 'Molnets kontrollsumma har verifierats', 'Förbereder onlinefiler',
           'Sparad · ångring kräver verifiering', 'Delvis klar · ångring väntar', 'I leverantörens papperskorg',
           'Delvis flyttad till leverantörens papperskorg', 'Källa', 'Mål', 'Tidigare version sparad',
           'Använd Ångra för att återställa borttagna filer. Den ursprungliga enheten måste vara ansluten.'),
}

UNVERIFIED_NOTICE = {
    'fr': 'Les copies non vérifiées restent à destination. Contrôlez-les avant de les supprimer.',
    'es': 'Las copias sin verificar permanecen en el destino. Compruébalas antes de eliminarlas.',
    'it': 'Le copie non verificate restano a destinazione. Controllale prima di rimuoverle.',
    'pt': 'As cópias não verificadas ficam no destino. Verifique-as antes de as remover.',
    'nl': 'Niet-geverifieerde kopieën blijven op de bestemming staan. Controleer ze voordat u ze verwijdert.',
    'zh-Hans': '未经验证的副本会保留在目标位置。请先检查，再决定是否移除。',
    'ja': '未検証のコピーは宛先に残ります。削除する前に確認してください。',
    'ko': '확인되지 않은 사본은 대상 위치에 남습니다. 제거하기 전에 확인하세요.',
    'ar': 'تبقى النسخ غير المتحقق منها في الوجهة. افحصها قبل إزالتها.',
    'hi': 'असत्यापित प्रतियाँ गंतव्य पर रहती हैं। उन्हें हटाने से पहले जाँचें।',
    'ru': 'Непроверенные копии остаются в месте назначения. Проверьте их перед удалением.',
    'tr': 'Doğrulanmamış kopyalar hedefte kalır. Silmeden önce bunları kontrol edin.',
    'pl': 'Niezweryfikowane kopie pozostają w miejscu docelowym. Sprawdź je przed usunięciem.',
    'id': 'Salinan yang belum diverifikasi tetap di tujuan. Periksa sebelum menghapusnya.',
    'vi': 'Các bản sao chưa xác minh vẫn ở đích. Hãy kiểm tra chúng trước khi xoá.',
    'th': 'สำเนาที่ยังไม่ได้ตรวจสอบจะยังอยู่ที่ปลายทาง โปรดตรวจสอบก่อนนำออก',
    'uk': 'Неперевірені копії залишаються в місці призначення. Перевірте їх перед видаленням.',
    'sv': 'Overifierade kopior ligger kvar på målet. Kontrollera dem innan du tar bort dem.',
}


RECOVERY_HINTS = {
    'fr': ('Finalisation à la source', 'Renommage interrompu. Annuler vérifie l’état des fichiers.'),
    'es': ('Finalizando en el origen', 'Cambio de nombre interrumpido. Deshacer comprueba el estado de los archivos.'),
    'it': ('Finalizzazione all’origine', 'Rinomina interrotta. Annulla verifica lo stato dei file.'),
    'pt': ('A finalizar na origem', 'Mudança de nome interrompida. Anular verifica o estado dos ficheiros.'),
    'nl': ('Bezig met afronden op de bron', 'Naam wijzigen onderbroken. Ongedaan maken controleert de staat van de bestanden.'),
    'zh-Hans': ('正在完成源位置的处理', '重命名已中断。撤销前将检查文件状态。'),
    'ja': ('コピー元で最終処理中', '名前の変更が中断されました。取り消す前にファイルの状態を確認します。'),
    'ko': ('원본 위치에서 마무리 중', '이름 변경이 중단되었습니다. 실행 취소 전에 파일 상태를 확인합니다.'),
    'ar': ('جارٍ الإنهاء في الموقع المصدر', 'توقفت إعادة التسمية. يتحقق التراجع من حالة الملفات.'),
    'hi': ('स्रोत पर अंतिम कार्रवाई जारी है', 'नाम बदलना रुक गया। पूर्ववत करते समय फ़ाइलों की स्थिति जाँची जाएगी।'),
    'ru': ('Завершение на исходном диске', 'Переименование прервано. Перед отменой будет проверено состояние файлов.'),
    'tr': ('Kaynakta son işlemler yapılıyor', 'Yeniden adlandırma kesildi. Geri alma dosyaların durumunu denetler.'),
    'pl': ('Kończenie operacji w źródle', 'Zmiana nazwy została przerwana. Cofnięcie sprawdza stan plików.'),
    'id': ('Menyelesaikan proses di sumber', 'Penggantian nama terhenti. Urungkan akan memeriksa keadaan berkas.'),
    'vi': ('Đang hoàn tất tại nguồn', 'Đổi tên bị gián đoạn. Thao tác hoàn tác sẽ kiểm tra trạng thái tệp.'),
    'th': ('กำลังดำเนินการขั้นสุดท้ายที่ต้นทาง', 'การเปลี่ยนชื่อถูกขัดจังหวะ ระบบจะตรวจสอบสถานะไฟล์ก่อนเลิกทำ'),
    'uk': ('Завершення у вихідному розташуванні', 'Перейменування перервано. Перед скасуванням буде перевірено стан файлів.'),
    'sv': ('Slutför åtgärden på källan', 'Namnbytet avbröts. Ångra kontrollerar filernas tillstånd.'),
}

CONNECTION_EXTRA_KEYS = ('connection_group_devices', 'connection_group_volumes', 'connection_group_unmounted',
                         'connection_system_webdav', 'connection_back', 'server_authentication', 'server_token',
                         'server_keyring_credentials')
CONNECTION_EXTRA = {
    'fr': ('Appareils mobiles', 'Disques', 'Disques non montés', 'Monter avec le bureau…', 'Retour aux connexions',
           'Authentification', 'Jeton d’accès', 'Enregistrer les identifiants dans le trousseau'),
    'es': ('Dispositivos móviles', 'Unidades', 'Unidades sin montar', 'Montar con el escritorio…', 'Volver a las conexiones',
           'Autenticación', 'Token de acceso', 'Guardar las credenciales en el llavero'),
    'it': ('Dispositivi mobili', 'Unità', 'Unità non montate', 'Monta tramite il desktop…', 'Torna alle connessioni',
           'Autenticazione', 'Token di accesso', 'Salva le credenziali nel portachiavi'),
    'pt': ('Dispositivos móveis', 'Unidades', 'Unidades não montadas', 'Montar através do ambiente de trabalho…', 'Voltar às ligações',
           'Autenticação', 'Token de acesso', 'Guardar credenciais no porta-chaves'),
    'nl': ('Mobiele apparaten', 'Schijven', 'Niet-gekoppelde schijven', 'Via de desktop koppelen…', 'Terug naar verbindingen',
           'Verificatie', 'Toegangstoken', 'Inloggegevens opslaan in de sleutelbos'),
    'zh-Hans': ('移动设备', '驱动器', '未挂载的驱动器', '通过桌面挂载…', '返回连接列表', '身份验证', '访问令牌', '将凭据保存到密钥环'),
    'ja': ('モバイル端末', 'ドライブ', '未マウントのドライブ', 'デスクトップ経由でマウント…', '接続一覧へ戻る',
           '認証', 'アクセストークン', '認証情報をキーリングに保存'),
    'ko': ('모바일 기기', '드라이브', '마운트되지 않은 드라이브', '데스크톱에서 마운트…', '연결 목록으로 돌아가기',
           '인증', '액세스 토큰', '키링에 자격 증명 저장'),
    'ar': ('أجهزة محمولة', 'محركات الأقراص', 'محركات أقراص غير مثبّتة', 'تثبيت عبر سطح المكتب…', 'العودة إلى الاتصالات',
           'المصادقة', 'رمز الوصول', 'حفظ بيانات الاعتماد في حلقة المفاتيح'),
    'hi': ('मोबाइल डिवाइस', 'ड्राइव', 'माउंट न की गई ड्राइव', 'डेस्कटॉप से माउंट करें…', 'कनेक्शन पर वापस जाएँ',
           'प्रमाणीकरण', 'ऐक्सेस टोकन', 'क्रेडेंशियल कीरिंग में सहेजें'),
    'ru': ('Мобильные устройства', 'Диски', 'Неподключённые диски', 'Подключить через рабочий стол…', 'К списку подключений',
           'Аутентификация', 'Токен доступа', 'Сохранить учётные данные в связке ключей'),
    'tr': ('Mobil aygıtlar', 'Sürücüler', 'Bağlanmamış sürücüler', 'Masaüstü üzerinden bağla…', 'Bağlantılara dön',
           'Kimlik doğrulama', 'Erişim belirteci', 'Kimlik bilgilerini anahtarlığa kaydet'),
    'pl': ('Urządzenia mobilne', 'Dyski', 'Niezamontowane dyski', 'Zamontuj przez środowisko graficzne…', 'Wróć do połączeń',
           'Uwierzytelnianie', 'Token dostępu', 'Zapisz dane logowania w systemowym pęku kluczy'),
    'id': ('Perangkat seluler', 'Drive', 'Drive belum terpasang', 'Pasang melalui desktop…', 'Kembali ke koneksi',
           'Autentikasi', 'Token akses', 'Simpan kredensial di penyimpanan kunci'),
    'vi': ('Thiết bị di động', 'Ổ đĩa', 'Ổ đĩa chưa gắn', 'Gắn qua môi trường desktop…', 'Quay lại danh sách kết nối',
           'Xác thực', 'Mã truy cập', 'Lưu thông tin xác thực vào khoá hệ thống'),
    'th': ('อุปกรณ์เคลื่อนที่', 'ไดรฟ์', 'ไดรฟ์ที่ยังไม่ได้เมานต์', 'เมานต์ผ่านเดสก์ท็อป…', 'กลับไปยังรายการการเชื่อมต่อ',
           'การยืนยันตัวตน', 'โทเค็นการเข้าถึง', 'บันทึกข้อมูลรับรองในพวงกุญแจ'),
    'uk': ('Мобільні пристрої', 'Диски', 'Незмонтовані диски', 'Змонтувати через стільницю…', 'До списку підключень',
           'Автентифікація', 'Токен доступу', 'Зберегти облікові дані у сховищі ключів'),
    'sv': ('Mobila enheter', 'Enheter', 'Omonterade enheter', 'Montera via skrivbordet…', 'Tillbaka till anslutningar',
           'Autentisering', 'Åtkomsttoken', 'Spara autentiseringsuppgifter i nyckelringen'),
}

WEBDAV_HELP = {
    'fr': 'Utilisez un nom d’utilisateur et un mot de passe ou un jeton d’accès.',
    'es': 'Usa un nombre de usuario y una contraseña o un token de acceso.',
    'it': 'Usa un nome utente e una password oppure un token di accesso.',
    'pt': 'Utilize um nome de utilizador e uma palavra-passe, ou um token de acesso.',
    'nl': 'Gebruik een gebruikersnaam en wachtwoord of een toegangstoken.',
    'zh-Hans': '使用用户名和密码，或使用访问令牌。',
    'ja': 'ユーザー名とパスワード、またはアクセストークンを使用します。',
    'ko': '사용자 이름과 암호 또는 액세스 토큰을 사용하세요.',
    'ar': 'استخدم اسم المستخدم وكلمة المرور أو رمز الوصول.',
    'hi': 'उपयोगकर्ता नाम और पासवर्ड या ऐक्सेस टोकन का उपयोग करें।',
    'ru': 'Используйте имя пользователя и пароль или токен доступа.',
    'tr': 'Kullanıcı adı ve parola veya erişim belirteci kullanın.',
    'pl': 'Użyj nazwy użytkownika i hasła lub tokenu dostępu.',
    'id': 'Gunakan nama pengguna dan kata sandi atau token akses.',
    'vi': 'Dùng tên người dùng và mật khẩu hoặc mã truy cập.',
    'th': 'ใช้ชื่อผู้ใช้และรหัสผ่าน หรือใช้โทเค็นการเข้าถึง',
    'uk': 'Використовуйте ім’я користувача й пароль або токен доступу.',
    'sv': 'Använd användarnamn och lösenord eller en åtkomsttoken.',
}

TOOL_LABELS = ('tools_search_path', 'tools_name_pattern', 'tools_match_case', 'tools_start', 'tools_results',
               'tools_incomplete', 'tools_warnings', 'tools_equal', 'tools_different', 'tools_left_only',
               'tools_right_only', 'tools_unreadable', 'tools_rename_pattern', 'tools_find', 'tools_replace_with',
               'tools_counter_start', 'tools_counter_digits')
TOOL_TEXT = {
    'fr': ('Dossier de recherche', 'Nom de fichier (* et ? autorisés)', 'Respecter la casse', 'Démarrer', 'Résultats',
           'Incomplet', 'Avertissements', 'Identique', 'Différent', 'À gauche uniquement', 'À droite uniquement',
           'Illisible ou modifié', 'Modèle de nom', 'Rechercher', 'Remplacer par', 'Début du compteur', 'Chiffres du compteur (1–9)'),
    'es': ('Carpeta de búsqueda', 'Nombre de archivo (admite * y ?)', 'Distinguir mayúsculas y minúsculas', 'Iniciar', 'Resultados',
           'Incompleto', 'Avisos', 'Igual', 'Distinto', 'Solo a la izquierda', 'Solo a la derecha',
           'Ilegible o modificado', 'Patrón de nombre', 'Buscar', 'Reemplazar por', 'Inicio del contador', 'Dígitos del contador (1–9)'),
    'it': ('Cartella di ricerca', 'Nome file (ammette * e ?)', 'Distingui maiuscole e minuscole', 'Avvia', 'Risultati',
           'Incompleto', 'Avvisi', 'Identico', 'Diverso', 'Solo a sinistra', 'Solo a destra',
           'Illeggibile o modificato', 'Schema del nome', 'Trova', 'Sostituisci con', 'Inizio contatore', 'Cifre del contatore (1–9)'),
    'pt': ('Pasta de pesquisa', 'Nome do ficheiro (aceita * e ?)', 'Distinguir maiúsculas de minúsculas', 'Iniciar', 'Resultados',
           'Incompleto', 'Avisos', 'Igual', 'Diferente', 'Apenas à esquerda', 'Apenas à direita',
           'Ilegível ou alterado', 'Padrão do nome', 'Localizar', 'Substituir por', 'Início do contador', 'Dígitos do contador (1–9)'),
    'nl': ('Zoekmap', 'Bestandsnaam (* en ? toegestaan)', 'Hoofdlettergevoelig', 'Starten', 'Resultaten',
           'Onvolledig', 'Waarschuwingen', 'Gelijk', 'Verschillend', 'Alleen links', 'Alleen rechts',
           'Onleesbaar of gewijzigd', 'Naampatroon', 'Zoeken naar', 'Vervangen door', 'Beginwaarde teller', 'Cijfers van teller (1–9)'),
    'zh-Hans': ('搜索文件夹', '文件名（支持 * 和 ?）', '区分大小写', '开始', '结果',
                '不完整', '警告', '相同', '不同', '仅左侧', '仅右侧', '无法读取或已更改', '名称模式', '查找', '替换为', '计数器起始值', '计数器位数（1–9）'),
    'ja': ('検索フォルダー', 'ファイル名（* と ? が使用可能）', '大文字と小文字を区別する', '開始', '結果',
           '不完全', '警告', '同じ', '異なる', '左のみ', '右のみ', '読み取れないか変更済み', '名前のパターン', '検索', '置換後', '開始番号', '番号の桁数（1–9）'),
    'ko': ('검색 폴더', '파일 이름(* 및 ? 사용 가능)', '대소문자 구분', '시작', '결과',
           '불완전', '경고', '같음', '다름', '왼쪽에만 있음', '오른쪽에만 있음', '읽을 수 없거나 변경됨', '이름 패턴', '찾기', '바꿀 내용', '시작 번호', '번호 자릿수(1–9)'),
    'ar': ('مجلد البحث', 'اسم الملف (يمكن استخدام * و?)', 'مطابقة حالة الأحرف', 'ابدأ', 'نتائج',
           'غير مكتمل', 'تحذيرات', 'متطابق', 'مختلف', 'في اليسار فقط', 'في اليمين فقط',
           'متعذّر قراءته أو تغيّر', 'نمط الاسم', 'بحث عن', 'استبدال بـ', 'بداية العدّاد', 'خانات العدّاد (1–9)'),
    'hi': ('खोज फ़ोल्डर', 'फ़ाइल का नाम (* और ? इस्तेमाल कर सकते हैं)', 'अक्षरों का केस मिलाएँ', 'शुरू करें', 'परिणाम',
           'अधूरा', 'चेतावनियाँ', 'समान', 'अलग', 'केवल बाईं ओर', 'केवल दाईं ओर',
           'पढ़ा नहीं जा सका या बदल गया', 'नाम का पैटर्न', 'ढूँढें', 'इससे बदलें', 'गिनती की शुरुआत', 'गिनती के अंक (1–9)'),
    'ru': ('Папка поиска', 'Имя файла (допустимы * и ?)', 'Учитывать регистр', 'Начать', 'Результаты',
           'Неполный результат', 'Предупреждения', 'Совпадают', 'Различаются', 'Только слева', 'Только справа',
           'Не читается или изменён', 'Шаблон имени', 'Найти', 'Заменить на', 'Начальное число', 'Разрядность счётчика (1–9)'),
    'tr': ('Arama klasörü', 'Dosya adı (* ve ? kullanılabilir)', 'Büyük/küçük harfe duyarlı', 'Başlat', 'Sonuçlar',
           'Eksik', 'Uyarılar', 'Aynı', 'Farklı', 'Yalnızca solda', 'Yalnızca sağda',
           'Okunamıyor veya değişmiş', 'Ad kalıbı', 'Bul', 'Şununla değiştir', 'Sayaç başlangıcı', 'Sayaç basamak sayısı (1–9)'),
    'pl': ('Folder wyszukiwania', 'Nazwa pliku (dozwolone * i ?)', 'Uwzględniaj wielkość liter', 'Rozpocznij', 'Wyniki',
           'Niepełne', 'Ostrzeżenia', 'Identyczne', 'Różne', 'Tylko po lewej', 'Tylko po prawej',
           'Nieczytelny lub zmieniony', 'Wzorzec nazwy', 'Znajdź', 'Zamień na', 'Początek licznika', 'Cyfry licznika (1–9)'),
    'id': ('Folder pencarian', 'Nama berkas (* dan ? diizinkan)', 'Cocokkan huruf besar/kecil', 'Mulai', 'Hasil',
           'Tidak lengkap', 'Peringatan', 'Sama', 'Berbeda', 'Hanya di kiri', 'Hanya di kanan',
           'Tak terbaca atau berubah', 'Pola nama', 'Cari', 'Ganti dengan', 'Awal penghitung', 'Digit penghitung (1–9)'),
    'vi': ('Thư mục tìm kiếm', 'Tên tệp (hỗ trợ * và ?)', 'Phân biệt chữ hoa và chữ thường', 'Bắt đầu', 'Kết quả',
           'Chưa đầy đủ', 'Cảnh báo', 'Giống nhau', 'Khác nhau', 'Chỉ ở bên trái', 'Chỉ ở bên phải',
           'Không đọc được hoặc đã đổi', 'Mẫu tên', 'Tìm', 'Thay bằng', 'Số bắt đầu', 'Số chữ số của bộ đếm (1–9)'),
    'th': ('โฟลเดอร์ค้นหา', 'ชื่อไฟล์ (ใช้ * และ ? ได้)', 'แยกตัวพิมพ์เล็กและใหญ่', 'เริ่ม', 'ผลลัพธ์',
           'ไม่สมบูรณ์', 'คำเตือน', 'เหมือนกัน', 'ต่างกัน', 'เฉพาะด้านซ้าย', 'เฉพาะด้านขวา',
           'อ่านไม่ได้หรือมีการเปลี่ยนแปลง', 'รูปแบบชื่อ', 'ค้นหา', 'แทนที่ด้วย', 'เลขเริ่มต้น', 'จำนวนหลักของตัวนับ (1–9)'),
    'uk': ('Тека пошуку', 'Назва файла (можна використовувати * і ?)', 'Враховувати регістр', 'Почати', 'Результати',
           'Неповний результат', 'Попередження', 'Однакові', 'Різні', 'Лише ліворуч', 'Лише праворуч',
           'Не читається або змінено', 'Шаблон назви', 'Знайти', 'Замінити на', 'Початкове число', 'Розрядність лічильника (1–9)'),
    'sv': ('Sökmapp', 'Filnamn (* och ? är tillåtna)', 'Skilj på stora och små bokstäver', 'Starta', 'Resultat',
           'Ofullständigt', 'Varningar', 'Identiska', 'Olika', 'Bara till vänster', 'Bara till höger',
           'Oläsbar eller ändrad', 'Namnmönster', 'Sök efter', 'Ersätt med', 'Räknarens startvärde', 'Antal siffror (1–9)'),
}

SEARCH_FILE_CHANGED = {
    'fr': 'Le fichier a changé depuis la recherche.', 'es': 'El archivo ha cambiado desde la búsqueda.',
    'it': 'Il file è cambiato dopo la ricerca.', 'pt': 'O ficheiro foi alterado desde a pesquisa.',
    'nl': 'Het bestand is gewijzigd sinds de zoekopdracht.', 'zh-Hans': '文件在搜索后已更改。',
    'ja': '検索後にファイルが変更されました。', 'ko': '검색 후 파일이 변경되었습니다.',
    'ar': 'تغيّر الملف منذ البحث.', 'hi': 'खोज के बाद फ़ाइल बदल गई है।',
    'ru': 'Файл изменился после поиска.', 'tr': 'Dosya aramadan sonra değişti.',
    'pl': 'Plik zmienił się od czasu wyszukiwania.', 'id': 'Berkas telah berubah sejak pencarian.',
    'vi': 'Tệp đã thay đổi kể từ lúc tìm kiếm.', 'th': 'ไฟล์เปลี่ยนแปลงหลังจากการค้นหา',
    'uk': 'Файл змінився після пошуку.', 'sv': 'Filen har ändrats sedan sökningen.',
}

TOOL_HELP = {
    'fr': ('Recherche dans le dossier choisi et ses sous-dossiers. Les liens symboliques sont ignorés.',
           'Compare les sous-dossiers et le contenu des fichiers. Des téléchargements peuvent être nécessaires.',
           '[N] Nom de base · [E] Extension avec le point · [C] Compteur'),
    'es': ('Busca en la carpeta elegida y sus subcarpetas. No sigue enlaces simbólicos.',
           'Compara las subcarpetas y el contenido de los archivos. Puede descargar archivos de la nube.',
           '[N] Nombre base · [E] Extensión con punto · [C] Contador'),
    'it': ('Cerca nella cartella scelta e nelle sottocartelle. Non segue i collegamenti simbolici.',
           'Confronta sottocartelle e contenuto dei file. I file online potrebbero essere scaricati.',
           '[N] Nome base · [E] Estensione con punto · [C] Contatore'),
    'pt': ('Pesquisa na pasta escolhida e nas subpastas. Não segue ligações simbólicas.',
           'Compara as subpastas e o conteúdo dos ficheiros. Pode transferir ficheiros da nuvem.',
           '[N] Nome base · [E] Extensão com ponto · [C] Contador'),
    'nl': ('Zoekt in de gekozen map en submappen. Volgt geen symbolische koppelingen.',
           'Vergelijkt submappen en bestandsinhoud. Onlinebestanden moeten mogelijk worden gedownload.',
           '[N] Basisnaam · [E] Extensie met punt · [C] Teller'),
    'zh-Hans': ('搜索所选文件夹及其子文件夹，不跟随符号链接。',
                '比较子文件夹和文件内容，可能需要下载云端文件。', '[N] 基本名称 · [E] 带点的扩展名 · [C] 计数器'),
    'ja': ('選択したフォルダーとそのサブフォルダーを検索します。シンボリックリンクはたどりません。',
           'サブフォルダーとファイル内容を比較します。クラウド上のファイルがダウンロードされることがあります。',
           '[N] 拡張子を除く名前 · [E] ピリオドを含む拡張子 · [C] 連番'),
    'ko': ('선택한 폴더와 하위 폴더를 검색합니다. 심볼릭 링크는 따라가지 않습니다.',
           '하위 폴더와 파일 내용을 비교합니다. 클라우드 파일이 다운로드될 수 있습니다.',
           '[N] 기본 이름 · [E] 점을 포함한 확장자 · [C] 일련번호'),
    'ar': ('يبحث في المجلد المختار ومجلداته الفرعية. لا يتتبّع الروابط الرمزية.',
           'يقارن المجلدات الفرعية ومحتوى الملفات. قد يتطلب تنزيل ملفات من السحابة.',
           '[N] الاسم الأساسي · [E] الامتداد مع النقطة · [C] العدّاد'),
    'hi': ('चुने गए फ़ोल्डर और उसके सबफ़ोल्डर में खोजता है। सांकेतिक लिंक का अनुसरण नहीं करता।',
           'सबफ़ोल्डर और फ़ाइल की सामग्री की तुलना करता है। क्लाउड फ़ाइलें डाउनलोड करनी पड़ सकती हैं।',
           '[N] मूल नाम · [E] बिंदु सहित एक्सटेंशन · [C] गिनती'),
    'ru': ('Поиск в выбранной папке и её подпапках. Символьные ссылки не раскрываются.',
           'Сравнивает подпапки и содержимое файлов. Облачные файлы могут быть загружены.',
           '[N] Имя без расширения · [E] Расширение с точкой · [C] Счётчик'),
    'tr': ('Seçili klasörde ve alt klasörlerinde arar. Sembolik bağlantıları izlemez.',
           'Alt klasörleri ve dosya içeriklerini karşılaştırır. Bulut dosyalarının indirilmesi gerekebilir.',
           '[N] Temel ad · [E] Noktalı uzantı · [C] Sayaç'),
    'pl': ('Przeszukuje wybrany folder i jego podfoldery. Pomija dowiązania symboliczne.',
           'Porównuje podfoldery i zawartość plików. Pliki w chmurze mogą wymagać pobrania.',
           '[N] Nazwa podstawowa · [E] Rozszerzenie z kropką · [C] Licznik'),
    'id': ('Mencari di folder terpilih dan subfoldernya. Tautan simbolik tidak diikuti.',
           'Membandingkan subfolder dan isi berkas. Berkas di cloud mungkin perlu diunduh.',
           '[N] Nama dasar · [E] Ekstensi dengan titik · [C] Penghitung'),
    'vi': ('Tìm trong thư mục đã chọn và các thư mục con. Bỏ qua liên kết tượng trưng.',
           'So sánh các thư mục con và nội dung tệp. Có thể cần tải tệp trên đám mây xuống.',
           '[N] Tên gốc · [E] Phần mở rộng có dấu chấm · [C] Bộ đếm'),
    'th': ('ค้นหาในโฟลเดอร์ที่เลือกและโฟลเดอร์ย่อย โดยไม่ตามลิงก์สัญลักษณ์',
           'เปรียบเทียบโฟลเดอร์ย่อยและเนื้อหาไฟล์ อาจต้องดาวน์โหลดไฟล์จากคลาวด์',
           '[N] ชื่อหลัก · [E] นามสกุลรวมจุด · [C] ตัวนับ'),
    'uk': ('Пошук у вибраній теці та її підтеках. Символічні посилання пропускаються.',
           'Порівнює підтеки й вміст файлів. Може знадобитися завантажити файли з хмари.',
           '[N] Назва без розширення · [E] Розширення з крапкою · [C] Лічильник'),
    'sv': ('Söker i den valda mappen och dess undermappar. Symboliska länkar följs inte.',
           'Jämför undermappar och filinnehåll. Molnfiler kan behöva hämtas.',
           '[N] Basnamn · [E] Filändelse med punkt · [C] Räknare'),
}

SAFE_EJECT = {
    'fr': 'Éjecter en toute sécurité', 'es': 'Expulsar de forma segura', 'it': 'Espelli in sicurezza',
    'pt': 'Ejetar com segurança', 'nl': 'Veilig uitwerpen', 'zh-Hans': '安全弹出', 'ja': '安全に取り出す',
    'ko': '안전하게 꺼내기', 'ar': 'إخراج بأمان', 'hi': 'सुरक्षित रूप से निकालें', 'ru': 'Безопасно извлечь',
    'tr': 'Güvenle çıkar', 'pl': 'Wysuń bezpiecznie', 'id': 'Keluarkan dengan aman', 'vi': 'Tháo an toàn',
    'th': 'นำออกอย่างปลอดภัย', 'uk': 'Безпечно вилучити', 'sv': 'Mata ut säkert',
}

PLAYBACK_LABELS = ('media_play', 'media_position', 'media_volume', 'media_mute', 'media_unmute', 'preview_file_changed')
PLAYBACK_TEXT = {
    'fr': ('Lire', 'Position de lecture', 'Volume', 'Couper le son', 'Rétablir le son', 'Le fichier a changé pendant le chargement. Rouvrez l’aperçu.'),
    'es': ('Reproducir', 'Posición de reproducción', 'Volumen', 'Silenciar', 'Activar sonido', 'El archivo cambió durante la carga. Vuelve a abrir la vista previa.'),
    'it': ('Riproduci', 'Posizione di riproduzione', 'Volume', 'Disattiva audio', 'Riattiva audio', 'Il file è cambiato durante il caricamento. Riapri l’anteprima.'),
    'pt': ('Reproduzir', 'Posição de reprodução', 'Volume', 'Silenciar', 'Ativar som', 'O ficheiro foi alterado durante o carregamento. Volte a abrir a pré-visualização.'),
    'nl': ('Afspelen', 'Afspeelpositie', 'Volume', 'Dempen', 'Dempen opheffen', 'Het bestand is gewijzigd tijdens het laden. Open het voorbeeld opnieuw.'),
    'zh-Hans': ('播放', '播放位置', '音量', '静音', '取消静音', '文件在加载时已更改，请重新打开预览。'),
    'ja': ('再生', '再生位置', '音量', '消音', '消音を解除', '読み込み中にファイルが変更されました。プレビューを開き直してください。'),
    'ko': ('재생', '재생 위치', '음량', '음소거', '음소거 해제', '불러오는 동안 파일이 변경되었습니다. 미리 보기를 다시 여세요.'),
    'ar': ('تشغيل', 'موضع التشغيل', 'مستوى الصوت', 'كتم الصوت', 'إلغاء كتم الصوت', 'تغيّر الملف أثناء التحميل. أعد فتح المعاينة.'),
    'hi': ('चलाएँ', 'चलने की स्थिति', 'आवाज़', 'म्यूट करें', 'म्यूट हटाएँ', 'लोड करते समय फ़ाइल बदल गई। पूर्वावलोकन फिर से खोलें।'),
    'ru': ('Воспроизвести', 'Позиция воспроизведения', 'Громкость', 'Выключить звук', 'Включить звук', 'Файл изменился во время загрузки. Откройте просмотр заново.'),
    'tr': ('Oynat', 'Oynatma konumu', 'Ses düzeyi', 'Sesi kapat', 'Sesi aç', 'Dosya yükleme sırasında değişti. Önizlemeyi yeniden açın.'),
    'pl': ('Odtwórz', 'Pozycja odtwarzania', 'Głośność', 'Wycisz', 'Włącz dźwięk', 'Plik zmienił się podczas wczytywania. Otwórz podgląd ponownie.'),
    'id': ('Putar', 'Posisi pemutaran', 'Volume', 'Bisukan', 'Aktifkan suara', 'Berkas berubah saat dimuat. Buka kembali pratinjau.'),
    'vi': ('Phát', 'Vị trí phát', 'Âm lượng', 'Tắt tiếng', 'Bật tiếng', 'Tệp đã thay đổi trong khi tải. Hãy mở lại bản xem trước.'),
    'th': ('เล่น', 'ตำแหน่งการเล่น', 'ระดับเสียง', 'ปิดเสียง', 'เปิดเสียง', 'ไฟล์เปลี่ยนแปลงระหว่างโหลด โปรดเปิดตัวอย่างใหม่'),
    'uk': ('Відтворити', 'Позиція відтворення', 'Гучність', 'Вимкнути звук', 'Увімкнути звук', 'Файл змінився під час завантаження. Відкрийте попередній перегляд знову.'),
    'sv': ('Spela upp', 'Uppspelningsposition', 'Volym', 'Stäng av ljudet', 'Slå på ljudet', 'Filen ändrades under inläsningen. Öppna förhandsvisningen igen.'),
}


# Desktop labels contributed after the pinned macOS snapshot.
DESKTOP_ADDITIONS_AFTER = {
    'connection_address': ('connection_address_hint', 'connection_cloud_folder', 'connection_available_locally', 'connection_network_connect'),
    'tools_changed_folder': ('tools_content_matches',),
    'transfer_previous_error': ('transfer_error_connection', 'transfer_error_remote_io'),
}
DESKTOP_ADDITIONS = {
    'de': (
        "IP-Adresse, Domain oder vollständige URL",
        "Cloud-Ordner",
        "Lokal verfügbar",
        "Netzlaufwerk verbinden",
        "Übereinstimmender Inhalt",
        "Die Übertragung hat die Netzwerkverbindung verloren. Wieder verbinden und Fortsetzen wählen.",
        "Dateizugriff bei einer Übertragung mit einem Online-Ort fehlgeschlagen. Verbindung, Rechte und freien Speicher prüfen und Fortsetzen wählen.",
    ),
    'en': (
        "IP address, domain or full URL",
        "Cloud folder",
        "Available locally",
        "Connect network location",
        "Matching contents",
        "The transfer lost its network connection. Reconnect, then choose Resume.",
        "File access failed during a transfer involving an online location. Check the connection, permissions and free space, then choose Resume.",
    ),
    'fr': (
        "Adresse IP, domaine ou URL complète",
        "Dossier cloud",
        "Disponible localement",
        "Connecter un emplacement réseau",
        "Contenu identique",
        "La connexion réseau du transfert a été interrompue. Rétablissez-la, puis choisissez Reprendre.",
        "L’accès au fichier a échoué pendant un transfert avec un emplacement en ligne. Vérifiez la connexion, les autorisations et l’espace libre, puis choisissez Reprendre.",
    ),
    'es': (
        "Dirección IP, dominio o URL completa",
        "Carpeta en la nube",
        "Disponible localmente",
        "Conectar ubicación de red",
        "Contenido coincidente",
        "La transferencia perdió la conexión de red. Vuelve a conectarte y selecciona Reanudar.",
        "No se pudo acceder al archivo durante una transferencia con una ubicación en línea. Comprueba la conexión, los permisos y el espacio libre, y selecciona Reanudar.",
    ),
    'it': (
        "Indirizzo IP, dominio o URL completo",
        "Cartella cloud",
        "Disponibile in locale",
        "Connetti percorso di rete",
        "Contenuto corrispondente",
        "La connessione di rete del trasferimento è stata interrotta. Riconnettiti e seleziona Riprendi.",
        "Accesso al file non riuscito durante un trasferimento con un percorso online. Controlla connessione, permessi e spazio libero, quindi seleziona Riprendi.",
    ),
    'pt': (
        "Endereço IP, domínio ou URL completo",
        "Pasta na nuvem",
        "Disponível localmente",
        "Ligar localização de rede",
        "Conteúdo correspondente",
        "A transferência perdeu a ligação à rede. Restabeleça a ligação e escolha Retomar.",
        "Falha no acesso ao ficheiro durante uma transferência com uma localização online. Verifique a ligação, as permissões e o espaço livre e escolha Retomar.",
    ),
    'nl': (
        "IP-adres, domein of volledige URL",
        "Cloudmap",
        "Lokaal beschikbaar",
        "Netwerklocatie verbinden",
        "Overeenkomende inhoud",
        "De netwerkverbinding voor de overdracht is verbroken. Maak opnieuw verbinding en kies Hervatten.",
        "Een bestand kon niet worden geopend tijdens een overdracht met een onlinelocatie. Controleer de verbinding, machtigingen en vrije ruimte en kies Hervatten.",
    ),
    'zh-Hans': (
        "IP 地址、域名或完整 URL",
        "云文件夹",
        "可在本地使用",
        "连接网络位置",
        "内容一致",
        "传输的网络连接已中断。请重新连接，然后选择“继续”。",
        "与在线位置传输时无法访问文件。请检查连接、权限和可用空间，然后选择“继续”。",
    ),
    'ja': (
        "IP アドレス、ドメイン、または完全な URL",
        "クラウドフォルダー",
        "ローカルで利用可能",
        "ネットワークの場所に接続",
        "内容が一致",
        "転送中にネットワーク接続が切断されました。再接続して「再開」を選択してください。",
        "オンラインの場所との転送中にファイルにアクセスできませんでした。接続、権限、空き容量を確認して「再開」を選択してください。",
    ),
    'ko': (
        "IP 주소, 도메인 또는 전체 URL",
        "클라우드 폴더",
        "로컬에서 사용 가능",
        "네트워크 위치 연결",
        "내용 일치",
        "전송 중 네트워크 연결이 끊겼습니다. 다시 연결한 뒤 재개를 선택하세요.",
        "온라인 위치와 전송하는 동안 파일에 액세스하지 못했습니다. 연결, 권한, 여유 공간을 확인한 뒤 재개를 선택하세요.",
    ),
    'ar': (
        "عنوان IP أو نطاق أو عنوان URL كامل",
        "مجلد سحابي",
        "متاح محليًا",
        "الاتصال بموقع على الشبكة",
        "المحتوى متطابق",
        "انقطع اتصال الشبكة أثناء النقل. أعد الاتصال ثم اختر استئناف.",
        "تعذّر الوصول إلى الملف أثناء النقل من موقع على الإنترنت أو إليه. تحقّق من الاتصال والأذونات والمساحة المتاحة، ثم اختر استئناف.",
    ),
    'hi': (
        "IP पता, डोमेन या पूरा URL",
        "क्लाउड फ़ोल्डर",
        "स्थानीय रूप से उपलब्ध",
        "नेटवर्क स्थान से कनेक्ट करें",
        "सामग्री मेल खाती है",
        "स्थानांतरण का नेटवर्क कनेक्शन टूट गया। फिर से कनेक्ट करें और जारी रखें चुनें।",
        "ऑनलाइन स्थान से जुड़े स्थानांतरण के दौरान फ़ाइल ऐक्सेस विफल रहा। कनेक्शन, अनुमतियाँ और खाली जगह जाँचें, फिर जारी रखें चुनें।",
    ),
    'ru': (
        "IP-адрес, домен или полный URL",
        "Облачная папка",
        "Доступно локально",
        "Подключить сетевое расположение",
        "Содержимое совпадает",
        "Сетевое соединение для передачи прервано. Восстановите соединение и выберите «Продолжить».",
        "Не удалось получить доступ к файлу при передаче через сетевое расположение. Проверьте соединение, разрешения и свободное место, затем выберите «Продолжить».",
    ),
    'tr': (
        "IP adresi, alan adı veya tam URL",
        "Bulut klasörü",
        "Yerel olarak kullanılabilir",
        "Ağ konumuna bağlan",
        "İçerik eşleşiyor",
        "Aktarımın ağ bağlantısı kesildi. Yeniden bağlanın ve Devam Et’i seçin.",
        "Çevrimiçi konumla aktarım sırasında dosyaya erişilemedi. Bağlantıyı, izinleri ve boş alanı kontrol edin, ardından Devam Et’i seçin.",
    ),
    'pl': (
        "Adres IP, domena lub pełny URL",
        "Folder w chmurze",
        "Dostępny lokalnie",
        "Połącz z lokalizacją sieciową",
        "Zgodna zawartość",
        "Połączenie sieciowe transferu zostało przerwane. Połącz się ponownie i wybierz Wznów.",
        "Nie udało się uzyskać dostępu do pliku podczas transferu z lokalizacją online. Sprawdź połączenie, uprawnienia i wolne miejsce, a następnie wybierz Wznów.",
    ),
    'id': (
        "Alamat IP, domain, atau URL lengkap",
        "Folder cloud",
        "Tersedia secara lokal",
        "Hubungkan lokasi jaringan",
        "Konten cocok",
        "Koneksi jaringan untuk transfer terputus. Hubungkan kembali, lalu pilih Lanjutkan.",
        "Akses file gagal saat transfer dengan lokasi online. Periksa koneksi, izin, dan ruang kosong, lalu pilih Lanjutkan.",
    ),
    'vi': (
        "Địa chỉ IP, tên miền hoặc URL đầy đủ",
        "Thư mục đám mây",
        "Có sẵn cục bộ",
        "Kết nối vị trí mạng",
        "Nội dung trùng khớp",
        "Kết nối mạng trong khi truyền đã bị ngắt. Hãy kết nối lại rồi chọn Tiếp tục.",
        "Không thể truy cập tệp khi truyền với một vị trí trực tuyến. Hãy kiểm tra kết nối, quyền và dung lượng trống rồi chọn Tiếp tục.",
    ),
    'th': (
        "ที่อยู่ IP โดเมน หรือ URL แบบเต็ม",
        "โฟลเดอร์บนคลาวด์",
        "พร้อมใช้งานในเครื่อง",
        "เชื่อมต่อตำแหน่งเครือข่าย",
        "เนื้อหาตรงกัน",
        "การถ่ายโอนถูกตัดการเชื่อมต่อเครือข่าย เชื่อมต่ออีกครั้งแล้วเลือกดำเนินการต่อ",
        "เข้าถึงไฟล์ไม่ได้ระหว่างถ่ายโอนกับตำแหน่งออนไลน์ ตรวจสอบการเชื่อมต่อ สิทธิ์ และพื้นที่ว่าง แล้วเลือกดำเนินการต่อ",
    ),
    'uk': (
        "IP-адреса, домен або повна URL-адреса",
        "Хмарна папка",
        "Доступно локально",
        "Підключити мережеве розташування",
        "Вміст збігається",
        "Мережеве з’єднання під час передавання перервано. Під’єднайтеся знову й виберіть «Продовжити».",
        "Не вдалося отримати доступ до файлу під час передавання через мережеве розташування. Перевірте з’єднання, дозволи й вільне місце та виберіть «Продовжити».",
    ),
    'sv': (
        "IP-adress, domän eller fullständig URL",
        "Molnmapp",
        "Tillgänglig lokalt",
        "Anslut nätverksplats",
        "Matchande innehåll",
        "Överföringen förlorade nätverksanslutningen. Anslut igen och välj Fortsätt.",
        "Filåtkomst misslyckades under en överföring med en nätplats. Kontrollera anslutningen, behörigheterna och ledigt utrymme och välj Fortsätt.",
    ),
}


PREVIEW_OPEN_EXTERNAL = {
    'fr': 'Ouvrir dans l’application par défaut',
    'es': 'Abrir en la aplicación predeterminada',
    'it': 'Apri nell’applicazione predefinita',
    'pt': 'Abrir na aplicação predefinida',
    'nl': 'Openen in de standaardapp',
    'zh-Hans': '使用默认应用打开',
    'ja': '既定のアプリで開く',
    'ko': '기본 앱에서 열기',
    'ar': 'فتح بالتطبيق الافتراضي',
    'hi': 'डिफ़ॉल्ट ऐप में खोलें',
    'ru': 'Открыть в приложении по умолчанию',
    'tr': 'Varsayılan uygulamada aç',
    'pl': 'Otwórz w domyślnej aplikacji',
    'id': 'Buka dengan aplikasi default',
    'vi': 'Mở bằng ứng dụng mặc định',
    'th': 'เปิดด้วยแอปเริ่มต้น',
    'uk': 'Відкрити в типовій програмі',
    'sv': 'Öppna i standardprogrammet',
}


PREVIEW_REMOVE_CHANGED = {
    'fr': 'Le fichier sélectionné a changé. Rouvrez son aperçu avant de le supprimer.',
    'es': 'El archivo seleccionado ha cambiado. Vuelve a abrir la vista previa antes de eliminarlo.',
    'it': 'Il file selezionato è cambiato. Riapri l’anteprima prima di eliminarlo.',
    'pt': 'O ficheiro selecionado foi alterado. Volte a abrir a pré-visualização antes de o eliminar.',
    'nl': 'Het geselecteerde bestand is gewijzigd. Open het voorbeeld opnieuw voordat je het verwijdert.',
    'zh-Hans': '所选文件已更改。请重新打开预览后再删除。',
    'ja': '選択したファイルが変更されました。削除する前にプレビューを開き直してください。',
    'ko': '선택한 파일이 변경되었습니다. 삭제하기 전에 미리보기를 다시 여세요.',
    'ar': 'تغيّر الملف المحدد. أعد فتح المعاينة قبل حذفه.',
    'hi': 'चुनी गई फ़ाइल बदल गई है। हटाने से पहले इसका पूर्वावलोकन दोबारा खोलें।',
    'ru': 'Выбранный файл изменён. Перед удалением снова откройте его для просмотра.',
    'tr': 'Seçilen dosya değişti. Silmeden önce önizlemeyi yeniden açın.',
    'pl': 'Wybrany plik został zmieniony. Przed usunięciem otwórz ponownie jego podgląd.',
    'id': 'File yang dipilih telah berubah. Buka kembali pratinjau sebelum menghapusnya.',
    'vi': 'Tệp đã chọn đã thay đổi. Hãy mở lại bản xem trước trước khi xóa tệp.',
    'th': 'ไฟล์ที่เลือกมีการเปลี่ยนแปลง โปรดเปิดหน้าตัวอย่างอีกครั้งก่อนลบไฟล์',
    'uk': 'Вибраний файл змінено. Перш ніж видалити його, знову відкрийте попередній перегляд.',
    'sv': 'Den valda filen har ändrats. Öppna förhandsvisningen igen innan du tar bort filen.',
}


def snapshot(path):
    return subprocess.check_output(['git', 'show', f'{REFERENCE}:{SOURCE}{path}'], cwd=ROOT, text=True, encoding='utf-8')


def labels(swift, code):
    if code in ('en', 'de', 'fr', 'es', 'it', 'pt', 'nl'):
        start = swift.index(f'        "{code}": [')
        end = swift.index('\n        ],', start)
        return dict(re.findall(r'^\s{12}"([^"]+)": ("(?:\\.|[^"\\])*"),?$', swift[start:end], re.MULTILINE))
    return {key: json.dumps(value, ensure_ascii=False) for key, value in json.loads(snapshot(f'Localization-{code}.json')).items()}


def format_fields(value, fields):
    seen = []

    def substitute(match):
        position = int(match[1]) - 1 if match[1] else len(seen)
        seen.append(position)
        return '{' + fields[position] + '}'

    result = re.sub(r'%(?:(\d+)\$)?[d@]', substitute, value)
    if sorted(seen) != list(range(len(fields))):
        raise ValueError(f'Unexpected count format: {value}')
    return result


ICLOUD_SETUP = {
    'icloud_error_web_access': (
        'Autorisez l’accès aux données iCloud sur le Web sur votre appareil Apple et confirmez la demande.',
        'اسمح بالوصول إلى بيانات iCloud على الويب من جهاز Apple ووافق على الطلب.',
        '请在 Apple 设备上允许通过网页访问 iCloud 数据，并确认访问请求。',
    ),
    'icloud_error_expired': (
        'La session iCloud a expiré. Reconnectez-vous avec votre identifiant Apple et saisissez un nouveau code.',
        'انتهت جلسة iCloud. سجّل الدخول مجددًا باستخدام حساب Apple وأدخل رمز تحقق جديدًا.',
        'iCloud 会话已过期。请使用 Apple 账户重新登录并输入新的验证码。',
    ),
    'icloud_error_rejected': (
        'Apple a refusé la connexion. Choisissez « Recommencer la connexion » puis saisissez votre identifiant Apple et votre mot de passe habituel. La session du navigateur est distincte.',
        'رفضت Apple تسجيل الدخول. اختر «بدء تسجيل دخول جديد» ثم أدخل حساب Apple وكلمة السر المعتادة. جلسة المتصفح منفصلة.',
        'Apple 拒绝了登录请求。请选择“重新登录”并输入 Apple 账户和常用密码。浏览器会话无法用于应用登录。',
    ),
    'icloud_error_missing_id': (
        'Saisissez votre identifiant Apple.',
        'أدخل حساب Apple.',
        '请输入 Apple 账户。',
    ),
    'icloud_error_invalid_password': (
        'Le mot de passe enregistré est invalide. Saisissez à nouveau votre mot de passe Apple habituel.',
        'كلمة السر المحفوظة غير صالحة. أدخل كلمة سر حساب Apple المعتادة من جديد.',
        '保存的密码无效。请重新输入 Apple 账户的常用密码。',
    ),
    'icloud_error_failed': (
        'Échec de la connexion à iCloud. Vérifiez votre identifiant Apple, votre mot de passe habituel et l’accès web, puis choisissez « Recommencer la connexion ».',
        'تعذّر تسجيل الدخول إلى iCloud. تحقق من حساب Apple وكلمة السر المعتادة والوصول عبر الويب، ثم اختر «بدء تسجيل دخول جديد».',
        'iCloud 登录失败。请检查 Apple 账户、常用密码和网页访问权限，然后选择“重新登录”。',
    ),
    'icloud_title': (
        'Emplacements en ligne',
        'المواقع عبر الإنترنت',
        '在线位置',
    ),
    'icloud_restart': (
        'Recommencer la connexion',
        'بدء تسجيل دخول جديد',
        '重新登录',
    ),
    'icloud_storage': (
        'OpenCommander utilise rclone pour l’accès direct. Vos identifiants restent dans votre profil privé, sans chiffrement par le trousseau.',
        'يستخدم OpenCommander أداة rclone للوصول المباشر. تُحفظ بيانات الدخول في ملفك الشخصي الخاص دون تشفير بواسطة سلسلة المفاتيح.',
        'OpenCommander 使用 rclone 直接访问。登录信息保存在仅限当前用户读取的配置中，不使用钥匙串加密。',
    ),
    'icloud_changes': (
        'D’autres applications peuvent modifier les fichiers en même temps. OpenCommander vérifie les destinations avant toute modification et déplace les fichiers supprimés dans la corbeille du fournisseur.',
        'قد تعدّل تطبيقات أخرى الملفات في الوقت نفسه. يتحقق OpenCommander من الوجهة قبل التعديل وينقل الملفات المحذوفة إلى سلة محذوفات المزوّد.',
        '其他应用可能同时修改文件。OpenCommander 会在更改前检查目标，并将删除的文件移至服务商的回收站。',
    ),
    'icloud_connect': (
        'Se connecter avec un identifiant Apple',
        'الاتصال باستخدام حساب Apple',
        '使用 Apple 账户连接',
    ),
    'icloud_web': (
        'Ouvrir iCloud.com sans connecter l’application',
        'عرض iCloud.com دون ربط التطبيق',
        '查看 iCloud.com（不会连接应用）',
    ),
    'icloud_hint': (
        'La connexion à iCloud.com ouvre uniquement la version web. Pour accéder aux fichiers dans OpenCommander, choisissez « {connect} ».',
        'يتيح تسجيل الدخول إلى iCloud.com استخدام الموقع فقط. للوصول إلى الملفات في OpenCommander، اختر «{connect}».',
        '登录 iCloud.com 只能使用网页版。要在 OpenCommander 中访问文件，请选择“{connect}”。',
    ),
    'icloud_opened': (
        'iCloud est ouvert dans le navigateur. Pour accéder aux fichiers, choisissez « {connect} ».',
        'فُتح iCloud في المتصفح. للوصول إلى الملفات، اختر «{connect}».',
        '已打开 iCloud 网页版。要访问文件，请选择“{connect}”。',
    ),
    'icloud_help': (
        '1. Sur l’iPhone, activez l’accès aux données iCloud sur le Web dans Réglages → Compte Apple → iCloud.\n2. Saisissez ici votre identifiant Apple et votre mot de passe habituel. Les mots de passe pour application ne fonctionnent pas.\n3. Confirmez sur votre appareil Apple et saisissez le code ou choisissez « {sms} ». Vous pouvez demander un nouveau code.\n4. Après le redémarrage, ouvrez l’emplacement enregistré. Apple peut demander un nouveau code à l’expiration de la session. Vos identifiants restent dans votre profil local privé.',
        '1. على iPhone، افتح الإعدادات ثم حساب Apple ثم iCloud وفعّل الوصول إلى بيانات iCloud على الويب.\n2. أدخل هنا حساب Apple الخاص بك وكلمة سر الحساب المعتادة. لا تعمل كلمات السر الخاصة بالتطبيقات.\n3. وافق على جهاز Apple وأدخل الرمز أو اختر «{sms}». يمكنك طلب رمز آخر.\n4. بعد إعادة التشغيل، افتح الموقع المحفوظ. قد تطلب Apple رمزًا جديدًا عند انتهاء الجلسة. تبقى بيانات الدخول في ملفك الشخصي المحلي الخاص.',
        '1. 在 iPhone 的“设置”→“Apple 账户”→“iCloud”中启用“在网页上访问 iCloud 数据”。\n2. 在此输入你自己的 Apple 账户和常用密码。不能使用 App 专用密码。\n3. 在 Apple 设备上确认并输入验证码，或选择“{sms}”。可以重新请求验证码。\n4. 重启后打开已保存的位置。会话过期时，Apple 可能会再次要求输入验证码。登录信息保存在你的本地私密配置中。',
    ),
    'icloud_sms': (
        'Demander un code par SMS',
        'طلب رمز عبر SMS',
        '请求短信验证码',
    ),
    'icloud_resend': (
        'Renvoyer le code par SMS',
        'إعادة إرسال الرمز عبر SMS',
        '重新发送短信验证码',
    ),
    'icloud_apple_id': (
        'Identifiant Apple',
        'حساب Apple',
        'Apple 账户',
    ),
    'icloud_password': (
        'Mot de passe habituel du compte Apple',
        'كلمة سر حساب Apple المعتادة',
        'Apple 账户常用密码',
    ),
    'icloud_config_2fa': (
        'Code de validation Apple',
        'رمز تحقق Apple',
        'Apple 验证码',
    ),
    'icloud_config_2fa_sms': (
        'Code reçu par SMS',
        'رمز التحقق عبر SMS',
        '短信验证码',
    ),
    'icloud_config_2fa_phone': (
        'Numéro pour recevoir le SMS',
        'رقم الهاتف لتلقي الرسالة',
        '接收短信的电话号码',
    ),
    'icloud_prompt_apple_id': (
        'Saisissez l’adresse e-mail de votre compte Apple.',
        'أدخل عنوان البريد الإلكتروني لحساب Apple.',
        '请输入 Apple 账户的电子邮件地址。',
    ),
    'icloud_prompt_password': (
        'Saisissez votre mot de passe Apple habituel. Les mots de passe pour application ne sont pas pris en charge.',
        'أدخل كلمة سر حساب Apple المعتادة. كلمات السر الخاصة بالتطبيقات غير مدعومة.',
        '请输入 Apple 账户的常用密码。不支持 App 专用密码。',
    ),
    'icloud_prompt_config_2fa': (
        'Confirmez sur votre appareil Apple et saisissez le code affiché. Si nécessaire, choisissez « {sms} ».',
        'وافق على تسجيل الدخول على جهاز Apple وأدخل الرمز المعروض. إن لم يصلك الرمز، اختر «{sms}».',
        '在 Apple 设备上确认登录并输入显示的验证码。未收到验证码时请选择“{sms}”。',
    ),
    'icloud_prompt_config_2fa_sms': (
        'Saisissez le dernier code reçu par SMS. Si nécessaire, patientez puis choisissez « {resend} ». Vous devrez peut-être sélectionner à nouveau le numéro.',
        'أدخل أحدث رمز وصلك عبر SMS. عند الحاجة، انتظر قليلًا ثم اختر «{resend}». قد يُطلب منك اختيار الرقم مجددًا.',
        '请输入最新的短信验证码。如有需要，请稍候并选择“{resend}”。可能需要重新选择电话号码。',
    ),
    'icloud_prompt_config_2fa_phone': (
        'Sélectionnez un numéro associé à votre compte Apple pour recevoir le code.',
        'اختر رقم هاتف مسجلاً في حساب Apple لتلقي الرمز.',
        '请选择 Apple 账户中用于接收验证码的电话号码。',
    ),
    'icloud_next_apple_id': (
        'Passer au mot de passe',
        'المتابعة إلى كلمة السر',
        '下一步，输入密码',
    ),
    'icloud_next_password': (
        'Vérifier la connexion',
        'التحقق من تسجيل الدخول',
        '验证登录',
    ),
    'icloud_next_config_2fa': (
        'Envoyer le code de validation',
        'إرسال رمز التحقق',
        '提交验证码',
    ),
    'icloud_next_config_2fa_sms': (
        'Valider le code reçu par SMS',
        'تأكيد رمز SMS',
        '确认短信验证码',
    ),
    'icloud_next_config_2fa_phone': (
        'Envoyer le code par SMS',
        'إرسال الرمز عبر SMS',
        '发送短信验证码',
    ),
    'icloud_required': (
        'Veuillez renseigner le champ « {field} ».',
        'يرجى إدخال قيمة الحقل «{field}».',
        '请填写“{field}”。',
    ),
    'icloud_retry_sms': (
        'Code SMS non validé. Saisissez le dernier code ou demandez-en un autre.',
        'تعذّر تأكيد رمز SMS. أدخل أحدث رمز أو اطلب رمزًا جديدًا.',
        '短信验证码未通过验证。请输入最新验证码或重新请求。',
    ),
    'icloud_retry_device': (
        'Code Apple non validé. Saisissez le dernier code ou demandez un code par SMS.',
        'تعذّر تأكيد رمز Apple. أدخل أحدث رمز أو اطلب رمزًا عبر SMS.',
        'Apple 验证码未通过验证。请输入最新验证码或请求短信验证码。',
    ),
}


# Linux-specific wording and actions added after the macOS reference.
SHARE_KEYS = ('share_title', 'share_link', 'share_create', 'share_copy', 'share_open', 'share_disclosure')
SHARE_TEXT = {
    'de': ('Teilen mit Link', 'Freigabelink', 'Link erstellen', 'Link kopieren', 'Link öffnen',
         '„Link erstellen“ erstellt oder verwendet eine Freigabe. Jeder mit dem Link kann die Datei oder den '
         'Ordnerinhalt lesen. Der Link läuft nicht automatisch ab. Rechte lassen sich auf der Website des '
         'Dienstes verwalten.'),
    'en': ('Share with link', 'Share link', 'Create link', 'Copy link', 'Open link',
         'Create link creates or retrieves a share. Anyone with the link can read the file or folder contents. '
         'The link does not expire automatically. Manage permissions on the provider website.'),
    'fr': ('Partager par lien', 'Lien de partage', 'Créer le lien', 'Copier le lien', 'Ouvrir le lien',
         'Créer le lien crée ou récupère un partage. Toute personne disposant du lien peut lire le fichier ou '
         'le contenu du dossier. Le lien n’expire pas automatiquement. Gérez les autorisations sur le site du '
         'fournisseur.'),
    'es': ('Compartir mediante enlace', 'Enlace para compartir', 'Crear enlace', 'Copiar enlace', 'Abrir enlace',
         'Crear enlace crea o recupera un enlace compartido. Cualquiera que tenga el enlace puede leer el '
         'archivo o el contenido de la carpeta. El enlace no caduca automáticamente. Gestiona los permisos en '
         'el sitio del proveedor.'),
    'it': ('Condividi tramite link', 'Link di condivisione', 'Crea link', 'Copia link', 'Apri link',
         'Crea link crea o recupera un link di condivisione. Chiunque abbia il link può leggere il file o il '
         'contenuto della cartella. Il link non scade automaticamente. Gestisci le autorizzazioni sul sito del '
         'fornitore.'),
    'pt': ('Partilhar por ligação', 'Ligação de partilha', 'Criar ligação', 'Copiar ligação', 'Abrir ligação',
         'Criar ligação cria ou recupera uma partilha. Qualquer pessoa com a ligação pode ler o ficheiro ou o '
         'conteúdo da pasta. A ligação não expira automaticamente. Faça a gestão das permissões no site do '
         'fornecedor.'),
    'nl': ('Delen via link', 'Deellink', 'Link maken', 'Link kopiëren', 'Link openen',
         'Link maken maakt een deellink aan of haalt een bestaande link op. Iedereen met de link kan het '
         'bestand of de inhoud van de map lezen. De link verloopt niet automatisch. Beheer de machtigingen op '
         'de website van de aanbieder.'),
    'zh-Hans': ('通过链接共享', '共享链接', '创建链接', '复制链接', '打开链接',
         '“创建链接”会创建或获取共享链接。拥有链接的任何人都可以读取文件或文件夹内容。链接不会自动失效。请在服务提供商的网站上管理权限。'),
    'ja': ('リンクで共有', '共有リンク', 'リンクを作成', 'リンクをコピー', 'リンクを開く',
         '「リンクを作成」で共有リンクを作成するか、既存のリンクを取得します。リンクを知っている人は誰でも、ファイルやフォルダーの内容を閲覧できます。リンクは自動で期限切れになりません。権限はサービス提供元のウェブサイトで管理してください。'),
    'ko': ('링크로 공유', '공유 링크', '링크 만들기', '링크 복사', '링크 열기',
         '‘링크 만들기’는 공유 링크를 만들거나 기존 링크를 가져옵니다. 링크가 있는 사람은 누구나 파일이나 폴더 내용을 읽을 수 있습니다. 링크는 자동으로 만료되지 않습니다. 서비스 '
         '제공업체 웹사이트에서 권한을 관리하세요.'),
    'ar': ('مشاركة عبر رابط', 'رابط المشاركة', 'إنشاء رابط', 'نسخ الرابط', 'فتح الرابط',
         'ينشئ خيار «إنشاء رابط» رابط مشاركة أو يسترجع رابطًا موجودًا. يمكن لأي شخص لديه الرابط قراءة الملف أو '
         'محتويات المجلد. لا تنتهي صلاحية الرابط تلقائيًا. يمكنك إدارة الأذونات على موقع مزوّد الخدمة.'),
    'hi': ('लिंक से साझा करें', 'साझा करने का लिंक', 'लिंक बनाएँ', 'लिंक कॉपी करें', 'लिंक खोलें',
         '“लिंक बनाएँ” से नया साझा लिंक बनता है या मौजूदा लिंक मिलता है। जिसके पास लिंक है वह फ़ाइल या फ़ोल्डर '
         'की सामग्री पढ़ सकता है। लिंक अपने आप समाप्त नहीं होता। अनुमतियाँ सेवा प्रदाता की वेबसाइट पर प्रबंधित '
         'करें।'),
    'ru': ('Доступ по ссылке', 'Ссылка для общего доступа', 'Создать ссылку', 'Копировать ссылку',
         'Открыть ссылку',
         'Действие «Создать ссылку» создаёт новую ссылку или получает существующую. Любой, у кого есть ссылка, '
         'сможет читать файл или содержимое папки. Срок действия ссылки не истекает автоматически. Управляйте '
         'разрешениями на сайте поставщика.'),
    'tr': ('Bağlantıyla paylaş', 'Paylaşım bağlantısı', 'Bağlantı oluştur', 'Bağlantıyı kopyala', 'Bağlantıyı aç',
         '“Bağlantı oluştur” yeni bir paylaşım bağlantısı oluşturur veya mevcut bağlantıyı getirir. Bağlantıya '
         'sahip herkes dosyayı veya klasörün içeriğini okuyabilir. Bağlantının süresi otomatik olarak dolmaz. '
         'İzinleri sağlayıcının web sitesinden yönetin.'),
    'pl': ('Udostępnij przez link', 'Link do udostępniania', 'Utwórz link', 'Skopiuj link', 'Otwórz link',
         'Opcja „Utwórz link” tworzy link do udostępniania lub pobiera istniejący. Każdy, kto ma link, może '
         'odczytać plik lub zawartość folderu. Link nie wygasa automatycznie. Uprawnieniami można zarządzać na '
         'stronie dostawcy.'),
    'id': ('Bagikan melalui tautan', 'Tautan berbagi', 'Buat tautan', 'Salin tautan', 'Buka tautan',
         '“Buat tautan” membuat tautan berbagi atau mengambil tautan yang sudah ada. Siapa pun yang memiliki '
         'tautan dapat membaca berkas atau isi folder. Tautan tidak kedaluwarsa secara otomatis. Kelola izin '
         'di situs web penyedia.'),
    'vi': ('Chia sẻ bằng liên kết', 'Liên kết chia sẻ', 'Tạo liên kết', 'Sao chép liên kết', 'Mở liên kết',
         '“Tạo liên kết” tạo liên kết chia sẻ hoặc lấy liên kết hiện có. Bất kỳ ai có liên kết đều có thể đọc '
         'tệp hoặc nội dung thư mục. Liên kết không tự hết hạn. Quản lý quyền trên trang web của nhà cung cấp.'),
    'th': ('แชร์ผ่านลิงก์', 'ลิงก์สำหรับแชร์', 'สร้างลิงก์', 'คัดลอกลิงก์', 'เปิดลิงก์',
         '“สร้างลิงก์” จะสร้างหรือเรียกใช้ลิงก์แชร์ที่มีอยู่ '
         'ทุกคนที่มีลิงก์สามารถอ่านไฟล์หรือเนื้อหาของโฟลเดอร์ได้ ลิงก์ไม่หมดอายุโดยอัตโนมัติ '
         'จัดการสิทธิ์ได้ที่เว็บไซต์ของผู้ให้บริการ'),
    'uk': ('Поділитися за посиланням', 'Посилання для спільного доступу', 'Створити посилання',
         'Копіювати посилання', 'Відкрити посилання',
         'Дія «Створити посилання» створює нове посилання або отримує наявне. Кожен, хто має посилання, може '
         'читати файл або вміст папки. Термін дії посилання не завершується автоматично. Керуйте дозволами на '
         'сайті постачальника.'),
    'sv': ('Dela via länk', 'Delningslänk', 'Skapa länk', 'Kopiera länk', 'Öppna länk',
         'Skapa länk skapar en delningslänk eller hämtar en befintlig länk. Alla med länken kan läsa filen '
         'eller mappens innehåll. Länken upphör inte automatiskt att gälla. Hantera behörigheterna på '
         'leverantörens webbplats.'),
}

DESKTOP_STATUS_KEYS = ('connection_linux_accounts', 'history_error_space', 'preview_cloud_changed', 'checking_destination_name',
 'checking_destination_names', 'path_cancel', 'path_cancelled')
DESKTOP_STATUS_TEXT = {
    'de': ('Linux-Online-Konten öffnen',
         'Auf dem Ziellaufwerk ist nicht genügend freier Speicherplatz vorhanden. Geben Sie dort Speicherplatz '
         'frei und versuchen Sie es erneut.',
         'Die Cloud-Auswahl hat sich geändert. Aktualisiere die Dateiliste.', 'Zielname wird geprüft …',
         'Zielnamen werden geprüft …', 'Pfadprüfung abbrechen', 'Pfadprüfung abgebrochen.'),
    'en': ('Open Linux Online Accounts',
         'There is not enough free space on the destination drive. Free up space there and try again.',
         'The cloud selection changed. Refresh the file list.', 'Checking destination name …',
         'Checking destination names …', 'Cancel path check', 'Path check cancelled.'),
    'fr': ('Ouvrir les comptes en ligne de Linux',
         'L’espace libre sur le lecteur de destination est insuffisant. Libérez de l’espace sur ce lecteur et '
         'réessayez.',
         'La sélection en ligne a changé. Actualisez la liste des fichiers.',
         'Vérification du nom de destination…', 'Vérification des noms de destination…',
         'Annuler la vérification du chemin', 'Vérification du chemin annulée.'),
    'es': ('Abrir las cuentas en línea de Linux',
         'No hay suficiente espacio libre en la unidad de destino. Libera espacio en esa unidad y vuelve a '
         'intentarlo.',
         'La selección en la nube ha cambiado. Actualiza la lista de archivos.',
         'Comprobando el nombre de destino…', 'Comprobando los nombres de destino…',
         'Cancelar comprobación de ruta', 'Comprobación de ruta cancelada.'),
    'it': ('Apri gli account online di Linux',
         'Lo spazio libero sull’unità di destinazione è insufficiente. Libera spazio su questa unità e '
         'riprova.',
         'La selezione nel cloud è cambiata. Aggiorna l’elenco dei file.', 'Verifica del nome di destinazione…',
         'Verifica dei nomi di destinazione…', 'Annulla verifica del percorso',
         'Verifica del percorso annullata.'),
    'pt': ('Abrir contas online do Linux',
         'Não há espaço livre suficiente na unidade de destino. Libere espaço nessa unidade e tente novamente.',
         'A seleção na nuvem mudou. Atualize a lista de arquivos.', 'Verificando o nome de destino…',
         'Verificando os nomes de destino…', 'Cancelar verificação do caminho',
         'Verificação do caminho cancelada.'),
    'nl': ('Onlineaccounts van Linux openen',
         'Er is onvoldoende vrije ruimte op het doelstation. Maak daar ruimte vrij en probeer het opnieuw.',
         'De selectie in de cloud is gewijzigd. Vernieuw de bestandslijst.', 'Doelnaam controleren…',
         'Doelnamen controleren…', 'Padcontrole annuleren', 'Padcontrole geannuleerd.'),
    'zh-Hans': ('打开 Linux 在线账户', '目标驱动器的可用空间不足。请释放目标驱动器上的空间，然后重试。', '所选云端项目已更改。请刷新文件列表。', '正在检查目标名称…', '正在检查各项目的目标名称…',
         '取消路径检查', '已取消路径检查。'),
    'ja': ('Linux のオンラインアカウントを開く', 'コピー先のドライブに十分な空き容量がありません。空き容量を確保してから、もう一度お試しください。',
         '選択したクラウド上の項目が変更されました。ファイル一覧を更新してください。', '保存先の名前を確認中…', '各項目の保存先の名前を確認中…', 'パスの確認をキャンセル',
         'パスの確認をキャンセルしました。'),
    'ko': ('Linux 온라인 계정 열기', '대상 드라이브의 여유 공간이 부족합니다. 여유 공간을 확보한 후 다시 시도하세요.',
         '선택한 클라우드 항목이 변경되었습니다. 파일 목록을 새로 고치세요.', '대상 이름 확인 중…', '각 항목의 대상 이름 확인 중…', '경로 확인 취소',
         '경로 확인이 취소되었습니다.'),
    'ar': ('فتح حسابات Linux عبر الإنترنت',
         'لا توجد مساحة خالية كافية على محرك الأقراص الوجهة. حرّر بعض المساحة على محرك الأقراص هذا ثم أعد '
         'المحاولة.',
         'تغيّرت العناصر المحددة في السحابة. حدّث قائمة الملفات.', 'جارٍ التحقق من اسم الوجهة…',
         'جارٍ التحقق من أسماء الوجهات…', 'إلغاء التحقق من المسار', 'أُلغي التحقق من المسار.'),
    'hi': ('Linux के ऑनलाइन खाते खोलें',
         'गंतव्य ड्राइव पर पर्याप्त खाली जगह नहीं है। वहाँ कुछ जगह खाली करें और फिर से कोशिश करें।',
         'क्लाउड में चुने गए आइटम बदल गए हैं। फ़ाइल सूची रीफ़्रेश करें।', 'गंतव्य नाम की जाँच हो रही है…',
         'गंतव्य नामों की जाँच हो रही है…', 'पथ की जाँच रद्द करें', 'पथ की जाँच रद्द कर दी गई।'),
    'ru': ('Открыть сетевые учётные записи Linux',
         'На целевом диске недостаточно свободного места. Освободите место на нём и повторите попытку.',
         'Выбранные объекты в облаке изменились. Обновите список файлов.', 'Проверка имени назначения…',
         'Проверка имён назначения…', 'Отменить проверку пути', 'Проверка пути отменена.'),
    'tr': ('Linux çevrimiçi hesaplarını aç',
         'Hedef sürücüde yeterli boş alan yok. Bu sürücüde yer açıp tekrar deneyin.',
         'Bulutta seçilen öğeler değişti. Dosya listesini yenileyin.', 'Hedef adı denetleniyor…',
         'Hedef adları denetleniyor…', 'Yol denetimini iptal et', 'Yol denetimi iptal edildi.'),
    'pl': ('Otwórz konta online systemu Linux',
         'Na dysku docelowym jest za mało wolnego miejsca. Zwolnij na nim miejsce i spróbuj ponownie.',
         'Zaznaczone elementy w chmurze uległy zmianie. Odśwież listę plików.', 'Sprawdzanie nazwy docelowej…',
         'Sprawdzanie nazw docelowych…', 'Anuluj sprawdzanie ścieżki', 'Anulowano sprawdzanie ścieżki.'),
    'id': ('Buka akun daring Linux',
         'Ruang kosong di drive tujuan tidak mencukupi. Kosongkan sebagian ruang di drive tersebut, lalu coba '
         'lagi.',
         'Pilihan di cloud telah berubah. Segarkan daftar berkas.', 'Memeriksa nama tujuan…',
         'Memeriksa nama tujuan setiap item…', 'Batalkan pemeriksaan jalur', 'Pemeriksaan jalur dibatalkan.'),
    'vi': ('Mở tài khoản trực tuyến của Linux',
         'Không đủ dung lượng trống trên ổ đĩa đích. Hãy giải phóng dung lượng trên ổ đĩa đó rồi thử lại.',
         'Các mục đã chọn trên đám mây đã thay đổi. Hãy làm mới danh sách tệp.', 'Đang kiểm tra tên đích…',
         'Đang kiểm tra tên đích của từng mục…', 'Hủy kiểm tra đường dẫn', 'Đã hủy kiểm tra đường dẫn.'),
    'th': ('เปิดบัญชีออนไลน์ของ Linux',
         'พื้นที่ว่างบนไดรฟ์ปลายทางไม่เพียงพอ เพิ่มพื้นที่ว่างในไดรฟ์นั้นแล้วลองอีกครั้ง',
         'รายการที่เลือกในคลาวด์มีการเปลี่ยนแปลง โปรดรีเฟรชรายการไฟล์', 'กำลังตรวจสอบชื่อปลายทาง…',
         'กำลังตรวจสอบชื่อปลายทางของแต่ละรายการ…', 'ยกเลิกการตรวจสอบเส้นทาง', 'ยกเลิกการตรวจสอบเส้นทางแล้ว'),
    'uk': ('Відкрити мережеві облікові записи Linux',
         'На цільовому диску недостатньо вільного місця. Звільніть місце на ньому й повторіть спробу.',
         'Вибрані об’єкти у хмарі змінилися. Оновіть список файлів.', 'Перевірка назви призначення…',
         'Перевірка назв призначення…', 'Скасувати перевірку шляху', 'Перевірку шляху скасовано.'),
    'sv': ('Öppna onlinekonton i Linux',
         'Det finns inte tillräckligt med ledigt utrymme på målenheten. Frigör utrymme där och försök igen.',
         'Markeringen i molnet har ändrats. Uppdatera fillistan.', 'Kontrollerar målnamnet…',
         'Kontrollerar målnamnen…', 'Avbryt sökvägskontroll', 'Sökvägskontrollen avbröts.'),
}

ICLOUD_ERRORS_KEYS = ('icloud_error_network', 'icloud_error_credentials', 'icloud_error_limit', 'icloud_error_unavailable')
ICLOUD_ERRORS_TEXT = {
    'fr': ('Vérifiez votre connexion réseau et réessayez de vous connecter à iCloud.',
         'Identifiant Apple ou mot de passe incorrect. Reconnectez-vous.',
         'Trop de demandes. Veuillez patienter.', 'iCloud est temporairement indisponible. Réessayez.'),
    'zh-Hans': ('请检查网络连接，然后重试 iCloud。', 'Apple 账户或密码错误。请重新登录。', '请求过多，请稍候。', 'iCloud 暂时不可用。请重试。'),
    'ar': ('تحقّق من اتصال الشبكة وحاول الاتصال بـ iCloud مجددًا.',
         'حساب Apple أو كلمة السر غير صحيحة. سجّل الدخول مجددًا.', 'طلبات كثيرة جدًا. يُرجى الانتظار.',
         'خدمة iCloud غير متاحة مؤقتًا. حاول مجددًا.'),
}


HANDBOOK_KEYS = (
    'help_handbook_intro', 'help_chapter_start', 'help_chapter_shortcuts', 'help_chapter_cloud',
    'help_chapter_transfers', 'help_chapter_troubleshooting', 'help_missing_handbook', 'help_search_handbook',
    'help_previous_match', 'help_next_match', 'help_no_matches', 'help_print', 'help_print_preview', 'help_open_browser',
)
HANDBOOK_TEXT = {
    'de': ('Das Handbuch ist offline in OpenCommander verfügbar.', 'Start', 'Tastenkürzel', 'Cloud-Dienste',
           'Übertragungen', 'Probleme lösen', 'Das Handbuch fehlt im Paket. Die Kurzhilfe oben bleibt verfügbar.',
           'Im Handbuch suchen…', 'Vorheriger Treffer', 'Nächster Treffer', 'Keine Treffer', 'Drucken…',
           'Handbuch drucken', 'Im Browser öffnen'),
    'en': ('The German handbook is available offline in OpenCommander.', 'Start', 'Shortcuts', 'Cloud services',
           'Transfers', 'Troubleshooting', 'The handbook is missing from this package. Quick help remains available above.',
           'Search handbook…', 'Previous match', 'Next match', 'No matches', 'Print…', 'Print handbook', 'Open in browser'),
    'fr': ('Le manuel en allemand est disponible hors ligne dans OpenCommander.', 'Accueil', 'Raccourcis clavier',
           'Services cloud', 'Transferts', 'Dépannage', 'Le manuel manque dans ce paquet. L’aide rapide reste disponible ci-dessus.',
           'Rechercher dans le manuel…', 'Résultat précédent', 'Résultat suivant', 'Aucun résultat', 'Imprimer…',
           'Imprimer le manuel', 'Ouvrir dans le navigateur'),
    'es': ('El manual en alemán está disponible sin conexión en OpenCommander.', 'Inicio', 'Atajos de teclado',
           'Servicios en la nube', 'Transferencias', 'Solución de problemas',
           'Falta el manual en este paquete. La ayuda rápida sigue disponible arriba.', 'Buscar en el manual…',
           'Resultado anterior', 'Resultado siguiente', 'Sin resultados', 'Imprimir…', 'Imprimir el manual', 'Abrir en el navegador'),
    'it': ('Il manuale in tedesco è disponibile in OpenCommander anche offline.', 'Inizio', 'Scorciatoie da tastiera',
           'Servizi cloud', 'Trasferimenti', 'Risoluzione dei problemi',
           'Il manuale non è incluso in questo pacchetto. La guida rapida qui sopra è ancora disponibile.',
           'Cerca nel manuale…', 'Risultato precedente', 'Risultato successivo', 'Nessun risultato', 'Stampa…',
           'Stampa il manuale', 'Apri nel browser'),
    'pt': ('O manual em alemão está disponível offline no OpenCommander.', 'Início', 'Atalhos de teclado',
           'Serviços na nuvem', 'Transferências', 'Resolução de problemas',
           'O manual não está incluído neste pacote. A ajuda rápida continua disponível acima.', 'Pesquisar no manual…',
           'Resultado anterior', 'Resultado seguinte', 'Sem resultados', 'Imprimir…', 'Imprimir o manual', 'Abrir no navegador'),
    'nl': ('De Duitstalige handleiding is offline beschikbaar in OpenCommander.', 'Start', 'Sneltoetsen',
           'Clouddiensten', 'Overdrachten', 'Problemen oplossen',
           'De handleiding ontbreekt in dit pakket. De korte uitleg hierboven is nog beschikbaar.', 'Zoeken in de handleiding…',
           'Vorig resultaat', 'Volgend resultaat', 'Geen resultaten', 'Afdrukken…', 'Handleiding afdrukken', 'Openen in browser'),
    'zh-Hans': ('可在 OpenCommander 中离线阅读德语手册。', '开始', '键盘快捷键', '云服务', '传输', '故障排除',
                '此软件包缺少手册。仍可查阅上方的快速帮助。', '在手册中搜索…', '上一个匹配项', '下一个匹配项',
                '无匹配项', '打印…', '打印手册', '在浏览器中打开'),
    'ja': ('ドイツ語版のマニュアルを OpenCommander でオフラインで閲覧できます。', 'はじめに', 'キーボードショートカット',
           'クラウドサービス', '転送', 'トラブルシューティング',
           'このパッケージにはマニュアルがありません。上のクイックヘルプは引き続き利用できます。',
           'マニュアルを検索…', '前の結果', '次の結果', '結果なし', '印刷…', 'マニュアルを印刷', 'ブラウザーで開く'),
    'ko': ('OpenCommander에서 독일어 설명서를 오프라인으로 볼 수 있습니다.', '시작', '키보드 단축키', '클라우드 서비스',
           '전송', '문제 해결', '이 패키지에 설명서가 없습니다. 위의 빠른 도움말은 계속 사용할 수 있습니다.',
           '설명서 검색…', '이전 결과', '다음 결과', '결과 없음', '인쇄…', '설명서 인쇄', '브라우저에서 열기'),
    'ar': ('يتوفر الدليل باللغة الألمانية دون اتصال بالإنترنت في OpenCommander.', 'البدء', 'اختصارات لوحة المفاتيح',
           'الخدمات السحابية', 'عمليات النقل', 'استكشاف الأخطاء وإصلاحها',
           'الدليل غير مضمّن في هذه الحزمة. تظل المساعدة السريعة متاحة أعلاه.', 'البحث في الدليل…',
           'النتيجة السابقة', 'النتيجة التالية', 'لا توجد نتائج', 'طباعة…', 'طباعة الدليل', 'فتح في المتصفح'),
    'hi': ('जर्मन मार्गदर्शिका OpenCommander में ऑफ़लाइन उपलब्ध है।', 'शुरू करें', 'कीबोर्ड शॉर्टकट', 'क्लाउड सेवाएँ',
           'स्थानांतरण', 'समस्या निवारण', 'इस पैकेज में मार्गदर्शिका नहीं है। ऊपर दी गई त्वरित सहायता अभी भी उपलब्ध है।',
           'मार्गदर्शिका में खोजें…', 'पिछला परिणाम', 'अगला परिणाम', 'कोई परिणाम नहीं', 'प्रिंट करें…',
           'मार्गदर्शिका प्रिंट करें', 'ब्राउज़र में खोलें'),
    'ru': ('Руководство на немецком языке доступно в OpenCommander без интернета.', 'Начало', 'Сочетания клавиш',
           'Облачные сервисы', 'Передачи', 'Устранение неполадок',
           'Руководство отсутствует в этом пакете. Краткая справка выше остаётся доступной.', 'Поиск в руководстве…',
           'Предыдущий результат', 'Следующий результат', 'Нет результатов', 'Печать…', 'Печать руководства', 'Открыть в браузере'),
    'tr': ('Almanca kılavuz OpenCommander’da çevrimdışı kullanılabilir.', 'Başlangıç', 'Klavye kısayolları',
           'Bulut hizmetleri', 'Aktarımlar', 'Sorun giderme', 'Bu pakette kılavuz yok. Yukarıdaki hızlı yardım kullanılabilir.',
           'Kılavuzda ara…', 'Önceki sonuç', 'Sonraki sonuç', 'Sonuç yok', 'Yazdır…', 'Kılavuzu yazdır', 'Tarayıcıda aç'),
    'pl': ('Niemieckojęzyczny podręcznik jest dostępny offline w OpenCommanderze.', 'Początek', 'Skróty klawiszowe',
           'Usługi w chmurze', 'Transfery', 'Rozwiązywanie problemów',
           'W tym pakiecie brakuje podręcznika. Powyżej nadal jest dostępna szybka pomoc.', 'Szukaj w podręczniku…',
           'Poprzedni wynik', 'Następny wynik', 'Brak wyników', 'Drukuj…', 'Drukuj podręcznik', 'Otwórz w przeglądarce'),
    'id': ('Panduan berbahasa Jerman tersedia secara luring di OpenCommander.', 'Mulai', 'Pintasan papan ketik',
           'Layanan cloud', 'Transfer', 'Pemecahan masalah', 'Panduan tidak ada dalam paket ini. Bantuan singkat di atas tetap tersedia.',
           'Cari di panduan…', 'Hasil sebelumnya', 'Hasil berikutnya', 'Tidak ada hasil', 'Cetak…', 'Cetak panduan', 'Buka di peramban'),
    'vi': ('Có thể đọc sổ tay tiếng Đức ngoại tuyến trong OpenCommander.', 'Bắt đầu', 'Phím tắt', 'Dịch vụ đám mây',
           'Truyền tệp', 'Khắc phục sự cố', 'Gói này thiếu sổ tay. Bạn vẫn có thể xem trợ giúp nhanh ở trên.',
           'Tìm trong sổ tay…', 'Kết quả trước', 'Kết quả tiếp theo', 'Không có kết quả', 'In…', 'In sổ tay', 'Mở trong trình duyệt'),
    'th': ('คู่มือภาษาเยอรมันพร้อมให้อ่านแบบออฟไลน์ใน OpenCommander', 'เริ่มต้น', 'แป้นพิมพ์ลัด', 'บริการคลาวด์',
           'การถ่ายโอน', 'การแก้ไขปัญหา', 'ไม่มีคู่มือในแพ็กเกจนี้ แต่ยังใช้ความช่วยเหลือแบบย่อด้านบนได้', 'ค้นหาในคู่มือ…',
           'ผลลัพธ์ก่อนหน้า', 'ผลลัพธ์ถัดไป', 'ไม่พบผลลัพธ์', 'พิมพ์…', 'พิมพ์คู่มือ', 'เปิดในเบราว์เซอร์'),
    'uk': ('Посібник німецькою мовою доступний в OpenCommander без інтернету.', 'Початок', 'Сполучення клавіш',
           'Хмарні служби', 'Передавання', 'Усунення несправностей',
           'У цьому пакеті немає посібника. Коротка довідка вище залишається доступною.', 'Пошук у посібнику…',
           'Попередній результат', 'Наступний результат', 'Немає результатів', 'Друк…', 'Друк посібника', 'Відкрити в браузері'),
    'sv': ('Den tyska handboken finns tillgänglig offline i OpenCommander.', 'Start', 'Kortkommandon', 'Molntjänster',
           'Överföringar', 'Felsökning', 'Handboken saknas i det här paketet. Snabbhjälpen ovan är fortfarande tillgänglig.',
           'Sök i handboken…', 'Föregående träff', 'Nästa träff', 'Inga träffar', 'Skriv ut…', 'Skriv ut handboken', 'Öppna i webbläsaren'),
}


PROPERTY_KEYS = (
    'properties_provider_unknown', 'properties_modified', 'properties_created', 'properties_content_type',
    'properties_archive_format', 'properties_provider', 'properties_permissions', 'properties_posix_mode',
)
PROPERTY_TEXT = {
    'de': ('Nicht vom Anbieter gemeldet', 'Geändert', 'Erstellt', 'Dateiformat', 'Archivformat', 'Anbieter',
           'Berechtigungen', 'POSIX-Rechte (Provider-Angabe)'),
    'en': ('Not reported by provider', 'Modified', 'Created', 'Content type', 'Archive format', 'Provider',
           'Permissions', 'POSIX mode (provider reported)'),
    'fr': ('Non indiqué par le fournisseur', 'Modifié', 'Créé', 'Type de contenu', 'Format de l’archive',
           'Fournisseur', 'Autorisations', 'Mode POSIX (indiqué par le fournisseur)'),
    'es': ('No indicado por el proveedor', 'Modificado', 'Creado', 'Tipo de contenido', 'Formato del archivo comprimido',
           'Proveedor', 'Permisos', 'Modo POSIX (indicado por el proveedor)'),
    'it': ('Non indicato dal fornitore', 'Modificato', 'Creato', 'Tipo di contenuto', 'Formato dell’archivio',
           'Fornitore', 'Permessi', 'Modalità POSIX (indicata dal fornitore)'),
    'pt': ('Não indicado pelo fornecedor', 'Modificado', 'Criado', 'Tipo de conteúdo', 'Formato do arquivo',
           'Fornecedor', 'Permissões', 'Modo POSIX (indicado pelo fornecedor)'),
    'nl': ('Niet opgegeven door de aanbieder', 'Gewijzigd', 'Gemaakt', 'Inhoudstype', 'Archiefindeling',
           'Aanbieder', 'Machtigingen', 'POSIX-modus (opgegeven door de aanbieder)'),
    'zh-Hans': ('提供商未报告', '修改时间', '创建时间', '内容类型', '归档格式', '提供商', '权限', 'POSIX 模式（由提供商报告）'),
    'ja': ('プロバイダから報告されていません', '変更日時', '作成日時', 'コンテンツの種類', 'アーカイブ形式', 'プロバイダ',
           '権限', 'POSIX モード（プロバイダ報告）'),
    'ko': ('서비스 제공업체에서 보고하지 않음', '수정 시간', '생성 시간', '콘텐츠 유형', '아카이브 형식',
           '서비스 제공업체', '권한', 'POSIX 모드(제공업체에서 보고)'),
    'ar': ('لم يبلّغ مزوّد الخدمة عن القيمة', 'تاريخ التعديل', 'تاريخ الإنشاء', 'نوع المحتوى', 'تنسيق الأرشيف',
           'مزوّد الخدمة', 'الأذونات', 'وضع POSIX (حسب مزوّد الخدمة)'),
    'hi': ('प्रदाता ने नहीं बताया', 'संशोधित', 'बनाया गया', 'सामग्री का प्रकार', 'संग्रह फ़ॉर्मैट', 'प्रदाता',
           'अनुमतियाँ', 'POSIX मोड (प्रदाता के अनुसार)'),
    'ru': ('Поставщик не сообщил', 'Изменён', 'Создан', 'Тип содержимого', 'Формат архива', 'Поставщик',
           'Разрешения', 'Режим POSIX (по данным поставщика)'),
    'tr': ('Sağlayıcı bildirmedi', 'Değiştirilme', 'Oluşturulma', 'İçerik türü', 'Arşiv biçimi',
           'Sağlayıcı', 'İzinler', 'POSIX kipi (sağlayıcı tarafından bildirilen)'),
    'pl': ('Dostawca nie podał wartości', 'Zmodyfikowano', 'Utworzono', 'Typ zawartości', 'Format archiwum',
           'Dostawca', 'Uprawnienia', 'Tryb POSIX (podany przez dostawcę)'),
    'id': ('Tidak dilaporkan oleh penyedia', 'Diubah', 'Dibuat', 'Jenis konten', 'Format arsip',
           'Penyedia', 'Izin', 'Mode POSIX (dilaporkan oleh penyedia)'),
    'vi': ('Nhà cung cấp không báo cáo', 'Đã sửa đổi', 'Đã tạo', 'Loại nội dung', 'Định dạng tệp lưu trữ',
           'Nhà cung cấp', 'Quyền', 'Chế độ POSIX (do nhà cung cấp báo cáo)'),
    'th': ('ผู้ให้บริการไม่ได้รายงาน', 'แก้ไขเมื่อ', 'สร้างเมื่อ', 'ประเภทเนื้อหา', 'รูปแบบไฟล์เก็บถาวร',
           'ผู้ให้บริการ', 'สิทธิ์', 'โหมด POSIX (ข้อมูลจากผู้ให้บริการ)'),
    'uk': ('Постачальник не повідомив', 'Змінено', 'Створено', 'Тип вмісту', 'Формат архіву', 'Постачальник',
           'Дозволи', 'Режим POSIX (за даними постачальника)'),
    'sv': ('Rapporteras inte av leverantören', 'Ändrad', 'Skapad', 'Innehållstyp', 'Arkivformat',
           'Leverantör', 'Behörigheter', 'POSIX-läge (rapporterat av leverantören)'),
}


def build():
    swift = snapshot('Localization.swift')
    picker = snapshot('ViewController+DialogsAndHistory.swift').split('static var languageChoices:', 1)[1].split('    func applyLanguage', 1)[0]
    names = {code: name for name, code in re.findall(r'\("([^"]+)", "([^"]+)"\)', picker)}
    if set(names) != {'en', 'de', *EXTRA}:
        raise ValueError('Qt language choices differ from the macOS reference.')
    desktop_keys = [key for group in DESKTOP_ADDITIONS_AFTER.values() for key in group]
    supplement = json.loads(Path(__file__).with_name('desktop-supplement.json').read_text(encoding='utf-8'))
    if set(supplement) != set(names) or any(set(row) != set(supplement['en']) for row in supplement.values()):
        raise ValueError('Incomplete Linux desktop translations.')
    locales = {}
    for code, name in names.items():
        source = labels(swift, code)
        messages = {key: json.loads(source[alias]) for key, alias in KEYS.items()}
        for key in ('name', 'size', 'type', 'date_column', 'history', 'history_show', 'connection_filter', 'connection_title',
                    'tools_title_search', 'tools_title_compare', 'tools_title_rename'):
            messages[key] = messages[key].rstrip(' ↕+−-…')
        for key, fields in {
            'filter_count': ('shown', 'total'), 'selected_count': ('count',),
            'transfer_page': ('page', 'pages', 'count'), 'transfer_waiting_jobs': ('jobs',),
            'history_undo_title': ('title',), 'provider_trash_title': ('provider',), 'provider_trash_restore_hint': ('provider',),
        }.items():
            messages[key] = format_fields(messages[key], fields)
        if code in EXTRA:
            if (len(EXTRA[code]) != len(EXTRA_KEYS) or len(QUEUE_EXTRA[code]) != len(QUEUE_EXTRA_KEYS) or
                    len(CONNECTION_EXTRA[code]) != len(CONNECTION_EXTRA_KEYS)):
                raise ValueError(f'Incomplete Qt labels for {code}')
            messages.update(zip(EXTRA_KEYS, EXTRA[code]))
            messages.update(zip(QUEUE_EXTRA_KEYS, QUEUE_EXTRA[code]))
            messages.update(zip(CONNECTION_EXTRA_KEYS, CONNECTION_EXTRA[code]))
            messages['phase_cleanup'], messages['history_rename_pending'] = RECOVERY_HINTS[code]
            messages['server_webdav_help'] = WEBDAV_HELP[code]
            if len(TOOL_TEXT[code]) != len(TOOL_LABELS):
                raise ValueError(f'Incomplete tool labels for {code}')
            messages.update(zip(TOOL_LABELS, TOOL_TEXT[code]))
            messages['tools_search_file_changed'] = SEARCH_FILE_CHANGED[code]
            messages['tools_help_search'], messages['tools_help_compare'], messages['tools_help_rename'] = TOOL_HELP[code]
            messages['device_safe_eject'] = SAFE_EJECT[code]
            if len(PLAYBACK_TEXT[code]) != len(PLAYBACK_LABELS):
                raise ValueError(f'Incomplete media labels for {code}')
            messages.update(zip(PLAYBACK_LABELS, PLAYBACK_TEXT[code]))
            messages['transfer_unverified_notice'] = UNVERIFIED_NOTICE[code]
            messages['archive'] = ARCHIVE[code]
            messages['open_external'] = PREVIEW_OPEN_EXTERNAL[code]
            messages['preview_remove_changed'] = PREVIEW_REMOVE_CHANGED[code]
            messages['settings_path'] = messages['path_label']
        if code in ('fr', 'ar', 'zh-Hans'):
            index = ('fr', 'ar', 'zh-Hans').index(code)
            messages.update((key, values[index]) for key, values in ICLOUD_SETUP.items())
        desktop = dict(zip(desktop_keys, DESKTOP_ADDITIONS[code], strict=True))
        ordered_messages = dict(zip(SHARE_KEYS, SHARE_TEXT[code], strict=True))
        status = dict(zip(DESKTOP_STATUS_KEYS, DESKTOP_STATUS_TEXT[code], strict=True))
        messages['history_error_space'] = status.pop('history_error_space')
        for key, value in messages.items():
            ordered_messages[key] = value
            if key == 'connection_add':
                ordered_messages['connection_linux_accounts'] = status.pop('connection_linux_accounts')
            if key == 'icloud_error_web_access' and code in ICLOUD_ERRORS_TEXT:
                ordered_messages.update(zip(ICLOUD_ERRORS_KEYS, ICLOUD_ERRORS_TEXT[code], strict=True))
            for addition in DESKTOP_ADDITIONS_AFTER.get(key, ()):
                ordered_messages[addition] = desktop[addition]
        ordered_messages.update(status)
        ordered_messages.update(zip(HANDBOOK_KEYS, HANDBOOK_TEXT[code], strict=True))
        ordered_messages.update(zip(PROPERTY_KEYS, PROPERTY_TEXT[code], strict=True))
        # Keep Linux-specific labels next to related entries in the generated catalog.
        extra = supplement[code]
        messages = {}
        for key, value in ordered_messages.items():
            if key == 'connection_connect':
                messages['server_ftp_warning'] = extra.pop('server_ftp_warning')
            messages[key] = value
            if key == 'device_ntfs_writable':
                messages['properties_archive_readonly'] = extra.pop('properties_archive_readonly')
            if key == 'properties_archive_format':
                for field in ('cloud_account', 'cloud_status', 'cloud_total', 'cloud_used', 'cloud_free'):
                    messages[field] = extra.pop(field)
        messages.update(extra)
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
