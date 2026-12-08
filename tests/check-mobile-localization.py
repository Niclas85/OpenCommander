"""Release gate for the iPhone storage/permission strings in all supported languages."""
from pathlib import Path
import json
import re
source = (Path(__file__).resolve().parents[1] / 'ios/OpenCommander/Localization.swift').read_text()
source = source.split('private static let mobileStrings:', 1)[1].split('static func get(', 1)[0]
blocks = re.findall(r'^        "([^"]+)": \[\n(.*?)^        \],', source, re.M | re.S)
expected = set('en de fr es it pt nl zh-Hans ja ko ar hi ru tr pl id vi th uk sv'.split())
assert {language for language, _ in blocks} == expected
required_keys = {
    'mobile_path', 'mobile_places', 'mobile_connect_folder', 'mobile_browse_note',
    'mobile_focus', 'mobile_two_panes', 'mobile_shared', 'mobile_allowed',
    'mobile_limited', 'mobile_ask', 'mobile_denied', 'mobile_choose_note',
    'mobile_local_note', 'mobile_saved_note', 'mobile_error_space',
    'mobile_error_permission', 'mobile_error_readonly', 'archive_empty',
    'history_error_readonly', 'mobile_error_missing', 'mobile_error_network',
    'mobile_error_provider', 'file_type_archive', 'smb_auth_failed',
}
keys_by_language = {}
for language, body in blocks:
    entries = re.findall(r'^            (".*?"): (".*"),$', body, re.M)
    values = {json.loads(k): json.loads(v) for k, v in entries}
    assert len(entries) == len(values), language
    assert all(values.values()), language
    assert required_keys <= values.keys(), (language, sorted(required_keys - values.keys()))
    assert all('%' not in value for value in values.values()), language
    keys_by_language[language] = set(values)
english = keys_by_language['en']
for language, keys in keys_by_language.items():
    assert keys == english, (language, sorted(english - keys), sorted(keys - english))
print(f'PASS: {len(english)} mobile storage strings, complete in all 20 languages, no placeholder drift')
