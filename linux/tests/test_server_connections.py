import configparser
import os
from pathlib import Path
import subprocess
from types import SimpleNamespace

import pytest
from opencommander import server_connections as server
from opencommander.online_ui import private_config, ssh_fingerprints, save_hostkeys


@pytest.mark.parametrize('url', ['http://example.org/dav', 'https://user@example.org/dav',
                                'https://example.org/dav?token=bad', 'sftp://example.org/dav'])
def test_managed_webdav_requires_an_authenticated_url_without_url_credentials(url):
    with pytest.raises(ValueError, match='HTTPS'):
        server.webdav_settings(url, 'fixture', 'password')


def test_managed_webdav_preflight_isolated_and_does_not_echo_authentication(monkeypatch):
    import threading

    section, options = server.webdav_settings('https://NAS.example.org:443/team', 'fixture', 'password')
    assert section == dict(type='webdav', url='https://nas.example.org/team/', auth_redirect='false',
                           user='fixture', vendor='other')
    profile = dict(id='oc_fixture', **options)
    calls = []
    monkeypatch.setenv('RCLONE_NO_CHECK_CERTIFICATE', 'true')
    monkeypatch.setenv('RCLONE_WEBDAV_AUTH_REDIRECT', 'true')

    def subprocess_run(argv, **kwargs):
        calls.append((argv, kwargs))
        if argv[1:] == ['obscure', '-']:
            return SimpleNamespace(returncode=0, stdout='obscured-fixture')
        return SimpleNamespace(returncode=1, stderr='401 Unauthorized secret-fixture')

    monkeypatch.setattr(server.subprocess, 'run', subprocess_run)
    with pytest.raises(server.WebDAVAuthenticationError, match='WebDAV access denied') as issue:
        server.check_webdav('rclone-fixture', profile, section, 'secret-fixture', threading.Event())
    assert 'secret-fixture' not in str(issue.value)
    arguments, request = calls[1]
    assert 'secret-fixture' not in str(arguments)
    assert '--no-check-certificate=false' in arguments and '--webdav-auth-redirect=false' in arguments
    assert 'RCLONE_NO_CHECK_CERTIFICATE' not in request['env']
    assert 'RCLONE_WEBDAV_AUTH_REDIRECT' not in request['env']
    assert request['env']['RCLONE_CONFIG_OC_FIXTURE_PASS'] == 'obscured-fixture'
    assert calls[0][1]['input'] == 'secret-fixture\n'


def test_webdav_custom_ca_requires_https_even_on_loopback(tmp_path):
    with pytest.raises(ValueError, match='custom WebDAV CA requires HTTPS'):
        server.webdav_settings('http://127.0.0.1/dav', 'fixture', 'password', str(tmp_path / 'CA.pem'))


def test_settings_validate_and_disable_remote_shell(tmp_path):
    section, profile = server.settings('sftp', 'nas.example.org', 22, 'alice', 'password')
    assert Path(section['known_hosts_file']).parts[-2:] == ('.ssh', 'known_hosts')
    assert section['shell_type'] == 'none'
    assert profile['secret_required']
    section, _ = server.settings('ftps', 'nas.example.org', 21, 'alice', 'password')
    assert section['explicit_tls'] == 'true'
    assert section['no_check_certificate'] == 'false'
    for host in ('-oProxyCommand=evil', 'sftp://server', 'server/path', 'server\noption'):
        with pytest.raises(ValueError):
            server.settings('sftp', host, 22, 'alice', 'password')
    with pytest.raises(ValueError):
        server.settings('ftp', 'server', 21, 'alice', 'agent')
    section, _ = server.settings('sftp', '::1', 22, 'alice', 'password')
    assert section['host'] == '::1'


