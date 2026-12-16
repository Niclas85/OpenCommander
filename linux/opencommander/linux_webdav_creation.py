"""Guard creation Undo when the remote state cannot be verified."""
import configparser
from pathlib import Path

from .operations import UndoConflict


def require_verifiable_undo(state, target):
    from .online_ui import mount_path

    mounts = mount_path(state, '').absolute()
    target = Path(target).absolute()
    if not target.is_relative_to(mounts):
        return

    relative = target.relative_to(mounts)
    if len(relative.parts) < 2:
        raise UndoConflict('undo_target_changed', target)

    config = configparser.ConfigParser(interpolation=None)
    try:
        with (Path(state) / 'online' / 'rclone.conf').open(encoding='utf-8') as stream:
            config.read_file(stream)
        backend = config[relative.parts[0]]['type']
    except (OSError, ValueError, KeyError, configparser.Error):
        raise UndoConflict('undo_target_changed', target) from None

    # The mounted snapshot may be stale. WebDAV needs a server-side
    # conditional operation that also protects changes inside collections.
    if backend not in ('sftp', 'ftp', 'drive', 'onedrive', 'dropbox', 'iclouddrive', 'pcloud'):
        raise UndoConflict('undo_target_changed', target)
