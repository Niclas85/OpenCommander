"""Host Python helper: use the desktop's GVFS and authentication dialogs.

Only mount metadata and fixed credential errors cross stdout.
"""
from contextlib import contextmanager
import json
import os
import re
from pathlib import Path
import stat
import sys
import time
from urllib.parse import unquote_to_bytes, urlsplit
import gi
from gi.repository import Gio, GLib


def identity(volume):
    root = volume.get_activation_root()
    if root and urlsplit(root.get_uri()).scheme == 'afc':
        # Media and app documents may share a UUID but use different services.
        return root.get_uri().rstrip('/')
    return volume.get_uuid() or volume.get_identifier('unix-device') or (root.get_uri() if root else 'name:' + volume.get_name())


def mounted_identity(mount):
    root = mount.get_root()
    uri = root.get_uri()
    volume = mount.get_volume()
    volume_id = uri.rstrip('/') if urlsplit(uri).scheme == 'afc' else identity(volume) if volume else None
    return uri, volume_id, root.get_path()


def physical_removal(drive):
    if drive:
        if drive.can_stop() and drive.get_start_stop_type() == Gio.DriveStartStopType.SHUTDOWN:
            return 'stop'
        if drive.can_eject():
            return 'eject_with_operation'
    return None


def usb_iphone_count(devices=Path('/sys/bus/usb/devices')):
    count = 0
    for device in devices.glob('*'):
        try:
            vendor = (device / 'idVendor').read_text().strip()
            product = (device / 'product').read_text().strip()
        except OSError:
            continue
        if vendor == '05ac' and (product == 'iPhone' or product.startswith('iPhone ')):
            count += 1
    return count


def block_device(volume):
    # A short kernel name is for display only. Never use it as a persistent ID.
    node = volume.get_identifier('unix-device') if volume else None
    if node and Path(node).parent == Path('/dev'):
        return Path(node).name
    return None


def locations(monitor):
    result = []
    mounted_afc = set()
    apple_devices = set()
    for mount in monitor.get_mounts():
        if mount.is_shadowed():
            continue
        uri, volume_id, path = mounted_identity(mount)
        parsed = urlsplit(uri)
        if parsed.scheme == 'smb' and parsed.path in ('', '/'):
            continue  # The server browser is a container of shares, not a file location.
        drive = mount.get_drive()
        afc = parsed.scheme == 'afc'
        if afc:
            mounted_afc.add(uri.rstrip('/'))
            apple_devices.add(parsed.hostname)
        drive_id = drive.get_identifier('unix-device') if drive else None
        ejectable = mount.can_eject()
        physical = bool(drive_id and (physical_removal(drive) or ejectable))
        result.append(dict(id=uri, volume_id=volume_id,
                           block_device=block_device(mount.get_volume()) if parsed.scheme == 'file' else None,
                           drive_id=drive_id, physical_removal=physical,
                           name=mount.get_name(), path=path,
                           mounted=True, eject=physical or (drive is None and ejectable), unmount=mount.can_unmount(),
                           kind='Apple mobile device' if afc else 'USB' if drive and drive.is_removable() else
                           'Network / Cloud' if parsed.scheme != 'file' else 'Drive / Cloud'))
    for volume in monitor.get_volumes():
        key = identity(volume)
        parsed = urlsplit(key)
        afc = parsed.scheme == 'afc'
        if afc:
            apple_devices.add(parsed.hostname)
            if key in mounted_afc:
                continue
        if not volume.get_mount() and volume.can_mount():
            drive = None if afc else volume.get_drive()
            drive_id = drive.get_identifier('unix-device') if drive else None
            ejectable = bool(drive_id and not key.startswith('name:') and physical_removal(drive))
            result.append(dict(id=key, name=volume.get_name(), path=None, mounted=False, eject=ejectable,
                               block_device=None if afc else block_device(volume),
                               unmount=False, drive_id=drive_id, physical_removal=ejectable,
                               kind='Apple mobile device' if afc else 'USB' if drive and drive.is_removable() else 'Drive'))
    awaiting_setup = usb_iphone_count() - len(apple_devices)
    if awaiting_setup > 0:
        name = 'iPhone' if awaiting_setup == 1 else f'iPhone ({awaiting_setup})'
        result.append(dict(id='iphone:setup', name=name, path=None, mounted=False, eject=False, unmount=False,
                           kind='Apple mobile device', state='unavailable'))
    return result