def test_ftps_preflight_forwards_the_pinned_ca_and_refuses_environment_overrides(tmp_path, monkeypatch):
    import threading

    certificate = tmp_path / 'Test CA.pem'
    monkeypatch.setattr(server, 'trusted_ca', lambda path: (str(certificate), 'a' * 64))
    section, extra = server.settings('ftps', 'nas.example.org', 21, 'alice', 'password', directory='/Files',
                                     ca_certificate=str(certificate))
    profile = dict(id='oc_fixture', kind='ftps', **extra)
    monkeypatch.setenv('RCLONE_NO_CHECK_CERTIFICATE', 'true')
    monkeypatch.setenv('RCLONE_CONFIG_OC_FIXTURE_HOST', 'other.example.org')
    calls = []

    def run(argv, **request):
        calls.append((argv, request))
        if argv[1:] == ['obscure', '-']:
            return SimpleNamespace(returncode=0, stdout='obscured-fixture')
        return SimpleNamespace(returncode=1, stderr='530 Login incorrect fixture-password')

    monkeypatch.setattr(server.subprocess, 'run', run)
    with pytest.raises(RuntimeError, match='FTPS sign-in rejected') as failure:
        server.check_ftps('rclone-fixture', profile, section, 'fixture-password', threading.Event())
    assert 'fixture-password' not in str(failure.value)
    [(obscure, secret), (listing, request)] = calls
    assert obscure == ['rclone-fixture', 'obscure', '-'] and secret['input'] == 'fixture-password\n'
    assert '--ca-cert' in listing and listing[listing.index('--ca-cert') + 1] == str(certificate)
    assert all(flag in listing for flag in server.FTPS_TLS_FLAGS)
    assert listing[-1] == 'oc_fixture:/Files' and 'fixture-password' not in listing
    assert request['env']['RCLONE_CONFIG_OC_FIXTURE_HOST'] == 'nas.example.org'
    assert request['env']['RCLONE_CONFIG_OC_FIXTURE_PASS'] == 'obscured-fixture'
    assert 'RCLONE_NO_CHECK_CERTIFICATE' not in request['env']
    assert set(section) == {'type', 'host', 'port', 'user', 'explicit_tls', 'tls', 'no_check_certificate'}

    monkeypatch.setattr(server, 'trusted_ca', lambda path: (str(certificate), 'b' * 64))
    with pytest.raises(RuntimeError, match='FTPS CA certificate is missing or changed'):
        server.ftps_flags(profile, section)
    with pytest.raises(RuntimeError, match='FTPS requires verified TLS'):
        server.ftps_flags(profile, dict(section, **{'override.no_check_certificate': 'true'}))
    assert len(calls) == 2


def test_ftps_rejects_a_file_without_a_pem_certificate(tmp_path):
    path = tmp_path / 'Not a certificate.pem'
    path.write_text('Only test text.')
    with pytest.raises(ValueError, match='readable PEM'):
        server.settings('ftps', 'nas.example.org', 21, 'alice', 'password', ca_certificate=str(path))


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


@pytest.mark.parametrize(('exit_code', 'response', 'notice'), [
    (0, b'synthetic fingerprint and key comment', None),
    (1, b'The agent has no identities.\n', 'A key may have expired'),
    (2, b'Could not connect to the agent', 'Could not reach the SSH agent'),
])
def test_sftp_agent_requires_a_loaded_key(tmp_path, monkeypatch, exit_code, response, notice):
    if os.name == 'nt':
        pytest.skip('OpenSSH agent check is used on Linux')
    monkeypatch.setenv('SSH_AUTH_SOCK', '/tmp/qa-agent.sock')

    def list_keys(command, **options):
        assert command == ['ssh-add', '-l']
        assert options['timeout'] == 5
        assert options['env']['SSH_AUTH_SOCK'] == '/tmp/qa-agent.sock'
        return SimpleNamespace(returncode=exit_code, stdout=response, stderr=b'')

    monkeypatch.setattr(server.subprocess, 'run', list_keys)
    main = SimpleNamespace(state_dir=tmp_path, server_secrets={})
    profile = dict(id='oc_test', kind='sftp', server_login=True, auth_mode='agent')
    if notice is None:
        assert server.credential_environment(main, profile)['SSH_AUTH_SOCK'] == '/tmp/qa-agent.sock'
    else:
        with pytest.raises(RuntimeError, match=notice) as error:
            server.credential_environment(main, profile)
        assert response.decode().strip() not in str(error.value)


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


