import json
import unittest
from pathlib import Path
from opencommander.location_preferences import load_preferences, configured_locations, smb_location, smb_mount


class LocationPreferencesTests(unittest.TestCase):
    def test_invalid_configuration(self):
        for value in ['invalid', '{}', 'null']:
            self.assertEqual(load_preferences(value), [])

    def test_rename_hide_and_custom_shortcut(self):
        preferences = load_preferences(json.dumps([
            dict(path='/home/test', name='Home renamed', enabled=True),
            dict(path='/mnt/drive', name='Drive', enabled=False),
            dict(path='/offline/folder', name='My shortcut', enabled=True, custom=True)]))
        self.assertEqual(configured_locations([('Home', '/home/test'), ('Drive', '/mnt/drive')], preferences),
                         [('Home renamed', str(Path('/home/test'))), ('My shortcut', str(Path('/offline/folder')))])

    def test_roundtrip_and_deduplication(self):
        preferences = load_preferences(json.dumps([dict(path='/a', name='A', custom=True),
            dict(path='/a/', name='Duplicate'), dict(path='relative', name='Unsafe')]))
        self.assertEqual(len(preferences), 1)
        self.assertEqual(load_preferences(json.dumps(preferences)), preferences)

    def test_smb_shortcuts_are_canonical_and_credential_free(self):
        rows = [
            dict(path='smb://NAS.local:445/Public//%C3%9Cbung%2001/', name='Practice'),
            dict(path='SMB://nas.local/public/Übung 01', name='Duplicate'),
            dict(path='smb://user:password@nas.local/share', name='Invalid'),
            dict(path='smb://user@nas.local/share', name='Invalid'),
            dict(path='smb://nas.local/share/%2e%2e', name='Invalid'),
            dict(path='smb://nas.local/share/one%2Ftwo', name='Invalid'),
            dict(path='smb://nas.local/share/bad%', name='Invalid'),
        ]
        saved = load_preferences(json.dumps(rows))
        expected = 'smb://nas.local/Public/%C3%9Cbung%2001'
        self.assertEqual(configured_locations([], saved), [('Practice', expected)])
        self.assertEqual(load_preferences(json.dumps(saved)), saved)
        self.assertEqual(smb_location('2001:db8::1'), 'smb://[2001:db8::1]')
        self.assertEqual(smb_location('NAS.local:1445'), 'smb://nas.local:1445')

    def test_smb_mount_matching_requires_a_unique_share_and_never_resolves_subfolder(self):
        saved = dict(path='smb://nas.local/Public')
        mount = dict(id='smb://user@NAS.local:445/public/', mounted=True, path='/mnt/shared')
        another = dict(mount, path='/mnt/elsewhere')
        wrong_port = dict(mount, id='smb://nas.local:1445/public')
        self.assertEqual(smb_mount(saved, [mount, wrong_port], root_only=True), mount)
        self.assertIsNone(smb_mount(saved, [mount, another]))
        subfolder = dict(path='smb://nas.local/Public/Subfolder')
        self.assertIsNone(smb_mount(subfolder, [mount], root_only=True))
        self.assertEqual(smb_mount(subfolder, [mount]), mount)

    def test_saved_smb_account_pins_mount_and_credential_is_ignored(self):
        [saved] = load_preferences(json.dumps([
            dict(path='smb://NAS.local/Public', name='Personal share',
                 smb_account=dict(username='alice', domain='WORKGROUP', password='never persist this'))
        ]))
        self.assertEqual(saved['smb_account'], dict(username='alice', domain='WORKGROUP'))
        alice = dict(id='smb://WORKGROUP;alice@nas.local/Public', mounted=True, path='/mnt/a')
        bob = dict(id='smb://WORKGROUP;bob@nas.local/Public', mounted=True, path='/mnt/b')
        self.assertEqual(smb_mount(saved, [alice, bob]), alice)
        self.assertIsNone(smb_mount(saved, [bob]))


if __name__ == '__main__':
    unittest.main()