def smb_has_open_files(path):
    """GVFS can detach an SMB share even when its FUSE files are open."""
    prefix = path.rstrip('/') + '/'
    user = os.getuid()
    with os.scandir('/proc') as processes:
        for process in processes:
            if not process.name.isdecimal():
                continue
            try:
                if process.stat(follow_symlinks=False).st_uid != user:
                    continue
                with os.scandir(os.path.join(process.path, 'fd')) as descriptors:
                    for descriptor in descriptors:
                        try:
                            opened = os.readlink(descriptor.path)
                        except (FileNotFoundError, PermissionError, ProcessLookupError):
                            continue
                        if opened == path or opened.startswith(prefix):
                            return True
            except (FileNotFoundError, PermissionError, ProcessLookupError):
                continue
    return False


def removal_target(monitor, request):
    """Revalidate the selected mount and every affected sibling before removal."""
    planned = request
    expected = set(map(tuple, planned['mounts']))
    unmounted_id = planned.get('unmounted_volume_id')
    if unmounted_id:
        volumes = [volume for volume in monitor.get_volumes() if identity(volume) == unmounted_id]
        if (planned.get('mount_id') is not None or not planned.get('physical_removal') or
                unmounted_id.startswith('name:') or len(volumes) != 1 or volumes[0].get_mount() is not None):
            raise RuntimeError('Der ausgewählte Datenträger wurde geändert. / The selected drive has changed.')
        mount, selected = None, None
        drive = volumes[0].get_drive()
    else:
        matches = [row for row in monitor.get_mounts() if row.get_root().get_uri() == planned['mount_id'] and not row.is_shadowed()]
        if len(matches) != 1:
            raise RuntimeError('Datenträger oder Freigabe nicht eindeutig eingebunden. / Drive or share is not uniquely mounted.')
        mount = matches[0]
        selected = mounted_identity(mount)
        if selected not in expected:
            raise RuntimeError('Der ausgewählte Datenträger wurde geändert. / The selected drive has changed.')
        drive = mount.get_drive()
        if selected[2] and urlsplit(selected[0]).scheme == 'smb' and smb_has_open_files(selected[2]):
            raise RuntimeError('Die Freigabe wird noch verwendet. Schliesse offene Dateien und versuche es erneut. / '
                               'The share is still in use. Close open files and try again.')
    if planned.get('physical_removal'):
        method = physical_removal(drive)
        drive_id = planned.get('drive_id')
        if not drive_id or not drive or drive.get_identifier('unix-device') != drive_id or (
                not method and (mount is None or not mount.can_eject())):
            raise RuntimeError('Das ausgewählte Gerät kann nicht mehr sicher ausgeworfen werden. / The selected device can no longer be safely ejected.')
        siblings = [volume.get_mount() for volume in drive.get_volumes()]
        affected = {mounted_identity(row) for row in siblings if row is not None}
        if selected is not None:
            affected.add(selected)
        if any(path is None for _, _, path in affected) or affected != expected:
            raise RuntimeError('Die Laufwerksliste hat sich geändert. Aktualisiere sie vor dem Auswerfen. / Refresh the changed drive list before ejecting.')
        if method:
            return drive, method
    return mount, None


def provider_file(path, monitor):
    """Resolve a GVFS FUSE path back to its SMB/cloud URI before querying."""
    path = os.path.abspath(path)
    candidates = []
    for mount in monitor.get_mounts():
        root = mount.get_root()
        local = root.get_path()
        if local and (path == local or path.startswith(local.rstrip('/') + '/')):
            candidates.append((len(local), root, os.path.relpath(path, local)))
    if candidates:
        _, root, relative = max(candidates, key=lambda item: item[0])
        return root if relative == '.' else root.resolve_relative_path(relative)
    return Gio.File.new_for_path(path)


