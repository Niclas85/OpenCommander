"""Check explicit desktop navigation, connection and transfer resources in every app language."""
from pathlib import Path
import importlib.util
import json

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("localization_parity", ROOT / "ios/localization_parity_test.py")
parity = importlib.util.module_from_spec(spec)
spec.loader.exec_module(parity)
assert parity.placeholders("%lld MiB / %@ / %d / %%") == ["%%", "%@", "%d", "%lld"]
assert parity.placeholders("%lld") != parity.placeholders("%d")
assert parity.placeholders("%2$@") == ["%2$@"]
KEYS = {
    "transfer_pause", "transfer_resume", "transfer_pause_all", "transfer_resume_all",
    "transfer_remove_completed", "transfer_forget", "transfer_queued", "transfer_completed",
    "transfer_failed", "transfer_paused", "transfer_cancelled", "transfer_waiting_paths",
    "transfer_store_error", "transfer_cancel_recovery",
    "transfer_cancel_previous_metadata", "transfer_cancel_smb_claim",
    "transfer_source_volume_changed", "transfer_target_volume_changed", "transfer_target_readback_failed",
    "transfer_exfat_name_too_long", "transfer_target_ownership_lost", "transfer_target_partial",
    "transfer_queue", "transfer_parallel", "transfer_newer", "transfer_older",
    "transfer_page_status", "transfer_empty", "settings_done", "transfer_overall",
    "remote_invalid", "remote_missing", "remote_listing", "remote_changed", "remote_cycle",
    "remote_limit", "remote_unavailable", "remote_password_missing", "remote_ftp_failed", "remote_ssh_failed", "remote_unknown_size",
}
KEYS.update({
    "commander_tools", "commander_search", "commander_search_button", "commander_compare",
    "commander_rename", "connections", "connections_loading", "directory_copy_path",
    "eject_volume", "mount_volume", "filter_names", "filter_clear",
    "filter_no_matches", "filter_active_status", "location_add", "location_disabled",
    "location_disconnected", "location_desktop", "location_documents", "location_move_left",
    "location_move_right", "location_remove", "location_rename", "location_settings",
    "pane_active", "pane_inactive", "properties_accessed", "properties_archive_contents",
    "properties_archive_entries", "properties_available", "properties_capacity", "properties_compressed",
    "properties_filesystem", "properties_folder_entry_changed", "properties_folder_uncalculated", "properties_group", "properties_link",
    "properties_link_target", "properties_no", "properties_owner", "properties_readable",
    "properties_readonly", "properties_unknown", "properties_uri", "properties_writable",
    "properties_yes", "file_info_loading", "history_first", "history_last",
    "history_newer", "history_older", "remote_check_host", "remote_host",
    "remote_port", "remote_user", "remote_key", "remote_password",
    "remote_name", "remote_root", "remote_tls_ca", "remote_trust_save",
    "remote_ssh_password", "remote_delete", "remote_deleted", "cloud_setup",
    "cloud_connected", "cloud_connecting", "cloud_setup_continue", "cloud_setup_code",
    "cloud_setup_apple_id", "cloud_setup_password", "cloud_setup_begin", "cloud_setup_restart",
    "cloud_setup_browser", "cloud_setup_drive", "cloud_setup_phone", "cloud_setup_sms",
    "cloud_setup_sms_again", "cloud_setup_existing", "settings_save",
    "cloud_share_menu", "cloud_share_confirm_title", "cloud_share_confirm_message", "cloud_share_create",
    "cloud_share_link", "cloud_share_copy_link", "cloud_share_open_link", "cloud_share_close_link",
})

KEYS.update({
    "transfer_active_time", "transfer_already_copied", "transfer_cancelled_no_data",
    "transfer_cancelling", "transfer_check_progress", "transfer_checked",
    "transfer_compact", "transfer_control_wait", "transfer_copied",
    "transfer_copy_details", "transfer_delete_admission_failed", "transfer_delete_preparing",
    "transfer_delete_queued", "transfer_delete_recovery", "transfer_delete_retained",
    "transfer_deleting", "transfer_partial_location", "transfer_pausing",
    "transfer_phase_checkingPartial", "transfer_phase_checking_data", "transfer_phase_moving",
    "transfer_phase_planning", "transfer_phase_publishing", "transfer_phase_verifying",
    "transfer_phase_verifying_data", "transfer_phase_verifying_receipt", "transfer_previous_error", "transfer_processed",
    "transfer_remaining", "transfer_resize", "transfer_speed",
    "transfer_waiting_for_jobs", "transfer_resolve_paused_blockers", "transfer_smb_replace_refused",
})

