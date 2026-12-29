"""Validate cloud setup without logging or probing personal remote files."""
import base64
import configparser
import json
import re
import subprocess

from . import rclone_runtime
from .desktop import host_environment


BROWSER_CLOUDS = ('drive', 'onedrive', 'dropbox', 'pcloud')
CLOUD_KINDS = (*BROWSER_CLOUDS, 'iclouddrive')


class CloudSetupError(RuntimeError):
    """Saved configuration needs the login assistant, rather than another mount."""


class BrowserLoginError(RuntimeError):
    """A terminal browser reply that requires a fresh sign-in attempt."""

    def __init__(self, reason):
        messages = {
            'drive_limit': ('Google begrenzt neue Anmeldungen dieser Anwendung (403 rate_limit_exceeded). '
                            'Später erneut versuchen oder eine eigene Google-Anwendung wählen. / '
                            'Google has limited new sign-ins for this app. Retry later or use your own Google application.'),
            'onedrive_code': ('Microsoft-Anmeldecode ungültig oder abgelaufen. Neue Anmeldung beginnen und den neuen Code verwenden. / '
                              'Invalid or expired Microsoft sign-in code. Start a new sign-in and use the new code.'),
            'onedrive_registration': ('Microsoft hat die App-Registrierung abgelehnt. Die Microsoft-Anwendungs-ID prüfen. / '
                                      'Microsoft rejected the app registration. Check the Microsoft application ID.'),
            'denied': ('Browser-Anmeldung abgelehnt. Neue Anmeldung beginnen und den Zugriff bestätigen. / '
                       'Browser sign-in denied. Start a new sign-in and approve access.'),
            'expired': ('Browser-Anmeldung abgelaufen. Neue Anmeldung beginnen und den neuen Browser-Tab verwenden. / '
                        'Authentication timed out. Start a new sign-in and use the new browser tab.'),
        }
        super().__init__(messages[reason])


def browser_login_failure(kind, error):
    if kind not in BROWSER_CLOUDS:
        return None
    value = str(error).lower()
    if kind == 'onedrive':
        if re.search(r'(?<![\w-])invalid_client(?![\w-])', value):
            return BrowserLoginError('onedrive_registration')
        if re.search(r'(?<![\w-])bad_verification_code(?![\w-])', value):
            return BrowserLoginError('onedrive_code')
    if kind == 'drive' and re.search(r'(?<![\w-])rate_limit_exceeded(?![\w-])', value):
        return BrowserLoginError('drive_limit')
    if re.search(r'(?<![\w-])(?:access_denied|authorization_declined)(?![\w-])', value):
        return BrowserLoginError('denied')
    if re.search(r'(?<![\w-])(?:expired_token|authorization_expired)(?![\w-])', value):
        return BrowserLoginError('expired')
    return None


class ICloudLoginError(RuntimeError):
    def __init__(self, error):
        self.key = icloud_error_key(error)
        self.retry_seconds = 0
        if self.key in ('icloud_error_limit', 'icloud_error_unavailable'):
            delay = re.search(r'(?i)\bretry[- ]after[: ]+([0-9]{1,8})\b', str(error))
            self.retry_seconds = int(delay[1]) if delay else (60 if self.key == 'icloud_error_limit' else 0)
        super().__init__(ICLOUD_ERRORS[self.key])


