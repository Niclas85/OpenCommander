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
    'connection_setup': 'connection_state_disconnected', 'connection_webdav_invalid': 'remote_webdav_invalid',
    'connection_webdav_auth': 'remote_webdav_auth', 'connection_webdav_tls': 'remote_tls_failed',
    'connection_webdav_timeout': 'remote_webdav_timeout', 'connection_webdav_unavailable': 'server_connection_failed',
    'server_name': 'remote_name', 'server_ca': 'remote_tls_ca', 'server_choose_ca': 'media_select',
    'server_start_folder': 'remote_root', 'server_choose_key': 'remote_choose_key', 'server_port': 'remote_port',
    'server_saved_secret': 'remote_password',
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
        for key in ('name', 'size', 'type', 'date_column', 'history', 'history_show', 'connection_filter', 'connection_title'):
            messages[key] = messages[key].rstrip(' ↕+−-…')
        for key, fields in {
            'filter_count': ('shown', 'total'), 'selected_count': ('count',),
            'transfer_page': ('page', 'pages', 'count'), 'transfer_waiting_jobs': ('jobs',),
            'history_undo_title': ('title',),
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
            messages['transfer_unverified_notice'] = UNVERIFIED_NOTICE[code]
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
