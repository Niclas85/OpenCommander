"""Read provider quota on demand, without mounting or walking a directory."""
import os
import time

PROVIDERS = {'drive': 'Google Drive', 'onedrive': 'OneDrive', 'dropbox': 'Dropbox',
             'iclouddrive': 'iCloud Drive', 'pcloud': 'pCloud'}


def capacity(main, profile, cancel):
    from . import rclone_runtime
    from .external_cloud import config_for, remote_for
    from .cloud_listing import CloudListings, query
    from .cloud_binding import check

    kind = profile['kind']
    if kind not in PROVIDERS:
        raise ValueError('provider')
    config = config_for(main, profile)
    binary = rclone_runtime.binary()
    if not binary:
        raise RuntimeError('runtime')
    deadline = time.monotonic() + 20
    listings = main.__dict__.setdefault('cloud_listings', CloudListings())
    bound = os.name == 'nt' and not profile.get('external') and kind in ('drive', 'dropbox', 'onedrive')
    if bound:
        listings.renew_oauth(binary, config, profile['id'], cancel, deadline, provider_kind=kind)
    with listings.configuration_access(config, cancel, deadline):
        identity = check(config, profile) if bound else None
        data = query([binary, '--config', str(config), '--ask-password=false', 'about', '--json',
                      '--contimeout', '5s', '--timeout', '10s', '--retries', '1', '--low-level-retries', '1',
                      '--', remote_for(profile, '')], cancel, deadline, provider_kind=kind, result_type=dict)
        if bound and identity != check(config, profile):
            raise RuntimeError('binding')
    return data


def format_capacity(data, de):
    def value(key):
        size = data.get(key)
        if type(size) is not int or not 0 <= size < 2**63:
            return 'Nicht verfügbar' if de else 'Unavailable'
        for unit in ('B', 'KB', 'MB', 'GB', 'TB', 'PB', 'EB'):
            if size < 1000:
                text = f'{size:.2f}'.rstrip('0').rstrip('.')
                return (text.replace('.', ',') if de else text) + ' ' + unit
            size /= 1000
    return '\n'.join(f'{name}: {value(key)}' for name, key in zip(
        ('Verfügbar', 'Belegt', 'Gesamt') if de else ('Available', 'Used', 'Total'), ('free', 'used', 'total')))
