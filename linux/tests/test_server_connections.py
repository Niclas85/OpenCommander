import configparser
import os
from pathlib import Path
import subprocess
from types import SimpleNamespace

import pytest
from opencommander import server_connections as server
from opencommander.online_ui import private_config, ssh_fingerprints, save_hostkeys


def test_settings_validate_and_disable_remote_shell(tmp_path):
    section, profile = server.settings('sftp', 'nas.example.org', 22, 'alice', 'password')
    assert Path(section['known_hosts_file']).parts[-2:] == ('.ssh', 'known_hosts')
    assert section['shell_type'] == 'none'
    assert profile['secret_required']
    section, _ = server.settings('ftps', 'nas.example.org', 21, 'alice', 'password')
    assert section['explicit_tls'] == 'true'
    assert section['no_check_certificate'] == 'false'
    for host in ('-invalid-host', 'ftp://server', 'sftp://user@server', 'sftp://server?option=one', 'server\noption'):
        with pytest.raises(ValueError):
            server.settings('sftp', host, 22, 'alice', 'password')
    with pytest.raises(ValueError):
        server.settings('ftp', 'server', 21, 'alice', 'agent')
    section, profile = server.settings('sftp', 'sftp://[2001:db8::1]:2222/Gr%C3%BC%C3%9Fe', 22, 'alice', 'password')
    assert section['host'] == '2001:db8::1' and section['port'] == '2222'
    assert profile['remote_directory'] == '/Grüße'


@pytest.mark.parametrize(('address', 'message'), [
    ('ftp://server.invalid/share', 'Select the matching protocol'),
    ('sftp://server.invalid:abc', 'Enter a port between 1 and 65535'),
    ('sftp://server.invalid:65536', 'Enter a port between 1 and 65535'),
    ('sftp://server.invalid:', 'Enter a port between 1 and 65535'),
    ('sftp://[2001:db8::1', 'Invalid server address'),
    ('sftp://user:qa-secret@server.invalid/share', 'without credentials or query parameters'),
])
def test_server_address_reports_the_actual_input_error(address, message):
    with pytest.raises(ValueError, match=message) as error:
        server.settings('sftp', address, 22, 'alice', 'password')
    assert 'qa-secret' not in str(error.value)


def test_reconfigure_removes_old_secrets_without_affecting_cloud(tmp_path):
    path = private_config(tmp_path)
    path.write_text('[oc_server]\ntype = sftp\npass = old-secret\nkey_file_pass = old-passphrase\n[oc_cloud]\ntype = drive\ntoken = fixture\n')
    section, _ = server.settings('sftp', 'server', 22, 'alice', 'agent')
    server.write_config(path, 'oc_server', section)
    parser = configparser.ConfigParser()
    parser.read(path)
    assert 'pass' not in parser['oc_server']
    assert 'key_file_pass' not in parser['oc_server']
    assert parser['oc_cloud']['token'] == 'fixture'
    from desktop_test_support import assert_private_file
    assert_private_file(path)


def test_secret_is_only_in_stdin_and_child_environment(tmp_path, monkeypatch):
    calls = []
    def run(command, **kwargs):
        calls.append((command, kwargs))
        return SimpleNamespace(returncode=0, stdout='obscured-value\n')
    monkeypatch.setattr(server.subprocess, 'run', run)
    monkeypatch.setattr(server.rclone_runtime, 'binary', lambda: '/fixture/rclone')
    main = SimpleNamespace(state_dir=tmp_path, server_secrets={'oc_test': ' a private password '})
    env = server.credential_environment(main, dict(id='oc_test', server_login=True, auth_mode='password'))
    assert calls[0][0] == ['/fixture/rclone', 'obscure', '-']
    assert calls[0][1]['input'] == ' a private password \n'
    assert env['RCLONE_CONFIG_OC_TEST_PASS'] == 'obscured-value'
    assert ' a private password ' not in str(calls[0][0])
    assert 'RCLONE_CONFIG_OC_TEST_PASS' not in os.environ


