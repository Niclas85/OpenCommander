import Foundation
import Darwin

@main private struct Main {
    static func main() throws {
        setbuf(stdout, nil)
        let languages = ["en", "de", "fr", "es", "it", "pt", "nl", "sv", "ru", "uk", "pl", "tr", "id", "vi", "th", "hi", "ar", "ja", "ko", "zh-Hans"]
        let previewArchiveKeys = ["image_too_large", "preview_size_limit", "preview_timeout", "text_preview_timeout", "text_preview_truncated", "text_preview_unsupported", "archive_unreadable", "zip_read_only", "transfer_integrity_changed", "transfer_metadata_unsupported"]
        let cases: [(Int, String)] = [(260, "history_error_missing"), (513, "history_error_permission"), (516, "history_error_exists"), (640, "history_error_space"), (3072, "history_error_cancelled"), (9999, "history_error_generic")]
        let extra = ["history_error_legacy", "history_details", "history_undo_unavailable", "cloud_changed", "cloud_request_failed"]
        let remoteKeys = ["remote_invalid_host", "remote_invalid_port", "remote_key_unreadable", "remote_key_format", "remote_key_permissions", "remote_auth_failed", "remote_tls_failed", "remote_invalid", "remote_missing", "remote_listing", "remote_changed", "remote_cycle",
            "remote_limit", "remote_unavailable", "remote_password_missing", "remote_ftp_failed", "remote_ssh_failed", "remote_unknown_size",
            "remote_unsupported_item"]
        let navigationKeys = [
            "commander_tools", "commander_search", "commander_search_button", "commander_compare",
            "commander_rename", "connections", "connections_loading", "directory_copy_path",
            "eject_volume", "mount_volume", "filter_names", "filter_clear",
            "filter_no_matches", "filter_active_status", "location_add", "location_disabled",
            "location_disconnected", "location_desktop", "location_documents", "location_move_left",
            "location_move_right", "location_remove", "location_rename", "location_settings",
            "pane_active", "pane_inactive", "properties_accessed", "properties_archive_contents",
            "properties_archive_entries", "properties_available", "properties_capacity", "properties_compressed",
            "properties_filesystem", "properties_folder_uncalculated", "properties_group", "properties_link",
            "properties_link_target", "properties_no", "properties_owner", "properties_readable",
            "properties_readonly", "properties_unknown", "properties_uri", "properties_writable",
            "properties_yes", "file_info_loading", "history_first", "history_last",
            "history_newer", "history_older", "remote_check_host", "remote_host",
            "remote_port", "remote_user", "remote_key", "remote_password",
            "remote_name", "remote_root", "remote_tls_ca", "remote_trust_save",
            "remote_ssh_password", "remote_delete", "remote_deleted", "cloud_setup",
            "cloud_connected", "cloud_connecting", "cloud_setup_continue", "cloud_setup_code",
            "cloud_setup_apple_id", "cloud_setup_password", "cloud_setup_begin", "cloud_setup_restart",
            "cloud_setup_browser", "cloud_setup_drive", "cloud_setup_onedrive_personal", "cloud_setup_onedrive_select_help",
            "cloud_setup_phone", "cloud_setup_sms",
            "cloud_setup_sms_again", "cloud_setup_existing", "settings_save",
        ]
        let phaseKeys = [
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
            "transfer_waiting_for_jobs",
        ]
        let desktopKeys = [
            "browse_contents", "check_access", "choose_other_folder", "clipboard_copied",
            "clipboard_cut", "clipboard_empty", "cloud_local_archive", "cloud_storage",
            "computer_locations", "computer_root", "connect", "connect_to_server",
            "cut", "desktop_bridge_unavailable", "desktop_folder", "directory_empty",
            "directory_error", "directory_loading", "directory_retry", "directory_waiting",
            "downloads_folder", "drives", "drop_busy", "drop_loading",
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
            "volume_read_only", "volume_read_write", "volume_status",
        ]
        let cloudFormKeys = [
            "cloud_backend_unavailable", "cloud_binding_reconfirm", "cloud_choose_config",
            "cloud_client_opened", "cloud_config_file", "cloud_google_custom_choice",
            "cloud_google_login_expired", "cloud_google_shared_choice", "cloud_invalid",
            "cloud_limit", "cloud_login_failed_title", "cloud_oauth_client_id",
            "cloud_oauth_denied", "cloud_oauth_desktop_secret", "cloud_oauth_expert",
            "cloud_recovery_delete", "cloud_remote_name", "cloud_root",
            "cloud_runtime_download", "cloud_runtime_extract", "cloud_runtime_metadata",
            "cloud_runtime_verify", "cloud_setup_answer", "cloud_setup_browser_wait",
            "cloud_setup_field_required", "cloud_setup_icloud_browser", "cloud_setup_option",
            "cloud_setup_required", "cloud_session_expired", "cloud_temporarily_unavailable", "cloud_test_save",
            "cloud_timeout",
        ]
        let cloudFormErrorKeys = ["cloud_backend_unavailable", "cloud_google_login_expired", "cloud_invalid", "cloud_limit",
            "cloud_oauth_denied", "cloud_session_expired", "cloud_temporarily_unavailable", "cloud_timeout"]
        let toolPropertyKeys = [
            "calculate_folder_size", "commander_select", "extract_archive",
            "extract_complete", "file_created", "file_info_extra",
            "file_info_timeout", "folder_default_accept", "folder_default_finder",
            "folder_default_title", "folder_size_entry_limit", "folder_size_overflow",
            "folder_size_partial", "folder_size_read_errors", "folder_size_subfolders", "folder_size_time_limit",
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
        ]
        let cloudRecoveryKeys = [
            "cloud_binding_complete", "cloud_binding_explanation", "cloud_config_changed",
            "cloud_config_private", "cloud_config_unreadable", "cloud_domain_disabled",
            "cloud_invalid_listing", "cloud_saved_folder_missing", "cloud_unavailable",
            "cloud_undo_account", "cloud_undo_changed", "cloud_rate_limited",
            "cloud_runtime_unsafe",
        ]
        let cloudRecoveryErrorKeys = [
            "cloud_config_changed", "cloud_config_private", "cloud_config_unreadable",
            "cloud_domain_disabled", "cloud_invalid_listing", "cloud_saved_folder_missing",
            "cloud_unavailable", "cloud_undo_account", "cloud_undo_changed",
            "cloud_rate_limited", "cloud_runtime_unsafe",
        ]
        let cloudAuthKeys = [
            "cloud_icloud_credentials_incorrect", "cloud_icloud_incomplete", "cloud_icloud_login_denied",
            "cloud_icloud_signin_failed", "cloud_icloud_verification", "cloud_icloud_web_access",
            "cloud_icloud_drive_required",
            "cloud_login_incomplete", "cloud_drive_incomplete", "cloud_google_quota",
            "cloud_google_shared_unavailable", "cloud_google_signin_choice",
        ]
        let cloudAuthErrorKeys = [
            "cloud_icloud_credentials_incorrect", "cloud_icloud_incomplete", "cloud_icloud_login_denied",
            "cloud_icloud_signin_failed", "cloud_icloud_verification", "cloud_icloud_web_access",
            "cloud_icloud_drive_required",
            "cloud_login_incomplete", "cloud_drive_incomplete", "cloud_google_quota",
            "cloud_google_shared_unavailable",
        ]
        let assistantKeys = [
            "cloud_oauth_client_invalid", "cloud_oauth_expert_help", "cloud_oauth_port_busy",
            "cloud_oauth_token_failed", "cloud_setup_expired", "cloud_setup_use_sms_button",
            "cloud_setup_website_separate", "cloud_config_help", "cloud_setup_oauth_help",
            "cloud_setup_icloud_help", "cloud_ambiguous_names_hidden",
        ]
        let callbackErrorKeys = ["cloud_oauth_client_invalid", "cloud_oauth_port_busy", "cloud_oauth_token_failed", "cloud_setup_expired"]
        let old = L10n.currentLanguage
        defer { L10n.currentLanguage = old }
        var failures: [Data] = []
        for (code, _) in cases {
            // Persist only stable error identity; never the system-language text.
            let failure = HistoryFailure(NSError(domain: NSCocoaErrorDomain, code: code,
                userInfo: [NSLocalizedDescriptionKey: "UNEXPECTED_HOST_ENGLISH /private/credential-path"]))
            failures.append(try JSONEncoder().encode(failure))
        }
        let networkCases: [(Int, String)] = [
            (NSURLErrorTimedOut, "cloud_temporarily_unavailable"), (NSURLErrorCannotFindHost, "cloud_temporarily_unavailable"),
            (NSURLErrorCannotConnectToHost, "cloud_temporarily_unavailable"), (NSURLErrorDNSLookupFailed, "cloud_temporarily_unavailable"),
            (NSURLErrorNetworkConnectionLost, "cloud_temporarily_unavailable"), (NSURLErrorNotConnectedToInternet, "cloud_temporarily_unavailable"),
            (NSURLErrorCancelled, "history_error_cancelled")
        ]
        let networkErrors = networkCases.map { NSError(domain: NSURLErrorDomain, code: $0.0,
            userInfo: [NSLocalizedDescriptionKey: "HOST_ENGLISH_PRIVATE_CAPABILITY_URL"]) }
        let savedNetworkErrors = try networkErrors.map { try JSONEncoder().encode(HistoryFailure($0)) }
        let savedRemoteErrors = try remoteKeys.map {
            try JSONEncoder().encode(HistoryFailure(NSError(domain: "OpenCommander.Remote", code: 1,
                userInfo: [NSLocalizedDescriptionKey: $0])))
        }
        guard savedNetworkErrors.allSatisfy({ !String(decoding: $0, as: UTF8.self).contains("PRIVATE_CAPABILITY") }) else { fatalError("Network history persisted host/private text") }
        let savedCloudFormErrors = try cloudFormErrorKeys.map {
            try JSONEncoder().encode(HistoryFailure(NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: $0])))
        }
        let savedCloudRecoveryErrors = try cloudRecoveryErrorKeys.map {
            try JSONEncoder().encode(HistoryFailure(NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: $0])))
        }
        let savedCloudAuthErrors = try cloudAuthErrorKeys.map {
            try JSONEncoder().encode(HistoryFailure(NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: $0])))
        }
        let savedCallbackErrors = try callbackErrorKeys.map {
            try JSONEncoder().encode(HistoryFailure(NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: $0])))
        }
        let recoveryName = ".OpenCommander-Undo-" + UUID().uuidString
        let recoveryError = NSError(domain: "OpenCommander.Cloud", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed", HistoryFailure.recoveryNameUserInfoKey: recoveryName])
        let savedRecovery = try JSONEncoder().encode(HistoryFailure(recoveryError))
        let unsafeRecovery = NSError(domain: "OpenCommander.Cloud", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed", HistoryFailure.recoveryNameUserInfoKey: "/private/PRIVATE_CAPABILITY_OR_PATH"])
        guard HistoryFailure(unsafeRecovery).recoveryName == nil else { fatalError("Arbitrary recovery paths persisted in History") }
        let replacedName = ".OpenCommander-Replaced-" + UUID().uuidString
        let replacementRecovery = NSError(domain: "OpenCommander.Cloud", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "remote_replace_recovery", HistoryFailure.recoveryNameUserInfoKey: replacedName])
        let savedReplacementRecovery = try JSONEncoder().encode(HistoryFailure(replacementRecovery))
        for invalid in ["/private/PRIVATE_CAPABILITY_OR_PATH", recoveryName, ".OpenCommander-Replaced-not-a-UUID", "https://PRIVATE_CAPABILITY.example"] {
            let error = NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "remote_replace_recovery", HistoryFailure.recoveryNameUserInfoKey: invalid])
            guard HistoryFailure(error).recoveryName == nil && !HistoryFailure(error).message.contains("PRIVATE_CAPABILITY") else {
                fatalError("Replacement recovery persisted an unrelated or private recovery name")
            }
        }
        L10n.currentLanguage = "en"
        let volumeKeys = ["undo_source_volume_changed", "undo_destination_volume_changed"]
        let directoryKeys = ["transfer_check_source_directory", "transfer_check_destination_directory"]
        let savedVolumeFailures = try volumeKeys.indices.map { index in
            try JSONEncoder().encode(HistoryFailure(NSError(domain: "OpenCommander.FileSafety", code: 4 + index)))
        }
        let englishVolumeMessages = volumeKeys.map { L10n.get($0) }
        let sampleName = "Prüfung 100% 日本語"
        let englishDirectoryMessages = directoryKeys.map { L10n.get($0, sampleName) }
        let english = Dictionary(uniqueKeysWithValues: (cases.map { $0.1 } + extra + remoteKeys + cloudFormErrorKeys + cloudRecoveryErrorKeys + cloudAuthErrorKeys + callbackErrorKeys).map { ($0, L10n.get($0)) })
        let englishReadOnly = L10n.get("history_error_readonly")
        let englishEmptyArchive = L10n.get("archive_empty")
        var explicitResourceKeys = navigationKeys + phaseKeys + desktopKeys
        explicitResourceKeys += cloudFormKeys + toolPropertyKeys + cloudRecoveryKeys
        explicitResourceKeys += cloudAuthKeys + assistantKeys + previewArchiveKeys
        explicitResourceKeys.append("transfer_cancel_recovery")
        explicitResourceKeys.append("history_error_busy")
        explicitResourceKeys.append("settings_done")
        explicitResourceKeys += ["drop_load_timeout", "drop_representation_unavailable"]
        for language in languages {
            L10n.currentLanguage = language
            for index in volumeKeys.indices {
                let failure = try JSONDecoder().decode(HistoryFailure.self, from: savedVolumeFailures[index])
                let expected = L10n.get(volumeKeys[index])
                guard expected != volumeKeys[index], failure.message == expected,
                      language == "en" || expected != englishVolumeMessages[index] else {
                    fatalError("Missing localized drive reconnect error: \(language) / \(volumeKeys[index])")
                }
            }
            for index in directoryKeys.indices {
                let message = L10n.get(directoryKeys[index], sampleName)
                guard message.contains(sampleName),
                      language == "en" || message != englishDirectoryMessages[index] else {
                    fatalError("Missing localized directory status: \(language) / \(directoryKeys[index])")
                }
            }
            for (error, key) in [(CommanderArchiveFailure.empty, "archive_empty"), (.unreadable, "archive_unreadable"),
                                 (.destinationChanged, "transfer_destination_changed")] {
                let saved = try JSONEncoder().encode(HistoryFailure(error))
                let failure = try JSONDecoder().decode(HistoryFailure.self, from: saved)
                guard failure.domain == CommanderArchiveFailure.errorDomain,
                      failure.code == error.rawValue, failure.message == L10n.get(key),
                      failure.message != key, HistoryFailure.presentation(error) == failure.message else {
                    fatalError("Archive failure lost its localized diagnosis: \(language)")
                }
            }
            precondition(language == "en" || L10n.get("archive_empty") != englishEmptyArchive,
                         "The empty archive message fell back to English")
            // Reproduce the persisted identity seen after native Escape in a
            // cloud conflict, including histories written before this fix.
            let oldCancellation = try JSONDecoder().decode(HistoryFailure.self,
                from: Data(#"{"domain":"Swift.CancellationError","code":1}"#.utf8))
            let cancellation = CancellationError()
            let freshCancellation = try JSONDecoder().decode(HistoryFailure.self,
                from: JSONEncoder().encode(HistoryFailure(cancellation)))
            let bridgedCancellation = NSError(domain: "Swift.CancellationError", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "PRIVATE_HOST_CANCELLATION_TEXT"])
            guard oldCancellation.message == L10n.get("history_error_cancelled"),
                  freshCancellation.message == L10n.get("history_error_cancelled"),
                  HistoryFailure.presentation(cancellation) == L10n.get("history_error_cancelled"),
                  HistoryFailure.presentation(bridgedCancellation) == L10n.get("history_error_cancelled"),
                  HistoryFailure(NSError(domain: "Swift.CancellationError", code: 2)).message == L10n.get("history_error_generic") else {
                fputs("FAIL typed and persisted Swift cancellation localization: \(language)\n", stderr)
                exit(1)
            }
            print("PASS typed and persisted Swift cancellation localization: \(language)")
            for code in [2, 3] {
                let error = NSError(domain: "OpenCommander.NASExclusiveCopy", code: code)
                let saved = try JSONEncoder().encode(HistoryFailure(error))
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: saved)
                guard restored.domain == error.domain, restored.code == code,
                      restored.message == L10n.get("transfer_integrity_changed"),
                      restored.undoMessage == L10n.get("undo_changed") else {
                    fatalError("Undo verification lost its context or stable error identity: \(language)")
                }
            }
            for (domain, code) in [(NSOSStatusErrorDomain, -47), (NSPOSIXErrorDomain, Int(EBUSY))] {
                let error = NSError(domain: domain, code: code,
                    userInfo: [NSLocalizedDescriptionKey: "PRIVATE_HOST_BUSY_DIAGNOSTIC"])
                let saved = try JSONEncoder().encode(HistoryFailure(error))
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: saved)
                guard restored.domain == domain, restored.code == code,
                      restored.message == L10n.get("history_error_busy"),
                      HistoryFailure.presentation(error) == restored.message,
                      !String(decoding: saved, as: UTF8.self).contains("PRIVATE_HOST_BUSY_DIAGNOSTIC") else {
                    fatalError("Busy file/volume error lost localization or stable identity: \(language)")
                }
            }
            let restoredReplacement = try JSONDecoder().decode(HistoryFailure.self, from: savedReplacementRecovery)
            let replacementMessage = L10n.get("remote_replace_recovery") + "\n" + L10n.get("recovery_retained", replacedName)
            guard restoredReplacement.recoveryName == replacedName, restoredReplacement.message == replacementMessage,
                  HistoryFailure.presentation(replacementRecovery) == replacementMessage, !replacementMessage.contains("%@") else {
                fatalError("Replacement recovery localization failed: \(language)")
            }
            let restoredRecovery = try JSONDecoder().decode(HistoryFailure.self, from: savedRecovery)
            let recoveryMessage = L10n.get("cloud_undo_changed") + "\n" + L10n.get("recovery_retained", recoveryName)
            guard restoredRecovery.recoveryName == recoveryName, restoredRecovery.message == recoveryMessage,
                  HistoryFailure.presentation(recoveryError) == recoveryMessage,
                  !recoveryMessage.contains("%@"), !HistoryFailure(unsafeRecovery).message.contains("PRIVATE_CAPABILITY") else {
                fatalError("Persisted folder recovery localization/path filtering failed: \(language)")
            }
            for code in 0...9 {
                let error = NSError(domain: "OpenCommander.DurableFileCopy", code: code,
                    userInfo: [NSLocalizedDescriptionKey: "UNEXPECTED_HOST_ENGLISH_PRIVATE_PATH"])
                let failure = try JSONDecoder().decode(HistoryFailure.self, from: JSONEncoder().encode(HistoryFailure(error)))
                let key: String
                switch code {
                case 4: key = "history_error_cancelled"
                case 6: key = "transfer_target_volume_changed"
                case 7: key = "transfer_metadata_unsupported"
                case 8: key = "transfer_source_volume_changed"
                case 9: key = "transfer_ntfs_legacy_restart"
                default: key = "transfer_integrity_changed"
                }
                guard failure.domain == "OpenCommander.DurableFileCopy", failure.code == code,
                      failure.message == L10n.get(key), HistoryFailure.presentation(error) == L10n.get(key),
                      !failure.message.contains("UNEXPECTED_HOST_ENGLISH_PRIVATE_PATH"),
                      code != 9 || failure.message.contains(L10n.get("transfer_resume")) &&
                          (language == "en" || failure.message != L10n.strings["en"]?[key]) else {
                    fatalError("Durable error lost stable identity/localization: \(language) / \(code)")
                }
            }
            for code in 0...5 {
                let error = NSError(domain: "OpenCommander.NASExclusiveCopy", code: code,
                    userInfo: [NSLocalizedDescriptionKey: "UNEXPECTED_HOST_ENGLISH_PRIVATE_PATH"])
                let saved = try JSONEncoder().encode(HistoryFailure(error))
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: saved)
                let key = code == 1 ? "history_error_exists" : code == 5 ? "transfer_metadata_unsupported" : "transfer_integrity_changed"
                guard restored.message == L10n.get(key), HistoryFailure.presentation(error) == L10n.get(key),
                      !String(decoding: saved, as: UTF8.self).contains("UNEXPECTED_HOST_ENGLISH_PRIVATE_PATH") else {
                    fatalError("NAS error lost stable localized identity: \(language) / \(code)")
                }
            }
            let quota = HistoryFailure(POSIXError(.EDQUOT))
            let savedQuota = try JSONDecoder().decode(HistoryFailure.self, from: JSONEncoder().encode(quota))
            precondition(savedQuota.code == Int(EDQUOT) && savedQuota.message == L10n.get("history_error_space"),
                         "Disk quota must retain its code and use the localized space error")
            for (domain, code) in [(NSPOSIXErrorDomain, Int(EROFS)), (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError)] {
                let error = NSError(domain: domain, code: code)
                let data = try JSONEncoder().encode(HistoryFailure(error))
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: data)
                let message = restored.message
                guard restored.domain == domain, restored.code == code,
                      message == L10n.get("history_error_readonly"),
                      message != "history_error_readonly", language == "en" || message != englishReadOnly,
                      message != L10n.get("mobile_error_readonly"),
                      message != L10n.get("history_error_permission"),
                      HistoryFailure.presentation(error) == message else {
                    fatalError("Read-only filesystem lost its specific explanation: \(language)")
                }
            }
            for (index, test) in cases.enumerated() {
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: failures[index])
                let expected = L10n.get(test.1), actual = restored.message
                guard !actual.isEmpty, actual != test.1, actual == expected,
                      !actual.contains("UNEXPECTED_HOST_ENGLISH"), !actual.contains("credential-path"),
                      language == "en" || actual != english[test.1] else { fatalError("History localization failed: \(language) / \(test.1)") }
            }
            for key in extra {
                let value = L10n.get(key)
                guard !value.isEmpty, value != key, language == "en" || value != english[key] else { fatalError("History label fallback: \(language) / \(key)") }
            }
            for key in ["cloud_changed", "cloud_request_failed"] {
                let failure = HistoryFailure(NSError(domain: "OpenCommander.Cloud", code: 403, userInfo: [NSLocalizedDescriptionKey: key]))
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: JSONEncoder().encode(failure))
                guard restored.providerKey == key, restored.code == 403, restored.message == L10n.get(key) else { fatalError("Cloud error identity lost: \(language)") }
            }
            let denied = NSError(domain: "OpenCommander.Cloud", code: 403,
                userInfo: [NSLocalizedDescriptionKey: "history_error_permission"])
            let savedDenial = try JSONEncoder().encode(HistoryFailure(denied))
            let restoredDenial = try JSONDecoder().decode(HistoryFailure.self, from: savedDenial)
            precondition(restoredDenial.code == 403 && restoredDenial.message == L10n.get("history_error_permission"),
                         "Cloud permission denial lost its localized reason")
            for (index, key) in remoteKeys.enumerated() {
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: savedRemoteErrors[index])
                let error = NSError(domain: "OpenCommander.Remote", code: 1, userInfo: [NSLocalizedDescriptionKey: key])
                guard restored.domain == "OpenCommander.Remote", restored.code == 1, restored.providerKey == key,
                      restored.message == L10n.get(key), HistoryFailure.presentation(error) == restored.message,
                      language == "en" || restored.message != english[key] else {
                    fatalError("Server error localization failed: \(language) / \(key)")
                }
            }
            for (index, network) in networkCases.enumerated() {
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: savedNetworkErrors[index])
                guard restored.domain == NSURLErrorDomain, restored.code == network.0,
                      restored.message == L10n.get(network.1), HistoryFailure.presentation(networkErrors[index]) == L10n.get(network.1) else { fatalError("Network localization failed: \(language) / \(network.0)") }
            }
            for (index, key) in cloudFormErrorKeys.enumerated() {
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: savedCloudFormErrors[index])
                guard restored.domain == "OpenCommander.Cloud", restored.code == 1, restored.providerKey == key,
                      restored.message == L10n.get(key), language == "en" || restored.message != english[key] else {
                    fatalError("Cloud form failure localization failed: \(language) / \(key)")
                }
            }
            for (index, key) in cloudRecoveryErrorKeys.enumerated() {
                if ["cloud_domain_disabled", "cloud_unavailable"].contains(key) { continue }
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: savedCloudRecoveryErrors[index])
                guard restored.domain == "OpenCommander.Cloud", restored.code == 1, restored.providerKey == key,
                      restored.message == L10n.get(key), language == "en" || restored.message != english[key] else {
                    fatalError("Cloud recovery failure localization failed: \(language) / \(key)")
                }
            }
            for (index, key) in cloudAuthErrorKeys.enumerated() {
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: savedCloudAuthErrors[index])
                guard restored.domain == "OpenCommander.Cloud", restored.code == 1, restored.providerKey == key,
                      restored.message == L10n.get(key), language == "en" || restored.message != english[key] else {
                    fatalError("Authentication failure localization failed: \(language) / \(key)")
                }
            }
            for (index, key) in callbackErrorKeys.enumerated() {
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: savedCallbackErrors[index])
                guard restored.domain == "OpenCommander.Cloud", restored.code == 1, restored.providerKey == key,
                      restored.message == L10n.get(key), language == "en" || restored.message != english[key] else {
                    fatalError("Callback/configuration failure localization failed: \(language) / \(key)")
                }
            }
            let certificateError = NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
                userInfo: [NSLocalizedDescriptionKey: "CERTIFICATE_DIAGNOSTIC_MUST_REMAIN_SPECIFIC"])
            guard HistoryFailure.presentation(certificateError) == "CERTIFICATE_DIAGNOSTIC_MUST_REMAIN_SPECIFIC" else { fatalError("Certificate diagnostic was hidden as a generic retry message") }
            let explicit: [String: String]
            if let builtIn = L10n.strings[language] { explicit = builtIn }
            else {
                guard let resource = Bundle.main.url(forResource: "Localization-" + language, withExtension: "json") else {
                    fatalError("Missing bundled locale: \(language)")
                }
                explicit = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resource))
            }
            // Exercise every supplied string through the real locale loader,
            // including new long help text and JSON resources. The separate
            // full parity gate still rejects missing reference keys.
            for (key, expected) in explicit {
                guard !expected.isEmpty, L10n.get(key) == expected else {
                    fatalError("Explicit locale entry was not loaded: \(language) / \(key)")
                }
            }
            print("PASS explicit runtime locale loading: \(language), \(explicit.count) supplied entries; full schema completeness checked separately")
            for key in explicitResourceKeys {
                guard let expected = explicit[key], !expected.isEmpty, L10n.get(key) == expected else {
                    fatalError("Navigation used fallback or missing bundled translation: \(language) / \(key)")
                }
            }
            guard !L10n.get("zip_read_only").contains("ZIP") else {
                fatalError("Generic archive refusal incorrectly says ZIP: \(language)")
            }
            let limit = L10n.get("preview_size_limit", Int64(5_000_000_123))
            guard limit.contains("5000000123"), !limit.contains("%lld"), limit != L10n.get("preview_size_limit") else {
                fatalError("64-bit preview limit was truncated or left unformatted: \(language)")
            }
            for key in ["transfer_delete_retained", "transfer_partial_location", "transfer_waiting_for_jobs"] {
                let formatted = L10n.get(key, "OWNED_QA_REFERENCE")
                guard formatted.contains("OWNED_QA_REFERENCE"), !formatted.contains("%@") else {
                    fatalError("Phase reference formatting failed: \(language) / \(key)")
                }
            }
            guard L10n.get("transfer_checked") != L10n.get("transfer_copied"),
                  L10n.get("transfer_pausing") != L10n.get("transfer_paused"),
                  L10n.get("transfer_cancelling") != L10n.get("transfer_cancelled") else {
                fatalError("Requested control or verification mislabeled as completed: \(language)")
            }
            for key in ["directory_error", "image_read_error"] {
                let value = L10n.get(key, "OWNED_QA_DIAGNOSTIC")
                guard value.contains("OWNED_QA_DIAGNOSTIC"), value.components(separatedBy: "\n").count >= 3,
                      !value.contains("\\n"), !value.contains("%@") else {
                    fatalError("Multiline desktop error formatting failed: \(language) / \(key)")
                }
            }
            guard L10n.get("clipboard_copied", 3).contains("3"), L10n.get("clipboard_cut", 5).contains("5"),
                  L10n.get("volume_status", "QA_VOLUME", "QA_FS", "QA_ACCESS").contains("QA_ACCESS"),
                  L10n.get("more_apps").contains("haenggi.vip") else {
                fatalError("Desktop count/status/link formatting failed: \(language)")
            }
            guard L10n.get("cloud_oauth_client_id") != L10n.get("cloud_setup_password"),
                  L10n.get("cloud_oauth_desktop_secret") != L10n.get("cloud_setup_password"),
                  L10n.get("cloud_setup_icloud_browser").contains("iCloud.com") else {
                fatalError("Cloud application identity/account password or website labels conflated: \(language)")
            }
            let propertyFields = ["QA_OWNER", "QA_GROUP", "QA_CAPACITY", "QA_AVAILABLE"]
            let properties = L10n.get("file_info_extra", propertyFields[0], propertyFields[1], propertyFields[2], propertyFields[3])
            let propertyPositions = propertyFields.compactMap { properties.range(of: $0)?.lowerBound }
            guard propertyPositions.count == 4, propertyPositions == propertyPositions.sorted(),
                  properties.components(separatedBy: "\n").count >= 6, !properties.contains("\\n"), !properties.contains("%@") else {
                fatalError("Properties field mapping failed: \(language)")
            }
            let partial = L10n.get("folder_size_partial", "QA_SIZE", 17, 3, "QA_REASON")
            let partialPositions = ["QA_SIZE", "17", "3", "QA_REASON"].compactMap { partial.range(of: $0)?.lowerBound }
            guard partialPositions.count == 4, partialPositions == partialPositions.sorted(),
                  partial.components(separatedBy: "\n").count >= 3, !partial.contains("\\n"), !partial.contains("%@"), !partial.contains("%d") else {
                fatalError("Partial size/result/error mapping failed: \(language)")
            }
            for key in ["sort_date", "sort_name", "sort_size", "sort_type"] {
                guard L10n.get(key).contains("↕") else { fatalError("Sort indicator lost: \(language) / \(key)") }
            }
            for key in ["tools_changed", "tools_destination_exists", "tools_duplicate_destination", "tools_invalid_name", "file_created", "rename_recovery_found"] {
                let message = L10n.get(key, "QA_FILE_REFERENCE")
                guard message.contains("QA_FILE_REFERENCE"), !message.contains("%@") else {
                    fatalError("File tool reference formatting failed: \(language) / \(key)")
                }
            }
            for key in ["cloud_domain_disabled", "cloud_unavailable"] {
                let message = L10n.get(key, "QA_CLOUD_PROVIDER")
                guard message.contains("QA_CLOUD_PROVIDER"), !message.contains("%@") else {
                    fatalError("Provider state formatting failed: \(language) / \(key)")
                }
            }
            for domain in ["OpenCommander.Cloud", "OpenCommander.Remote"] {
                let unknown = NSError(domain: domain, code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "provider diagnostic https://example.invalid/?token=SYNTHETIC_SECRET"
                ])
                guard HistoryFailure.presentation(unknown) == L10n.get("history_error_generic") else {
                    fatalError("Unknown provider error exposed raw diagnostics: \(language) / \(domain)")
                }
            }
            guard L10n.get("cloud_config_private").contains("600") else {
                fatalError("Private configuration permission requirement lost: \(language)")
            }
            for key in ["cloud_domain_disabled", "cloud_unavailable"] {
                let bare = NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: key])
                let current = HistoryFailure(bare)
                let legacy = try JSONDecoder().decode(HistoryFailure.self, from: JSONSerialization.data(withJSONObject:
                    ["domain": "OpenCommander.Cloud", "code": 1, "providerKey": key]))
                guard current.providerKey == nil, current.message == L10n.get("history_error_generic"),
                      legacy.message == current.message, HistoryFailure.presentation(bare) == current.message,
                      !legacy.message.contains("%@") else {
                    fatalError("Bare provider template leaked an unexpanded placeholder: \(language) / \(key)")
                }
            }
            guard L10n.get("cloud_icloud_credentials_incorrect") != L10n.get("cloud_icloud_verification"),
                  L10n.get("cloud_icloud_credentials_incorrect") != L10n.get("cloud_icloud_web_access"),
                  L10n.get("cloud_icloud_login_denied").contains("401"),
                  L10n.get("cloud_google_quota") != L10n.get("cloud_google_login_expired"),
                  !L10n.get("cloud_google_quota").localizedCaseInsensitiveContains("rclone") else {
                fatalError("Authentication cause/HTTP/quota distinctions lost: \(language)")
            }
            let expiredSession = NSError(domain: "OpenCommander.Cloud", code: 1,
                                         userInfo: [NSLocalizedDescriptionKey: "cloud_session_expired"])
            guard HistoryFailure(expiredSession).accountAction == .signIn,
                  HistoryFailure.presentation(expiredSession) == L10n.get("cloud_session_expired"),
                  !L10n.get("cloud_session_expired").localizedCaseInsensitiveContains("rclone") else {
                fatalError("A rejected session lost its native reconnect action or message: \(language)")
            }
            guard L10n.get("cloud_oauth_expert_help").contains("http://localhost:53682/"),
                  L10n.get("cloud_oauth_expert_help").contains("PKCE"),
                  L10n.get("cloud_oauth_port_busy").contains("53682"),
                  L10n.get("cloud_setup_use_sms_button").contains("sms") else {
                fatalError("Authentication protocol identifiers were translated or lost: \(language)")
            }
            let filter = L10n.get("filter_active_status", 2, 7)
            guard let shown = filter.range(of: "2"), let total = filter.range(of: "7"), shown.lowerBound < total.lowerBound,
                  !filter.contains("%d") else { fatalError("Filtered/total count order changed: \(language)") }
            let page = L10n.get("transfer_page_status", 2, 4, 9)
            guard page.contains("2"), page.contains("4"), page.contains("9"), !page.contains("%d"),
                  !page.contains("transfer_page_status") else { fatalError("Transfer pagination formatting failed: \(language)") }
            print("PASS \(language): persisted coded failures follow selected language; labels avoid English fallback and host/private error text")
        }
        let mountKeys = ["volume_mount_locked", "volume_mount_failed", "volume_mount_path_missing"]
        L10n.currentLanguage = "en"
        let englishMountMessages = mountKeys.map { L10n.get($0) }
        guard Set(englishMountMessages).count == mountKeys.count,
              zip(englishMountMessages, mountKeys).allSatisfy({ $0 != $1 }) else {
            fatalError("Mount error messages must be distinct and translated")
        }
        L10n.currentLanguage = "de-CH"
        let storedDelete = CloudOperationRecord(action: "delete", source: "Test folder", destination: "Recovery", actionKey: "delete")
        let decodedDelete = try JSONDecoder().decode(CloudOperationRecord.self, from: JSONEncoder().encode(storedDelete))
        guard decodedDelete.displayAction == "Löschen",
              L10n.get("undo_progress", decodedDelete.displayAction) == "Rückgängig: Löschen" else {
            fatalError("Persisted cloud deletion action exposes an untranslated key")
        }
        print("PASS persisted cloud deletion action and Undo label are localized")
        for (index, key) in mountKeys.enumerated() {
            let error = NSError(domain: "OpenCommander.VolumeMount", code: index + 1,
                                userInfo: [NSLocalizedDescriptionKey: "/private/PRIVATE_MOUNT_PATH"])
            let message = HistoryFailure(error).message
            guard message == L10n.get(key), message != key, message != englishMountMessages[index],
                  !message.contains("PRIVATE_MOUNT_PATH") else {
                fatalError("Mount cause was lost or exposed private metadata")
            }
        }
        print("PASS three distinct localized volume mount failures without private diagnostics")
        guard L10n.get("ok") == "OK", L10n.get("history_error_space") != english["history_error_space"] else { fatalError("German regional language failed") }
        L10n.currentLanguage = "zh_CN"
        guard L10n.get("history_details") == "操作详情" else { fatalError("Chinese regional resource failed") }
        L10n.currentLanguage = "in_ID"
        guard L10n.get("history_details") == "Detail operasi" else { fatalError("Indonesian alias failed") }
        print("PASS localized History: 20 languages, 56 valid persisted error identities plus ten durable file and six NAS transfer error codes and two malformed provider-template checks each, bounded original-target recovery names with four private/cross-prefix refusals, \(explicitResourceKeys.count) explicit desktop/navigation/connection/property/phase labels each, filtered/total count order, transfer page formatting and regional aliases; no account or personal-file mutations")
    }
}
