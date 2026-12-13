"""Shared, unambiguous duration labels for long-running operations."""
import math
from datetime import datetime


DAY_UNITS = {'de': ('Tag', 'Tage'), 'en': ('day', 'days')}


def local_timestamp(value, language):
    if value is None:
        return '—'
    local = datetime.fromtimestamp(value)
    if language in (True, 'de'):
        return local.strftime('%d.%m.%Y · %H:%M:%S')
    if language in (False, 'en'):
        return local.strftime('%Y-%m-%d · %H:%M:%S')
    from PySide6.QtCore import QDate, QLocale
    locale = QLocale(language.replace('-', '_'))
    day = locale.toString(QDate(local.year, local.month, local.day), QLocale.ShortFormat)
    return f'{day} · {local:%H:%M:%S}'


def human_duration(seconds, language='de'):
    if not math.isfinite(seconds):
        return '—'
    seconds = max(0, int(seconds))
    days, seconds = divmod(seconds, 86400)
    hours, seconds = divmod(seconds, 3600)
    minutes, seconds = divmod(seconds, 60)
    parts = []
    if days:
        unit = DAY_UNITS.get(language, ('d', 'd'))[days != 1]
        parts.append(f'{days} {unit}')
    if hours or days:
        parts.append(f'{hours} h')
    if minutes or hours or days:
        parts.append(f'{minutes} min')
    parts.append(f'{seconds} s')
    return ' '.join(parts)
