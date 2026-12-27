"""Validate cloud setup without logging or probing personal remote files."""
import base64
import configparser
import json
import re
import subprocess

from . import rclone_runtime
from .server_connections import read_config
from .platform_support import host_environment


BROWSER_PROVIDERS = frozenset({'drive', 'onedrive', 'dropbox', 'pcloud'})
CLOUD_PROVIDERS = BROWSER_PROVIDERS | {'iclouddrive'}
ICLOUD_DRIVE_REQUIRED = ('Diese Verbindung benötigt iCloud Drive. Erneut anmelden oder eine Konfiguration für iCloud Drive wählen. '
                         '/ This connection requires iCloud Drive. Sign in again or choose an iCloud Drive configuration.')


class CloudSetupError(RuntimeError):
    """Saved configuration needs the login assistant, rather than another mount."""


def is_icloud_drive(section):
    return section.get('type') == 'iclouddrive' and section.get('service', 'drive') == 'drive'


def icloud_session_expired(text):
    if any(term in text for term in ('trust token expired', 'session expired', 'invalid session', 'invalid global session')):
        return True
    return bool(re.search(r'\b421\b', text) and any(term in text for term in
                ('failed to validate session', 'validatesession failed',
                 'apple session validation', 'icloud session validation')))


def icloud_session_message():
    return ('Die iCloud-Sitzung ist abgelaufen. Erneut anmelden und die Gerätebestätigung abschließen. '
            '/ The iCloud session expired. Sign in again and complete device verification.')


def icloud_web_approval_required(text):
    return 'missing pcs cookies' in text or (
        'requestpcs' in text and any(detail in text for detail in (
            'missing x-apple-webauth-token cookie', 'cookies still missing',
            'timed out waiting for device approval',
        ))
    )


def icloud_web_approval_message():
    return ('iCloud-Webzugriff nicht bestätigt. Auf dem Apple-Gerät den Webzugriff auf iCloud-Daten erlauben '
            'und die Zugriffsanfrage bestätigen. / Approve iCloud web data access on your Apple device.')


def icloud_credentials_rejected(text):
    return any(detail in text for detail in (
        'invalid login', 'invalid credentials', 'incorrect password', 'incorrect apple id or password',
    ))


def icloud_rate_limited(text):
    return bool(re.search(r'\b(?:http(?:/[\d.]+)?(?:\s+(?:error|status)(?:\s+code)?)?|status\s+code)[:\s]+429\b', text))


def icloud_service_unavailable(text):
    return bool(re.search(
        r'\b(?:http(?:/[\d.]+)?(?:\s+(?:error|status)(?:\s+code)?)?|status\s+code)[:\s]+50[0234]\b', text
    ) or any(detail in text for detail in (
        'temporarily unavailable', '503 service unavailable', '502 bad gateway', '504 gateway timeout',
        'connection refused', 'connection reset', 'network is unreachable', 'no such host', 'timed out',
    )))


BROWSER_DENIED = ('Browser-Anmeldung abgelehnt. „Neue Anmeldung beginnen“ wählen und den Zugriff im Browser bestätigen. '
                  '/ Browser sign-in denied. Start a new sign-in and grant access in the browser.')
BROWSER_TIMEOUT = ('Browser-Anmeldung abgelaufen. „Neue Anmeldung beginnen“ wählen und den neuen Browser-Tab verwenden. '
                   '/ Browser sign-in timed out. Start a new sign-in and use the new browser tab.')


def browser_login_error(error):
    text = str(error).strip().casefold()
    # rclone appends the OAuth error code before the optional free-form description.
    if text == 'access_denied' or re.search(
            r'(?m)^description: no code returned by remote server: access_denied(?=:|$)', text):
        return BROWSER_DENIED
    if text == 'context deadline exceeded' or text.endswith(': context deadline exceeded'):
        return BROWSER_TIMEOUT
    return None


def google_verification_error(error):
    reply = str(error).casefold()
    if any(term in reply for term in ('not completed the google verification', 'has not completed the google',
                'app verification required', 'app is not verified', 'unverified app', 'verification_pending')):
        return ('Google blockiert die Anmeldung, weil die App-Verifizierung fehlt oder noch läuft. '
                'Beende die Anmeldung im Browser und versuche es nach der Freigabe erneut. / '
                'Google blocked sign-in because app verification is missing or pending. '
                'Exit the sign-in in your browser and try again after approval.')
    if any(term in reply for term in ('redirect_uri_mismatch', 'invalid_client', 'deleted_client',
                                      'unauthorized_client', 'invalid_scope')):
        return ('Google hat die OAuth-Konfiguration abgewiesen. Prüfe den Desktop-Client und die Registrierung. / '
                'Google rejected the OAuth configuration. Check the Desktop client and app registration.')
    if 'admin_policy_enforced' in reply or 'org_internal' in reply:
        return ('Deine Organisation blockiert diese Google-Anmeldung. Frage die Google-Workspace-Administration. / '
                'Your organization blocks this Google sign-in. Contact your Google Workspace administrator.')
    return None