def ntfs_creation_time(path):
    try:
        raw = os.getxattr(path, 'system.ntfs_crtime_be', follow_symlinks=False)
    except OSError:
        return None
    if len(raw) != 8:
        return None
    ticks = int.from_bytes(raw, 'big')
    if ticks:
        # NTFS stores 100-nanosecond intervals since 1601-01-01 UTC.
        return (ticks - 116_444_736_000_000_000) / 10_000_000
    return None


def native_entry_identity(file):
    try:
        info = os.lstat(file.get_path())
    except OSError:
        return None
    return info.st_dev, info.st_ino, stat.S_IFMT(info.st_mode)


def properties(path, monitor):
    file = provider_file(path, monitor)
    native = file.is_native()
    original_entry = native_entry_identity(file) if native else None
    info = file.query_info('standard::*,time::*,owner::*,unix::mode,access::*',
                           Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, None)
    def attr(key):
        if not info.has_attribute(key):
            return None
        kind = info.get_attribute_type(key)
        if kind == Gio.FileAttributeType.BOOLEAN:
            return info.get_attribute_boolean(key)
        if kind == Gio.FileAttributeType.UINT64:
            return info.get_attribute_uint64(key)
        if kind == Gio.FileAttributeType.UINT32:
            return info.get_attribute_uint32(key)
        return info.get_attribute_as_string(key)
    result = dict(path=path, uri=file.get_uri(), name=info.get_display_name(),
                  directory=info.get_file_type() == Gio.FileType.DIRECTORY,
                  type=info.get_file_type().value_nick, size=attr('standard::size'),
                  modified=attr('time::modified'), created=attr('time::created'),
                  accessed=attr('time::access'), owner=attr('owner::user'), group=attr('owner::group'),
                  mode=attr('unix::mode'), read=attr('access::can-read'), write=attr('access::can-write'),
                  content_type=attr('standard::content-type'), link=attr('standard::symlink-target'))
    try:
        fs = file.query_filesystem_info('filesystem::type,filesystem::readonly,filesystem::free,filesystem::size', None)
        # A native path can resolve to an underlying filesystem after the
        # volume is unmounted. Keep the original file's attributes in that case.
        if not native or (original_entry is not None and native_entry_identity(file) == original_entry):
            result['filesystem'] = fs.get_attribute_string('filesystem::type')
            for key in ('free', 'size'):
                result['filesystem_' + key] = fs.get_attribute_uint64('filesystem::' + key) if fs.has_attribute('filesystem::' + key) else None
            result['readonly'] = fs.get_attribute_boolean('filesystem::readonly') if fs.has_attribute('filesystem::readonly') else None
    except GLib.Error:
        pass
    if (result['created'] is None and result.get('filesystem') in ('fuse', 'fuseblk', 'ntfs', 'ntfs3')
            and native and info.get_file_type() in (Gio.FileType.REGULAR, Gio.FileType.DIRECTORY)):
        created = ntfs_creation_time(file.get_path())
        if native_entry_identity(file) == original_entry:
            result['created'] = created
    if (native and original_entry and original_entry[2] in (stat.S_IFREG, stat.S_IFDIR)
            and native_entry_identity(file) == original_entry):
        result['_native_identity'] = original_entry
    return result


def directory_size(path, monitor):
    root = provider_file(path, monitor)
    info = root.query_info('standard::type,standard::is-symlink', Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, None)
    if info.get_file_type() != Gio.FileType.DIRECTORY or info.get_is_symlink():
        raise ValueError('Not a directory, or a symbolic link: ' + path)
    queue = [root]
    result = dict(bytes=0, files=0, directories=0, errors=0, complete=True)
    deadline = time.monotonic() + 10
    count = 0
    while queue:
        directory = queue.pop()
        try:
            stream = directory.enumerate_children('standard::name,standard::type,standard::size,standard::is-symlink',
                                                 Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, None)
            try:
                while True:
                    if time.monotonic() > deadline or count >= 100000:
                        result['complete'] = False
                        return result
                    info = stream.next_file(None)
                    if info is None:
                        break
                    count += 1
                    if info.get_file_type() == Gio.FileType.DIRECTORY and not info.get_is_symlink():
                        result['directories'] += 1
                        queue.append(directory.get_child(info.get_name()))
                    else:
                        result['files'] += 1
                        if info.has_attribute('standard::size'):
                            result['bytes'] += info.get_size()
                        else:
                            result['errors'] += 1
            finally:
                stream.close(None)
        except GLib.Error:
            result['errors'] += 1
    result['complete'] = not result['errors']
    return result