def test_key_permissions_and_encrypted_openssh_agent(tmp_path):
    key = tmp_path / 'key'
    subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', 'fixture-only', '-f', str(key)], check=True)
    section, profile = server.settings('sftp', 'localhost', 22, 'alice', 'key', str(key))
    assert profile['agent_key'] and profile['secret_required']
    assert section['key_use_agent'] == 'true'
    assert section['key_file'] == str(key)
    key.chmod(0o644)
    if os.name != 'nt':
        with pytest.raises(ValueError, match='600'):
            server.settings('sftp', 'localhost', 22, 'alice', 'key', str(key))
    with pytest.raises(ValueError, match='Privaten'):
        (tmp_path / 'key.pub').chmod(0o600)
        server.settings('sftp', 'localhost', 22, 'alice', 'key', str(key) + '.pub')


def test_trust_unknown_known_and_changed(tmp_path):
    target = tmp_path / 'known_hosts'
    a = b'example.org ssh-ed25519 AAAA\n'
    assert server.hostkey_status(target, a) == 'unknown'
    # Real public keys are required by ssh-keygen -F.
    key = tmp_path / 'key'
    subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(key)], check=True)
    parts = (tmp_path / 'key.pub').read_text().split()
    original = ('example.org ' + ' '.join(parts[:2]) + '\n').encode()
    save_hostkeys(target, original)
    assert server.hostkey_status(target, original) == 'known'
    with pytest.raises(RuntimeError, match='geändert'):
        server.hostkey_status(target, a)


def test_known_host_check_reports_missing_openssh(tmp_path, monkeypatch):
    target = tmp_path / 'known_hosts'
    incoming = b'example.invalid ssh-ed25519 fixture-key\n'
    target.write_bytes(incoming)

    def unavailable(*args, **kwargs):
        raise FileNotFoundError('fixture ssh-keygen unavailable')

    monkeypatch.setattr(server.subprocess, 'run', unavailable)
    with pytest.raises(RuntimeError, match='Install the OpenSSH client'):
        server.hostkey_status(target, incoming)
    assert target.read_bytes() == incoming


@pytest.mark.skipif(os.name == 'nt', reason='Linux Secret Service subprocess; Windows uses Credential Manager')
def test_keyring_payload_not_in_command(tmp_path, monkeypatch):
    calls = []
    def run(command, **kwargs):
        calls.append((command, kwargs))
        return SimpleNamespace(returncode=0, stdout='{"result": true}')
    monkeypatch.setattr(server.subprocess, 'run', run)
    assert server.keyring(tmp_path, 'oc_fixture', 'store', 'private-secret') is True
    assert 'private-secret' not in str(calls[0][0])
    assert 'private-secret' in calls[0][1]['input']
    assert calls[0][1]['timeout'] == 60