def login_error(kind, error):
    """Translate known failures without echoing provider replies or credentials."""
    if kind in BROWSER_PROVIDERS:
        message = (google_verification_error(error) if kind == 'drive' else None) or browser_login_error(error)
        if message:
            return message
    if kind == 'drive':
        text = str(error).lower()
        if 'shared' in text and any(word in text for word in ('retired', 'quota', 'ratelimit', 'rate limit')):
            return ('Gemeinsame Google-Anwendung nicht verfügbar oder am Abfragelimit. '
                    'Eine OpenCommander-Ausgabe mit eigener Herausgeber-Anmeldung verwenden; '
                    'danach erneut im Browser anmelden. / Shared Google application unavailable; '
                    'use an OpenCommander build with its publisher Google application, then sign in again.')
        if 'invalid_grant' in text or 'invalid credentials' in text or re.search(r'\b401\b', text):
            return ('Google-Anmeldung abgelaufen oder widerrufen. „Erneut anmelden“ wählen. '
                    '/ Google sign-in expired or revoked; sign in again.')
        if any(word in text for word in ('quota', 'ratelimit', 'rate limit')):
            return ('Google-Abfragelimit erreicht. Später erneut versuchen. '
                    '/ Google request limit reached; try again later.')
    if kind == 'iclouddrive':
        text = str(error).lower()
        if icloud_session_expired(text):
            return icloud_session_message()
        web_approval_required = icloud_web_approval_required(text)
        if not web_approval_required and icloud_rate_limited(text):
            return ('iCloud hat das Abfragelimit erreicht. Kurz warten und erneut versuchen. '
                    '/ iCloud rate limit reached. Wait briefly, then try again.')
        if not web_approval_required and icloud_service_unavailable(text):
            return ('iCloud ist vorübergehend nicht erreichbar. Netzwerk prüfen und erneut versuchen. '
                    '/ iCloud is temporarily unavailable. Check the network and try again.')
        if web_approval_required or 'requestpcs:' in text:
            return icloud_web_approval_message()
        status = ' (HTTP 401)' if re.search(r'\b401\b', text) else ''
        if status or icloud_credentials_rejected(text):
            return (f'Apple hat die Anmeldung abgelehnt{status}. Apple-ID und reguläres Apple-Passwort prüfen. '
                    '„Neue Anmeldung beginnen“ wählen. / Apple rejected sign-in. Check your Apple ID and regular password, '
                    'then start a new sign-in.')
        if 'apple_id' in text and ('missing' in text or 'required' in text):
            return 'Apple-ID fehlt. Apple-ID eingeben. / Enter your Apple ID.'
        if 'password' in text and ('obscured' in text or 'reveal' in text):
            return 'Gespeichertes Apple-Passwort ist ungültig. Reguläres Passwort erneut eingeben. / Re-enter your regular Apple password.'
        return ('iCloud-Anmeldung fehlgeschlagen. Apple-ID, reguläres Passwort und Webzugriff prüfen; '
                '„Neue Anmeldung beginnen“ wählen. / iCloud sign-in failed; check your credentials and web data access, then start again.')
    return 'Online-Konfiguration fehlgeschlagen. Provider, rclone-Version und Netzwerk prüfen. / Online configuration failed.'


def config_login_error(config, identifier, error):
    try:
        parser = read_config(config)
    except (OSError, UnicodeError, configparser.Error):
        return login_error(None, '')
    return login_error(parser[identifier].get('type') if identifier in parser else None, error)


def obscured(value):
    try:
        return len(base64.urlsafe_b64decode(value + '=' * (-len(value) % 4))) >= 16
    except (ValueError, TypeError):
        return False


def obscure(value, cancel):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    result = subprocess.run([rclone_runtime.binary(), 'obscure', '-'],
                            input=value + '\n', text=True, capture_output=True,
                            timeout=10, env=host_environment())
    if result.returncode or not obscured(result.stdout.strip()):
        raise CloudSetupError('Passwort konnte nicht vorbereitet werden. / Could not prepare password.')
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    return result.stdout.strip()


def validate(config, identifier):
    parser = read_config(config)
    section = parser[identifier] if identifier in parser else {}
    kind = section.get('type')
    if kind in BROWSER_PROVIDERS:
        if kind == 'pcloud' and (
            section.get('hostname', '') not in ('', 'api.pcloud.com', 'eapi.pcloud.com')
            or any(section.get(key) for key in ('auth_url', 'token_url', 'username', 'password'))
            or section.get('client_credentials', '').lower() not in ('', 'false')
        ):
            raise CloudSetupError('Ungültige pCloud-Konfiguration. Erneut im Browser anmelden. / Invalid pCloud configuration; sign in again.')
        try:
            token = json.loads(section.get('token', ''))
            logged_in = isinstance(token, dict) and bool(token.get('access_token'))
        except (ValueError, TypeError):
            logged_in = False
        if not logged_in:
            raise CloudSetupError('Anmeldung nicht abgeschlossen. „Erneut anmelden“ öffnet den Browser. / Sign-in incomplete; sign in again.')
        if kind == 'onedrive' and not all(section.get(key) for key in ('drive_id', 'drive_type')):
            raise CloudSetupError('OneDrive-Laufwerk noch nicht ausgewählt. Anmeldung im Assistenten abschließen. / Finish selecting your OneDrive drive.')
    elif kind == 'iclouddrive':
        if not is_icloud_drive(section):
            raise CloudSetupError(ICLOUD_DRIVE_REQUIRED)
        if not section.get('apple_id') or not obscured(section.get('password', '')):
            raise CloudSetupError('iCloud-Anmeldung unvollständig: Apple-ID und reguläres Apple-Passwort erneut eingeben. / Enter your Apple ID and regular password again.')
        if not section.get('trust_token') or not section.get('cookies'):
            raise CloudSetupError('iCloud-Bestätigung fehlt. „Erneut anmelden“ wählen und Apple-Bestätigungscode eingeben. / Complete Apple verification in the login assistant.')