def smb_shares(server):
    stream = server.enumerate_children('standard::name,standard::type',
                                       Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, None)
    names = []
    try:
        while (info := stream.next_file(None)) is not None:
            if info.get_file_type() == Gio.FileType.MOUNTABLE:
                names.append(info.get_name())
    finally:
        stream.close(None)
    return sorted(set(names), key=str.casefold)


def mounted_webdav_path(uri, rows):
    """Find one existing, usable WebDAV root without starting authentication."""
    target = urlsplit(uri)
    if target.scheme not in ('dav', 'davs'):
        return None

    def endpoint(address):
        port = address.port
        if port is None:
            port = 443 if address.scheme == 'davs' else 80
        # Split before decoding so an escaped slash stays inside its segment.
        path = tuple(map(unquote_to_bytes, address.path.removesuffix('/').split('/')))
        return address.scheme, address.hostname, port, path

    matches = set()
    for row in rows:
        path = row.get('path')
        if not row['mounted'] or not path or not os.path.isabs(path):
            continue
        try:
            source = urlsplit(row['id'])
            if source.query or source.fragment or source.password is not None or endpoint(source) != endpoint(target):
                continue
            if target.username is not None and unquote_to_bytes(source.username or '') != unquote_to_bytes(target.username):
                continue
        except ValueError:
            continue
        matches.add(path)
    return next(iter(matches)) if len(matches) == 1 else None


class SmbLoginError(RuntimeError):
    pass


class SmbLogin:
    def __init__(self, credentials):
        self.credentials = credentials
        self.used = False
        self.rejected = False
        self.operation = Gio.MountOperation.new()
        self.operation.connect('ask-password', self.ask_password)

    def ask_password(self, operation, _message, _default_user, default_domain, flags):
        if self.used or not flags & Gio.AskPasswordFlags.NEED_PASSWORD:
            self.rejected = True
            operation.reply(Gio.MountOperationResult.ABORTED)
            return
        self.used = True
        operation.set_anonymous(False)
        operation.set_username(self.credentials['username'])
        operation.set_domain(self.credentials.get('domain') or default_domain or '')
        operation.set_password(self.credentials['password'])
        remember = self.credentials.get('remember') and flags & Gio.AskPasswordFlags.SAVING_SUPPORTED
        operation.set_password_save(Gio.PasswordSave.PERMANENTLY if remember else Gio.PasswordSave.NEVER)
        operation.reply(Gio.MountOperationResult.HANDLED)

    def error_code(self, error):
        if self.rejected or error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.PERMISSION_DENIED):
            return 'rejected'
        if error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.TIMED_OUT):
            return 'timeout'
        return 'failed'


@contextmanager
def quiet_application_launch():
    # Launched programs may outlive this helper. Give them independent output
    # descriptors so the parent can receive the JSON result as soon as we exit.
    with open(os.devnull, 'wb') as null, os.fdopen(os.dup(1), 'wb') as out, os.fdopen(os.dup(2), 'wb') as err:
        try:
            os.dup2(null.fileno(), 1)
            os.dup2(null.fileno(), 2)
            yield
        finally:
            os.dup2(out.fileno(), 1)
            os.dup2(err.fileno(), 2)


def open_default_file(path):
    file = Gio.File.new_for_path(path)
    loop = GLib.MainLoop()
    result = {'launched': False}

    def opened(_source, response, *_):
        try:
            result['launched'] = Gio.AppInfo.launch_default_for_uri_finish(response)
        except GLib.Error as error:
            if error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.CANCELLED):
                result['cancelled'] = True
            else:
                result['reason'] = str(error)
        finally:
            loop.quit()

    with quiet_application_launch():
        Gio.AppInfo.launch_default_for_uri_async(file.get_uri(), None, None, opened, None)
        loop.run()
    return result


def sign_in_browsers():
    return {app.get_id(): app for app in Gio.AppInfo.get_all_for_type('x-scheme-handler/https')
            if app.get_id() and app.supports_uris() and app.should_show()}