def test_real_local_sftp_password_key_and_encrypted_key(tmp_path):
    import socket
    import time
    from opencommander import rclone_runtime
    binary = rclone_runtime.binary()
    if not binary:
        pytest.skip('rclone unavailable')
    root = tmp_path / 'files'
    root.mkdir()
    (root / 'fixture.txt').write_text('fixture')
    hostkey = tmp_path / 'hostkey'
    key = tmp_path / 'clientkey'
    encrypted = tmp_path / 'encryptedkey'
    for path, password in ((hostkey, ''), (key, ''), (encrypted, 'fixture-passphrase')):
        subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', password, '-f', str(path)], check=True)
    authorized = tmp_path / 'authorized_keys'
    authorized.write_bytes(key.with_suffix('.pub').read_bytes() + encrypted.with_suffix('.pub').read_bytes())
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    env = dict(server.host_environment(), RCLONE_PASS='fixture-password')
    process = subprocess.Popen([binary, 'serve', 'sftp', str(root), '--addr', f'127.0.0.1:{port}',
                                '--key', str(hostkey), '--authorized-keys', str(authorized), '--user', 'fixture',
                                '--config', str(tmp_path / 'empty.conf')], env=env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    agent_pid = None
    try:
        until = time.monotonic() + 5
        while True:
            try:
                with socket.create_connection(('127.0.0.1', port), timeout=.1):
                    break
            except OSError:
                if time.monotonic() > until:
                    raise AssertionError('Fixture SFTP server did not start')
                time.sleep(.05)
        _, keys = ssh_fingerprints('127.0.0.1', port)
        known = tmp_path / 'known_hosts'
        save_hostkeys(known, keys)
        assert server.hostkey_status(known, keys) == 'known'
        config = private_config(tmp_path / 'state')
        main = SimpleNamespace(state_dir=tmp_path / 'state', server_secrets={})
        for mode, path, secret in (('password', '', 'fixture-password'), ('key', str(key), ''),
                                   ('key', str(encrypted), 'fixture-passphrase')):
            section, extra = server.settings('sftp', '127.0.0.1', port, 'fixture', mode, path)
            section['known_hosts_file'] = str(known)
            profile = dict(id='oc_test', **extra)
            server.write_config(config, profile['id'], section)
            main.server_secrets[profile['id']] = secret
            if extra['agent_key'] and os.name != 'nt':
                agent = subprocess.run(['ssh-agent', '-s'], capture_output=True, text=True, check=True)
                import re
                agent_pid = int(re.search(r'SSH_AGENT_PID=(\d+)', agent.stdout).group(1))
                sock = re.search(r'SSH_AUTH_SOCK=([^;]+)', agent.stdout).group(1)
                previous_sock = os.environ.get('SSH_AUTH_SOCK')
                os.environ['SSH_AUTH_SOCK'] = sock
            try:
                connection_env = server.credential_environment(main, profile)
                result = subprocess.run([binary, '--config', str(config), 'lsf', 'oc_test:'],
                                        capture_output=True, text=True, env=connection_env, timeout=15)
                assert result.returncode == 0, 'Local SFTP authentication failed'
                assert result.stdout.strip() == 'fixture.txt'
                assert secret not in config.read_text() if secret else True
                denied = dict(connection_env, RCLONE_CONFIG_OC_TEST_KNOWN_HOSTS_FILE=str(tmp_path / 'missing_hosts'))
                refused = subprocess.run([binary, '--config', str(config), 'lsf', 'oc_test:'],
                                         capture_output=True, env=denied, timeout=15)
                assert refused.returncode != 0
            finally:
                if extra['agent_key'] and os.name != 'nt':
                    if previous_sock is None:
                        os.environ.pop('SSH_AUTH_SOCK', None)
                    else:
                        os.environ['SSH_AUTH_SOCK'] = previous_sock
        assert sorted(p.name for p in root.iterdir()) == ['fixture.txt']
    finally:
        process.terminate()
        process.wait(timeout=5)
        if agent_pid:
            import signal
            os.kill(agent_pid, signal.SIGTERM)


@pytest.mark.parametrize('url', [
    'http://example.com/', 'https://user:password@example.com/', 'https://example.com/?',
    'https://example.com/#', 'https://example.com:0/', 'https://example.com:/',
    'https://example.com:65536/', 'https://example.com/with space', 'https://example.com\\\\path',
])
def test_webdav_rejects_insecure_or_invalid_addresses(url):
    with pytest.raises(ValueError, match='valid WebDAV HTTPS address'):
        server.webdav_address(url)


def test_webdav_duplicate_compares_collection_and_account_without_changing_url(tmp_path):
    config = tmp_path / 'rclone.conf'
    fields = dict(type='webdav', url='https://EXAMPLE.com:443/dav/Team/', user='qa')
    server.write_config(config, 'oc_saved', fields)
    profile = dict(id='oc_saved', kind='webdav')
    query = dict(fields, url='https://example.com/dav/Team')
    assert server.duplicate_webdav_profile(config, [profile], 'oc_new', query) == profile
    assert server.duplicate_webdav_profile(config, [profile], 'oc_saved', query) is None
    for different in (dict(query, user='another'), dict(query, url='https://example.com/dav/team'),
                      dict(query, url='https://example.com:8443/dav/Team')):
        assert server.duplicate_webdav_profile(config, [profile], 'oc_new', different) is None
    assert server.read_config(config)['oc_saved']['url'] == fields['url']


def test_webdav_sign_in_uses_tls_and_does_not_store_credentials(tmp_path, monkeypatch):
    section, detail = server.settings('webdav', 'https://[2001:db8::1]:8443/dav', '', 'qa@example.test', 'password')
    profile = dict(id='oc_fixture', kind='webdav', **detail)
    assert section['url'] == 'https://[2001:db8::1]:8443/dav'
    assert section['auth_redirect'] == 'false' and detail['secret_required']
    assert 'pass' not in section
    monkeypatch.setenv('RCLONE_NO_CHECK_CERTIFICATE', 'true')
    monkeypatch.setenv('RCLONE_WEBDAV_AUTH_REDIRECT', 'true')
    monkeypatch.setenv('RCLONE_CONFIG_OC_FIXTURE_URL', 'http://incorrect.test')
    monkeypatch.setattr(server.rclone_runtime, 'ensure_cloud_backend', lambda cancel: 'rclone')
    monkeypatch.setattr(server.rclone_runtime, 'binary', lambda: 'rclone')
    calls = []

    def launch(command, **kwargs):
        calls.append((command, kwargs))
        if command[1] == 'obscure':
            return SimpleNamespace(returncode=0, stdout='obscured-only\n')
        return SimpleNamespace(returncode=1, stderr=b'401 Unauthorized and secret fixture')

    monkeypatch.setattr(server.subprocess, 'run', launch)
    import threading
    with pytest.raises(RuntimeError, match='WebDAV sign-in rejected') as result:
        server.verify_webdav(tmp_path, profile, section, 'secret fixture', threading.Event())
    assert 'secret fixture' not in str(result.value)
    command, args = calls[-1]
    assert 'secret fixture' not in str(command) and '--dirs-only' in command
    assert command[2] == ('NUL' if os.name == 'nt' else os.devnull)
    assert args['env']['RCLONE_NO_CHECK_CERTIFICATE'] == 'false'
    assert 'RCLONE_WEBDAV_AUTH_REDIRECT' not in args['env']
    assert args['env']['RCLONE_CONFIG_OC_FIXTURE_AUTH_REDIRECT'] == 'false'
    assert args['env']['RCLONE_CONFIG_OC_FIXTURE_URL'] == section['url']
    assert args['env']['RCLONE_CONFIG_OC_FIXTURE_PASS'] == 'obscured-only'
    for forbidden in ('pass', 'headers', 'bearer_token_command'):
        with pytest.raises(ValueError, match='Invalid WebDAV configuration'):
            server.check_webdav_section(dict(section, **{forbidden: 'unexpected'}), profile)


@pytest.mark.parametrize(('user', 'password'), [('', 'secret'), ('qa', ''), ('qa', 'a\nb'), ('qa', 'ü' * 128)])
def test_webdav_credentials_require_pair_and_limit_encoded_length(user, password):
    with pytest.raises(ValueError, match='WebDAV username and password'):
        server.check_webdav_credentials(user, password)
    server.check_webdav_credentials('', '')
    server.check_webdav_credentials('qa', 'ü' * 127)
@pytest.mark.skipif(os.name != 'nt', reason='Validates Windows WinFsp FTP mount identity')
@pytest.mark.parametrize('flag', [
    ('--ftp-idle-timeout', '8s'),
    ('--ftp-idle-timeout=8s',),
])
def test_ftp_mount_identity_ignores_pool_timeout_but_rejects_endpoint_overrides(tmp_path, monkeypatch, flag):
    from opencommander import provider_mounts, windows_mounts

    root = tmp_path / 'mount'
    config = tmp_path / 'rclone.conf'
    config.write_text('[oc_fixture]\ntype=ftp\nhost=localhost\nport=2121\nuser=fixture\n', encoding='utf-8')
    args = ['rclone', '--config', str(config), 'mount', 'oc_fixture:', str(root)]
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda _: (root, 'fixture'))
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [(None, args, 'oc_fixture:', root)])
    original = windows_mounts.ftp_mount_identity(root)
    assert original
    args.extend(flag)
    assert windows_mounts.ftp_mount_identity(root) == original
    args.extend(['--ftp-host', 'alternate.example'])
    assert windows_mounts.ftp_mount_identity(root) is None