KEYS.update({
    "browse_contents", "check_access", "choose_other_folder", "clipboard_copied",
    "clipboard_cut", "clipboard_empty", "cloud_local_archive", "cloud_storage",
    "computer_locations", "computer_root", "connect", "connect_to_server",
    "cut", "desktop_bridge_unavailable", "desktop_folder", "directory_empty",
    "directory_error", "directory_loading", "directory_retry", "directory_waiting",
    "downloads_folder", "drives", "drop_busy", "drop_destination_changed", "drop_loading", "transfer_destination_changed",
    "drop_original_unavailable", "external_drive", "file_handed_to_macos", "file_open_failed",
    "file_open_slow", "file_opening", "folder_created", "full_disk_access",
    "full_disk_access_active", "full_disk_access_denied", "full_disk_access_granted", "full_disk_access_message",
    "full_disk_access_opened", "full_disk_access_title", "full_disk_access_unavailable", "hidden_hidden",
    "hidden_visible", "home_folder", "image_invalid", "image_loading",
    "image_provider_error", "image_read_error", "image_waiting", "invalid_server_address",
    "locations", "mac_location", "more_apps", "network_share",
    "new_folder", "new_folder_name", "ntfs_extension_message", "ntfs_extension_settings",
    "ntfs_extension_title", "ntfs_read_only_status", "ok", "open",
    "open_system_settings", "open_with", "paste", "preview",
    "preview_unavailable", "refresh", "select_all", "server_address_prompt",
    "server_connection_failed", "server_connection_opened", "toggle_hidden", "transfer_delete_title",
    "transfer_details", "transfer_files", "transfer_moving", "transfer_running",
    "volume_mount_linux_driver", "volume_read_only", "volume_read_write", "volume_status",
})

KEYS.update({
    "cloud_backend_unavailable", "cloud_binding_reconfirm", "cloud_choose_config",
    "cloud_client_opened", "cloud_config_file", "cloud_google_custom_choice",
    "cloud_google_login_expired", "cloud_google_shared_choice", "cloud_invalid",
    "cloud_limit", "cloud_login_failed_title", "cloud_move_target_sync_unverified", "cloud_oauth_client_id",
    "cloud_oauth_denied", "cloud_oauth_desktop_secret", "cloud_oauth_expert",
    "cloud_recovery_delete", "cloud_remote_name", "cloud_root",
    "cloud_runtime_download", "cloud_runtime_extract", "cloud_runtime_metadata",
    "cloud_runtime_verify", "cloud_setup_answer", "cloud_setup_browser_wait",
    "cloud_setup_field_required", "cloud_setup_icloud_browser", "cloud_setup_option",
    "cloud_setup_required", "cloud_temporarily_unavailable", "cloud_test_save",
    "cloud_timeout",
})

KEYS.update({
    "calculate_folder_size", "commander_select", "extract_archive",
    "extract_complete", "file_created", "file_info_extra",
    "file_info_timeout", "folder_default_accept", "folder_default_finder",
    "folder_default_title", "folder_size_entry_limit", "folder_size_overflow",
    "folder_size_partial", "folder_size_read_errors", "folder_size_time_limit",
    "image_unsupported_file", "invalid_file_name", "new_file",
    "new_file_default", "new_item", "ntfs_automatic_write_settings",
    "onedrive_online_location_help", "onedrive_open_online", "onedrive_shared_local",
    "properties_zip_timestamp_note", "remote_download_phase", "remote_recovery",
    "remote_verify_phase", "rename_recovery_found", "rename_recovery_loading",
    "sort_date", "sort_name", "sort_size",
    "sort_type", "text_preview_readonly", "tools_changed",
    "tools_destination_exists", "tools_duplicate_destination", "tools_invalid_name",
    "tools_invalid_rule", "tools_unsupported_type", "volume_operation_complete",
    "zip_save_title", "zip_source_destination",
})

KEYS.update({
    "cloud_binding_complete", "cloud_binding_explanation", "cloud_config_changed",
    "cloud_config_private", "cloud_config_unreadable", "cloud_domain_disabled",
    "cloud_invalid_listing", "cloud_saved_folder_missing", "cloud_unavailable",
    "cloud_undo_account", "cloud_transfer_original_connection", "cloud_undo_changed", "undo_external_sync_unverified", "cloud_rate_limited",
    "cloud_runtime_unsafe",
})

KEYS.update({
    "cloud_icloud_credentials_incorrect", "cloud_icloud_incomplete", "cloud_icloud_login_denied",
    "cloud_icloud_signin_failed", "cloud_icloud_verification", "cloud_icloud_web_access",
    "cloud_login_incomplete", "cloud_drive_incomplete", "cloud_google_quota",
    "cloud_google_shared_unavailable", "cloud_google_signin_choice",
})

KEYS.update({
    "cloud_oauth_client_invalid", "cloud_oauth_expert_help", "cloud_oauth_port_busy",
    "cloud_oauth_token_failed", "cloud_setup_expired", "cloud_setup_use_sms_button",
    "cloud_setup_website_separate", "cloud_config_help", "cloud_setup_oauth_help",
    "cloud_setup_icloud_help", "cloud_ambiguous_names_hidden",
})

KEYS.update({"image_too_large", "preview_size_limit", "preview_timeout",
             "preview_preparation_timeout", "text_preview_truncated",
             "text_preview_unsupported", "archive_unreadable"})

source = (parity.IOS / "Localization.swift").read_text()
base = parity.swift_dictionary(source, "en")

def unique_object(pairs):
    result = {}
    for key, value in pairs:
        assert key not in result, (key, "duplicate JSON key")
        result[key] = value
    return result

for language in parity.LANGUAGES:
    if language in parity.NEW_LANGUAGES:
        values = json.loads((parity.IOS / f"Localization-{language}.json").read_text(), object_pairs_hook=unique_object)
    else:
        values = parity.swift_dictionary(source, language)
    for key in KEYS:
        assert key in values and isinstance(values[key], str) and values[key].strip(), (language, key, "explicit translation missing")
        assert parity.placeholders(values[key]) == parity.placeholders(base[key]), (language, key, "placeholder mismatch")
print(f"PASS: {len(KEYS)} explicit desktop navigation/connection/transfer labels in all {len(parity.LANGUAGES)} languages; no fallback accepted")