def open_sign_in(request):
    url = request.get('url', '')
    if not re.fullmatch(r'http://127\.0\.0\.1:53682/auth\?state=[A-Za-z0-9_-]{22}', url):
        return False
    app = sign_in_browsers().get(request.get('app'))
    try:
        return bool(app and app.launch_uris([url], None))
    except GLib.Error:
        return False


def main():
    request = json.load(sys.stdin)
    action = request['action']
    credentials = request.get('smb_credentials')
    if credentials is not None and (action not in ('browse-shares', 'connect-location') or
                                    urlsplit(request['id']).scheme != 'smb'):
        raise ValueError('Direct credentials require an SMB mount request')
    if action == 'transfer-conflicts':
        from transfer_store import probe_conflicts
        return probe_conflicts(request['id']['directory'], request['id']['names'])
    if action == 'sign-in-browsers':
        return [dict(id=identifier, name=app.get_display_name())
                for identifier, app in sign_in_browsers().items()]
    if action == 'open-sign-in':
        return open_sign_in(request['id'])
    if action == 'open-default':
        return open_default_file(request['id'])
    if action == 'scan':
        from path_probe import file_stamp, folder_identity

        result = []
        with os.scandir(request['id']) as stream:
            for item in stream:
                try:
                    info = item.stat(follow_symlinks=False)
                    result.append(dict(name=item.name, path=item.path, directory=item.is_dir(),
                                       size=info.st_size, modified=info.st_mtime, link=item.is_symlink(),
                                       file_stamp=file_stamp(info) if info.st_ino and stat.S_ISREG(info.st_mode) else None,
                                       mounted_folder_stamp=file_stamp(info) if folder_identity(info) else None))
                except FileNotFoundError:
                    continue
                except PermissionError as error:
                    result.append(dict(name=item.name, path=item.path, directory=False,
                                       size=0, modified=0, link=False, error=str(error)))
        return result
    monitor = Gio.VolumeMonitor.get()
    if action == 'directory-size':
        return directory_size(request['id'], monitor)
    if action == 'properties':
        return properties(request['id'], monitor)
    if action == 'list':
        return locations(monitor)
    if action == 'connect-location' and urlsplit(request['id']).scheme in ('dav', 'davs'):
        rows = locations(monitor)
        if path := mounted_webdav_path(request['id'], rows):
            return dict(path=path, mounts=rows)
    login = SmbLogin(credentials) if credentials is not None else None
    if not login:
        gi.require_version('Gtk', '4.0')
        from gi.repository import Gtk
        Gtk.init()
    if action == 'open-with':
        file = Gio.File.new_for_path(request['id'])
        dialog = Gtk.AppChooserDialog.new(None, Gtk.DialogFlags.MODAL, file)
        dialog.get_widget().set_show_all(True)
        chooser_loop = GLib.MainLoop()
        result = {'launched': False}
        def selected(chooser, response):
            if response == Gtk.ResponseType.OK:
                app = chooser.get_app_info()
                try:
                    if app is None:
                        raise RuntimeError('No application selected')
                    if not app.launch([file], None):
                        raise RuntimeError('Application could not be started')
                    result['launched'] = True
                except Exception as error:
                    result['error'] = str(error)
            chooser.destroy()
            chooser_loop.quit()
        dialog.connect('response', selected)
        dialog.present()
        with quiet_application_launch():
            chooser_loop.run()
        if result.get('error'):
            raise RuntimeError(result['error'])
        return result
    operation = login.operation if login else Gtk.MountOperation.new(None)
    loop = GLib.MainLoop()
    errors = []

    def done(source, result, finish):
        try:
            getattr(source, finish)(result)
        except GLib.Error as error:
            if action in ('eject', 'unmount') or not error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.ALREADY_MOUNTED):
                # A dismissed GTK password prompt can report FAILED_HANDLED
                # instead of CANCELLED. Neither proves that credentials failed.
                if (not login and action == 'connect-location' and urlsplit(key).scheme == 'smb' and
                        any(error.matches(Gio.io_error_quark(), code) for code in
                            (Gio.IOErrorEnum.FAILED_HANDLED, Gio.IOErrorEnum.CANCELLED))):
                    errors.append(SmbLoginError('dialog-closed'))
                else:
                    errors.append(login.error_code(error) if login else str(error))
        loop.quit()

    key = request['id']
    volume = None
    if action in ('connect', 'browse-shares', 'connect-location'):
        target = Gio.File.new_for_uri(key)
        target.mount_enclosing_volume(
            Gio.MountMountFlags.NONE, operation, None, done, 'mount_enclosing_volume_finish')
    elif action == 'mount':
        volume = next((v for v in monitor.get_volumes() if identity(v) == key), None)
        if volume is None:
            raise RuntimeError('Volume no longer available')
        if volume.get_mount():
            return locations(monitor)
        volume.mount(Gio.MountMountFlags.NONE, operation, None, done, 'mount_finish')
    elif action in ('eject', 'unmount'):
        target, physical = removal_target(monitor, key)
        method = physical or ('eject_with_operation' if action == 'eject' else 'unmount_with_operation')
        getattr(target, method)(Gio.MountUnmountFlags.NONE, operation, None, done, method + '_finish')
    else:
        raise ValueError('Unknown action')
    loop.run()
    if errors:
        # UDisks can report an already mounted volume as a generic GIO
        # error when the desktop mounted it while this request was pending.
        if volume is not None and volume.get_mount():
            return locations(monitor)
        if isinstance(errors[0], SmbLoginError):
            raise errors[0]
        if login:
            raise SmbLoginError(errors[0])
        raise RuntimeError(errors[0])
    if login and login.rejected:
        raise SmbLoginError('rejected')
    if action == 'browse-shares':
        return smb_shares(target)
    if action == 'connect-location':
        rows = locations(monitor)
        result = dict(path=target.get_path() or mounted_webdav_path(key, rows), mounts=rows)
        if login and not login.used:
            result['existing_smb_login'] = True
        return result
    return locations(monitor)


