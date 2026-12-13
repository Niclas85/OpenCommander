from desktop_sftp import transfer_diagnostics


def test_sftp_report_handles_active_jobs_and_redacts_error_text():
    secret = 'fixture-password'
    running = {'id': '1', 'status': 'running', 'error': None, 'password': secret}
    blocked = {'id': '2', 'status': 'blocked', 'error': f'login rejected: {secret}'}
    complete = {'id': '3', 'status': 'complete'}

    assert transfer_diagnostics([running, blocked, complete], secret) == [
        {'id': '1', 'status': 'running', 'error': None},
        {'id': '2', 'status': 'blocked', 'error': 'login rejected: [redacted]'},
        complete,
    ]
    assert blocked['error'] == f'login rejected: {secret}'