def test_explicit_ftps_rejects_untrusted_server_and_invalid_login(tmp_path):
    """Exercise the real client against a disposable TLS endpoint, without a mount."""
    import shutil
    import socketserver
    import ssl
    import threading
    from opencommander import rclone_runtime

    binary = rclone_runtime.binary()
    if not binary or not shutil.which('openssl'):
        pytest.skip('FTPS integration requires rclone and openssl')

    def certificate(name):
        cert, key = tmp_path / (name + '.pem'), tmp_path / (name + '.key')
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                        '-subj', '/CN=fixture.test', '-addext', 'subjectAltName=IP:127.0.0.1',
                        '-days', '1', '-keyout', key, '-out', cert],
                       capture_output=True, check=True, timeout=10)
        return cert, key

    cert, key = certificate('server')
    other, _ = certificate('other')
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    sessions = []

    class RejectLogin(socketserver.BaseRequestHandler):
        def handle(self):
            self.request.settimeout(4)
            sessions.append('connected')
            self.request.sendall(b'220 Local QA server\r\n')
            with self.request.makefile('rb') as source:
                if source.readline(128).strip() != b'AUTH TLS':
                    return
            self.request.sendall(b'234 Begin TLS\r\n')
            try:
                channel = context.wrap_socket(self.request, server_side=True)
            except ssl.SSLError:
                return
            with channel, channel.makefile('rb') as source:
                sessions.append('tls')
                for line in source:
                    command = line.split(maxsplit=1)[0]
                    if command == b'USER':
                        channel.sendall(b'331 Password required\r\n')
                    elif command == b'PASS':
                        sessions.append('rejected')
                        channel.sendall(b'530 Login incorrect\r\n')
                        return
                    else:
                        channel.sendall(b'200 OK\r\n')

    with socketserver.TCPServer(('127.0.0.1', 0), RejectLogin) as endpoint:
        worker = threading.Thread(target=endpoint.serve_forever, daemon=True)
        worker.start()

        def check(host, ca, message):
            section, options = server.settings('ftps', host, endpoint.server_address[1], 'fixture',
                                               'password', ca_certificate=str(ca))
            profile = dict(id='oc_ftpstest', kind='ftps', **options)
            with pytest.raises(RuntimeError, match=message):
                server.check_ftps(binary, profile, section, 'fixture-only', threading.Event())
            return profile, section

        try:
            check('127.0.0.1', other, 'Could not verify the FTPS certificate')
            assert sessions and 'tls' not in sessions
            sessions.clear()
            check('localhost', cert, 'Could not verify the FTPS certificate')
            assert sessions and 'tls' not in sessions
            sessions.clear()
            profile, section = check('127.0.0.1', cert, 'FTPS sign-in rejected')
            assert 'rejected' in sessions
            sessions.clear()
            cert.write_bytes(other.read_bytes())
            with pytest.raises(RuntimeError, match='FTPS CA certificate is missing or changed'):
                server.check_ftps(binary, profile, section, 'fixture-only', threading.Event())
            assert not sessions
        finally:
            endpoint.shutdown()
            worker.join(timeout=5)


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


@pytest.mark.skipif(os.name == 'nt', reason='GNOME keyring')
def test_desktop_webdav_uses_exact_origin_and_realm(tmp_path, monkeypatch):
    import http.client

    section, options = server.webdav_settings('https://ewebdav.pcloud.com/QA/', 'qa', 'password')
    profile = dict(options, id='oc_fixture', kind='webdav', desktop_webdav=True, remember_secret=True)
    server.write_config(private_config(tmp_path), profile['id'], section)
    calls = []

    class Challenge:
        status = 401

        def __init__(self, host, port, timeout):
            assert (host, port) == ('ewebdav.pcloud.com', 443)

        def request(self, method, path):
            assert (method, path) == ('HEAD', '/QA/')

        def getresponse(self):
            return self

        def getheader(self, key, default):
            assert key == 'WWW-Authenticate'
            return 'Basic realm="test realm"'

        def close(self):
            pass

    def lookup(state, identifier, action, *, network):
        assert action == 'desktop_webdav' and state == tmp_path and identifier == profile['id']
        assert network == dict(server='ewebdav.pcloud.com', protocol='http', port='443',
                               authtype='basic', object='test realm', user='qa')
        calls.append(action)
        return 'synthetic'

    monkeypatch.setattr(http.client, 'HTTPSConnection', Challenge)
    monkeypatch.setattr(server, 'keyring', lookup)
    main = SimpleNamespace(state_dir=tmp_path)
    assert server.server_secret(main, profile) == 'synthetic'
    Challenge.status = 302
    with pytest.raises(server.WebDAVAuthenticationError):
        server.server_secret(main, profile)
    assert calls == ['desktop_webdav']
    for overrides in (dict(webdav_url='https://example.org/'), dict(tls_ca_path='other'),
                      dict(auth_mode='token'), dict(webdav_url='https://ewebdav.pcloud.com:8443/QA/')):
        assert not server.desktop_webdav_supported(dict(profile, **overrides))