def file_transfer():
    """Register the selected files until the drag source closes stdin."""
    paths = json.loads(sys.stdin.readline())
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    service = 'org.freedesktop.portal.Documents'
    path = '/org/freedesktop/portal/documents'
    interface = 'org.freedesktop.portal.FileTransfer'

    def call(name, args, signature='()'):
        return bus.call_sync(service, path, interface, name, args, GLib.VariantType.new(signature),
                             Gio.DBusCallFlags.NONE, 1500, None)

    options = GLib.Variant('(a{sv})', ({'autostop': GLib.Variant('b', False)},))
    key, = call('StartTransfer', options, '(s)').unpack()
    try:
        # Session buses limit the number of descriptors per message.
        for index in range(0, len(paths), 12):
            fds = Gio.UnixFDList.new()
            handles = []
            for selected in paths[index:index + 12]:
                before = os.lstat(selected)
                if not (stat.S_ISREG(before.st_mode) or stat.S_ISDIR(before.st_mode)):
                    raise ValueError('Unsupported portal entry')
                fd = os.open(selected, os.O_PATH | os.O_CLOEXEC)
                try:
                    opened = os.fstat(fd)
                    if (opened.st_dev, opened.st_ino, opened.st_mode) != (before.st_dev, before.st_ino, before.st_mode):
                        raise ValueError('Portal entry changed')
                    handles.append(fds.append(fd))
                finally:
                    os.close(fd)
            bus.call_with_unix_fd_list_sync(service, path, interface, 'AddFiles',
                GLib.Variant('(saha{sv})', (key, handles, {})), GLib.VariantType.new('()'),
                Gio.DBusCallFlags.NONE, 1500, fds, None)
        print(key, flush=True)
        sys.stdin.read(1)
    finally:
        call('StopTransfer', GLib.Variant('(s)', (key,)))


if __name__ == '__main__' and sys.argv[1:] == ['file-transfer']:
    try:
        file_transfer()
    except (BrokenPipeError, GLib.Error, OSError, ValueError):
        sys.exit(1)
    sys.exit(0)


if __name__ == '__main__':
    try:
        print(json.dumps({'locations': main()}))
    except SmbLoginError as error:
        print(json.dumps({'smb_error': str(error)}))
        sys.exit(1)
    except Exception as error:
        print(json.dumps({'error': str(error)}))
        sys.exit(1)