ICLOUD_ERRORS = {
    'icloud_error_network': 'iCloud-Verbindung unterbrochen. Netzwerk prüfen und erneut versuchen. / Check your network and try iCloud again.',
    'icloud_error_credentials': 'Apple-ID oder Passwort falsch. Erneut anmelden. / Incorrect Apple ID or password. Sign in again.',
    'icloud_error_limit': 'Zu viele Anfragen. Bitte warten. / Too many requests. Please wait.',
    'icloud_error_unavailable': 'iCloud ist vorübergehend nicht verfügbar. Erneut versuchen. / iCloud is temporarily unavailable. Try again.',
    'icloud_error_web_access': 'iCloud-Webzugriff nicht bestätigt. Auf dem Apple-Gerät den Webzugriff auf iCloud-Daten erlauben und die Zugriffsanfrage bestätigen. / Approve iCloud web data access on your Apple device.',
    'icloud_error_expired': 'iCloud-Sitzung abgelaufen. Erneut mit Apple-ID anmelden und einen neuen Bestätigungscode eingeben. / iCloud session expired. Sign in again with your Apple ID and enter a new verification code.',
    'icloud_error_rejected': 'Apple hat die Anmeldung vor der Bestätigung abgelehnt (HTTP 401). Apple-ID und aktuelles reguläres Apple-Passwort erneut eingeben. „Neue Anmeldung beginnen“ wählen. Eine Browser-Sitzung wird nicht übernommen. / Apple rejected sign-in; start a new sign-in with your Apple ID and current regular password.',
    'icloud_error_missing_id': 'Apple-ID fehlt. Apple-ID eingeben. / Enter your Apple ID.',
    'icloud_error_invalid_password': 'Gespeichertes Apple-Passwort ist ungültig. Reguläres Passwort erneut eingeben. / Re-enter your regular Apple password.',
    'icloud_error_failed': 'iCloud-Anmeldung fehlgeschlagen. Apple-ID, reguläres Passwort und Webzugriff prüfen; „Neue Anmeldung beginnen“ wählen. / iCloud sign-in failed; check your credentials and web data access, then start again.',
}


def icloud_error_key(error):
    text = str(error).lower()
    # Match HTTP diagnostics, not numbers from a URL or a TCP port.
    status = re.search(r'\bhttp(?:/[0-9.]+)?(?: error| status)?[: ]+(\d{3})\b', text)
    code = status[1] if status else None
    if code == '429' or 'too many requests' in text:
        return 'icloud_error_limit'
    if code == '503' or 'service unavailable' in text:
        return 'icloud_error_unavailable'
    if any(reason in text for reason in ('network is unreachable', 'connection refused', 'connection reset',
                                         'no such host', 'temporary failure', 'i/o timeout')):
        return 'icloud_error_network'
    if code == '421':
        reason = re.search(r'"reason"\s*:\s*"([^"]*)"', text)
        session_check = re.search(r'\b(?:validate ?session|session validation|validate icloud session)\b', text)
        if (reason and reason[1] == 'invalid global session') or (not reason and session_check):
            return 'icloud_error_expired'
        return 'icloud_error_failed'
    if 'missing pcs cookies' in text or 'missing webauth cookie' in text:
        return 'icloud_error_web_access'
    if re.search(r'\brequestpcs(?:\([^)]*\))?:', text) and any(reason in text for reason in (
            'waiting for device approval', 'cookies still missing', 'device approval required')):
        return 'icloud_error_web_access'
    if 'incorrect password' in text or 'incorrect apple id or password' in text:
        return 'icloud_error_credentials'
    if 'session expired' in text or 'trust token expired' in text:
        return 'icloud_error_expired'
    if re.search(r'\b401\b', text) or 'invalid login' in text or 'invalid credentials' in text:
        return 'icloud_error_rejected'
    if 'apple_id' in text and ('missing' in text or 'required' in text):
        return 'icloud_error_missing_id'
    if 'password' in text and ('obscured' in text or 'reveal' in text):
        return 'icloud_error_invalid_password'
    return 'icloud_error_failed'


def login_error(kind, error):
    """Translate known failures without echoing provider replies or credentials."""
    if failure := browser_login_failure(kind, error):
        return str(failure)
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
        return ICLOUD_ERRORS[icloud_error_key(error)]
    return 'Online-Konfiguration fehlgeschlagen. Provider, rclone-Version und Netzwerk prüfen. / Online configuration failed.'


def config_login_error(config, identifier, error):
    """Return a sanitized string for callers that serialize the diagnostic."""
    return str(config_login_exception(config, identifier, error))


