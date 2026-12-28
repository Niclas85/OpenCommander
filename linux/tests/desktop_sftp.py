"""Exercise a loopback SFTP connection in the packaged application on X11."""

import argparse
import hashlib
import json
import os
from contextlib import ExitStack
from pathlib import Path
import subprocess
import tempfile
import traceback

def transfer_diagnostics(jobs, secret):
    rows = [{key: job[key] for key in ('id', 'status', 'sources', 'directory', 'error') if key in job}
            for job in jobs]
    for row in rows:
        error = row.get('error')
        if isinstance(error, str):
            row['error'] = error.replace(secret, '[redacted]')
    return rows


def disconnect_mounts(root):
    from desktop_drag import command

    for mount in (root / 'profile-online-mounts').glob('oc_*'):
        if mount.is_mount():
            command('fusermount3', '-u', str(mount))


def exercise(program, fixture, output, report):
    import pyatspi
    from desktop_acceptance import click, control, expect_path, key, manifest, matching, saved_transfers, visible_file
    from desktop_drag import command, place, start, until, window

    assert os.geteuid() != 0
    remote = fixture / 'sftp-root/data'
    port = int((fixture / 'port').read_text())
    fingerprint = (fixture / 'fingerprint').read_text().strip()
    secret = (fixture / 'password').read_text().strip()
    assert secret and fingerprint.startswith('SHA256:')
    with tempfile.TemporaryDirectory(prefix='OpenCommander SFTP X11 ') as directory, ExitStack() as stack:
        root = Path(directory)
        stack.callback(disconnect_mounts, root)
        profile, source, target = (root / name for name in ('profile', 'Local files', 'Right pane'))
        for path in (profile, source, target):
            path.mkdir()
        settings = profile / 'settings.ini'
        settings.write_text('[General]\ndefault_manager_prompted=true\nlanguage=en\n', encoding='utf-8')
        upload, download = 'Upload test.txt', 'Download test.txt'
        (source / upload).write_bytes(b'OpenCommander SFTP upload fixture\n')
        (target / 'Activate this pane.txt').touch()
        local_before, remote_before = manifest(source), manifest(remote)
        assert set(remote_before) == {download}
        report.update(local_before=local_before, remote_before=remote_before)

        env = dict(os.environ, QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1', LANG='C.UTF-8')
        start(stack, ['openbox'], env, output / 'openbox.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        start(stack, [program, '--state-dir', profile, '--left', source, '--right', target],
              env, output / 'opencommander.log')
        identifier = until('OpenCommander window', lambda: window(r'^OpenCommander'))
        place(identifier, 8, 34, 1420, 842)
        command('xdotool', 'windowactivate', '--sync', identifier)
        expect_path(source)
        expect_path(target, 'right')

        click(visible_file('Activate this pane.txt', 'right')[1])
        key('ctrl+k')
        click(control('Server address')[1])
        key('ctrl+a')
        command('xdotool', 'type', '--clearmodifiers', f'sftp://ocqa-sftp@127.0.0.1:{port}/data')
        key('Return')
        control('Connect and open', role=pyatspi.ROLE_PUSH_BUTTON)
        # The populated server form focuses the password field for URLs with a user.
        # Feed the synthetic password via stdin to keep it out of argv and diagnostics.
        subprocess.run(['xdotool', 'type', '--clearmodifiers', '--file', '-'], input=secret,
                       text=True, check=True, timeout=8)
        # This disposable account has no Secret Service. Select session-only
        # explicitly now that ordinary Linux logins default to persistence.
        remember = 'Save password/passphrase in Linux keyring'
        toggle, area = control(remember, role=pyatspi.ROLE_CHECK_BOX)
        if toggle.getState().contains(pyatspi.STATE_CHECKED):
            click(area)
        until('session-only SFTP', lambda: not control(remember)[0].getState().contains(pyatspi.STATE_CHECKED))
        click(control('Connect and open', role=pyatspi.ROLE_PUSH_BUTTON)[1])
        dialog = until('SSH identity prompt', lambda: window(r'^SSH – Serveridentität$'), timeout=25)
        control(fingerprint, contains=True)
        identity = output / 'SERVER-01-host-identity.png'
        command('import', '-window', dialog, str(identity))
        click(control('Yes', role=pyatspi.ROLE_PUSH_BUTTON)[1])
        until('SFTP folder opens in the chosen pane', lambda:
              bool(matching(download, side='right', role=pyatspi.ROLE_TABLE_CELL)), timeout=30)
        trusted_hosts = (Path.home() / '.ssh/known_hosts').read_text().splitlines()
        assert any(line.startswith(f'[127.0.0.1]:{port} ') for line in trusted_hosts)
        mount, = (root / 'profile-online-mounts').glob('oc_*')
        assert mount.is_mount()
        config = profile / 'online/rclone.conf'
        assert (config.stat().st_mode & 0o777) == 0o600
        config_bytes = config.read_bytes()
        assert secret.encode() not in config_bytes + settings.read_bytes()
        assert b'pass =' not in config_bytes and b'key_file_pass =' not in config_bytes
        report.update(fingerprint=fingerprint, start_folder='/data', credential_persisted=False,
                      identity_screenshot_sha256=hashlib.sha256(identity.read_bytes()).hexdigest())

        def copied(name, from_dir, to_dir, side):
            existing = {job['id'] for job in saved_transfers(profile, finished=True)}
            click(visible_file(name, side)[1])
            key('F5')

            def completed():
                active = saved_transfers(profile)
                finished = [job for job in saved_transfers(profile, finished=True) if job['id'] not in existing]
                report['transfer_diagnostics'] = transfer_diagnostics(active + finished, secret)
                failed = next((row for row in report['transfer_diagnostics']
                               if row['status'] in ('blocked', 'cancelled')), None)
                if failed:
                    raise AssertionError(f'SFTP transfer stopped: {failed}')
                return next((job['id'] for job in finished if job['status'] == 'complete'
                             and job['sources'] == [str(from_dir / name)] and job['directory'] == str(to_dir)), None)

            try:
                return until(f'{name} completes in the transfer queue', completed, timeout=30)
            except AssertionError:
                capture = output / 'SERVER-01-transfer-error.png'
                command('import', '-window', identifier, str(capture))
                report.update(local_at_error=manifest(source), remote_at_error=manifest(remote),
                              error_screenshot_sha256=hashlib.sha256(capture.read_bytes()).hexdigest())
                raise

        report['upload_job'] = copied(upload, source, mount, 'left')
        assert manifest(remote) == {**remote_before, **local_before}
        assert manifest(source) == local_before
        report['download_job'] = copied(download, mount, source, 'right')
        visible_file(download, 'left')
        after = {**local_before, **remote_before}
        assert manifest(source) == manifest(remote) == after
        capture = output / 'SERVER-01-transfers.png'
        command('import', '-window', identifier, str(capture))
        report.update(local_after=manifest(source), remote_after=manifest(remote),
                      transfers_screenshot_sha256=hashlib.sha256(capture.read_bytes()).hexdigest())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('program', type=Path)
    parser.add_argument('fixture', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    program, fixture, output = (path.resolve() for path in (args.program, args.fixture, args.output))
    revision = json.loads(program.with_name('SOURCE-REVISION.json').read_text(encoding='utf-8'))
    report = {'case': 'SERVER-01', 'commit': revision['commit'], 'result': 'failed',
              'package_sha256': (fixture / 'package-sha256').read_text().strip()}
    output.mkdir(parents=True, exist_ok=True)
    try:
        exercise(program, fixture, output, report)
        report['result'] = 'passed'
    except Exception as error:
        report['failure'] = str(error)
        traceback.print_exc()
    finally:
        (output / 'acceptance.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n',
                                               encoding='utf-8')
    return int(report['result'] != 'passed')


if __name__ == '__main__':
    raise SystemExit(main())