def config_login_exception(config, identifier, error):
    parser = configparser.ConfigParser(interpolation=None)
    try:
        parser.read(config)
    except (OSError, configparser.Error):
        return RuntimeError(login_error(None, ''))
    kind = parser[identifier].get('type') if identifier in parser else None
    if kind == 'iclouddrive':
        return ICloudLoginError(error)
    return browser_login_failure(kind, error) or RuntimeError(login_error(kind, error))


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


ICLOUD_DRIVE_REQUIRED = (
    'Dieser Ort benötigt iCloud Drive. In der Verbindung den Dienst „drive“ wählen oder den Eintrag „service“ entfernen. / '
    'This location requires iCloud Drive. Set the service to “drive” or remove the “service” setting.'
)


def is_icloud_drive(section):
    return section.get('service', 'drive') == 'drive'


def checked_section(config, identifier, *, expected_kind=None):
    parser = configparser.ConfigParser(interpolation=None)
    try:
        # ConfigParser.read silently skips unreadable files. Never turn a
        # storage failure into an instruction to replace the user's login.
        with open(config, encoding='utf-8') as stream:
            parser.read_file(stream)
    except OSError:
        raise OSError('Online-Profil derzeit nicht lesbar. Erneut versuchen. / '
                      'Online profile temporarily unavailable. Retry.') from None
    except configparser.DuplicateOptionError as error:
        if error.section == identifier and error.option == 'service' and (
                expected_kind == 'iclouddrive' or parser.get(identifier, 'type', fallback=None) == 'iclouddrive'):
            raise CloudSetupError(ICLOUD_DRIVE_REQUIRED) from None
        raise
    if expected_kind in CLOUD_KINDS and not parser.sections():
        raise OSError('Online-Profil derzeit leer. Speicher prüfen und erneut versuchen. / '
                      'Online profile is empty. Check storage and retry.')
    section = parser[identifier] if identifier in parser else {}
    if (expected_kind == 'iclouddrive' or section.get('type') == 'iclouddrive') and not is_icloud_drive(section):
        raise CloudSetupError(ICLOUD_DRIVE_REQUIRED)
    return section


def validate(config, identifier, *, expected_kind=None):
    section = checked_section(config, identifier, expected_kind=expected_kind)
    kind = section.get('type')
    if expected_kind is not None and kind != expected_kind:
        raise CloudSetupError('Online-Profil stimmt nicht mit der Verbindung überein. / Online profile does not match the connection.')
    if kind == 'pcloud':
        if (section.get('hostname', '') not in ('', 'api.pcloud.com', 'eapi.pcloud.com') or
                section.get('client_credentials', '') not in ('', 'false') or
                any(section.get(key) for key in ('auth_url', 'token_url', 'username', 'password'))):
            raise CloudSetupError('pCloud benötigt die offizielle Browser-Anmeldung. / pCloud requires official browser sign-in.')
    if kind in BROWSER_CLOUDS:
        try:
            token = json.loads(section.get('token', ''))
            access = token.get('access_token') if isinstance(token, dict) else None
            logged_in = isinstance(access, str) and bool(access.strip())
        except (ValueError, TypeError):
            logged_in = False
        if not logged_in:
            raise CloudSetupError('Anmeldung nicht abgeschlossen. „Erneut anmelden“ öffnet den Browser. / Sign-in incomplete; sign in again.')
        if kind == 'onedrive' and not all(section.get(key) for key in ('drive_id', 'drive_type')):
            raise CloudSetupError('OneDrive-Laufwerk noch nicht ausgewählt. Anmeldung im Assistenten abschließen. / Finish selecting your OneDrive drive.')
    elif kind == 'iclouddrive':
        if not section.get('apple_id') or not obscured(section.get('password', '')):
            raise CloudSetupError('iCloud-Anmeldung unvollständig: Apple-ID und reguläres Apple-Passwort erneut eingeben. / Enter your Apple ID and regular password again.')
        if not section.get('trust_token') or not section.get('cookies'):
            raise CloudSetupError('iCloud-Bestätigung fehlt. „Erneut anmelden“ wählen und Apple-Bestätigungscode eingeben. / Complete Apple verification in the login assistant.')
