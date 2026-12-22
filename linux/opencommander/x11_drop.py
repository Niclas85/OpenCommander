"""Keep X11 copy acknowledgements and selection replies scoped to file drags."""

from contextlib import suppress
import ctypes
import json
from pathlib import Path
import select
import subprocess

from PySide6.QtCore import QAbstractNativeEventFilter

from .platform_support import host_environment


class ClientMessage(ctypes.Structure):
    # xcb_client_message_event_t payload, in the connection's byte order.
    _fields_ = [('response_type', ctypes.c_uint8), ('format', ctypes.c_uint8),
                ('sequence', ctypes.c_uint16), ('window', ctypes.c_uint32),
                ('type', ctypes.c_uint32), ('data', ctypes.c_uint32 * 5)]


class SelectionRequest(ctypes.Structure):
    _fields_ = [('response_type', ctypes.c_uint8), ('pad', ctypes.c_uint8),
                ('sequence', ctypes.c_uint16), ('time', ctypes.c_uint32), ('owner', ctypes.c_uint32),
                ('requestor', ctypes.c_uint32), ('selection', ctypes.c_uint32),
                ('target', ctypes.c_uint32), ('property', ctypes.c_uint32)]


class SelectionNotify(ctypes.Structure):
    _fields_ = [('response_type', ctypes.c_uint8), ('pad', ctypes.c_uint8),
                ('sequence', ctypes.c_uint16), ('time', ctypes.c_uint32),
                ('requestor', ctypes.c_uint32), ('selection', ctypes.c_uint32),
                ('target', ctypes.c_uint32), ('property', ctypes.c_uint32),
                ('unused', ctypes.c_uint32 * 2)]


class ReplyHeader(ctypes.Structure):
    _fields_ = [('response_type', ctypes.c_uint8), ('detail', ctypes.c_uint8),
                ('sequence', ctypes.c_uint16), ('length', ctypes.c_uint32)]


class WindowReply(ReplyHeader):
    # First value of GetSelectionOwner (owner) or QueryTree (root).
    _fields_ = [('window', ctypes.c_uint32)]


class PointerReply(ReplyHeader):
    _fields_ = [('root', ctypes.c_uint32), ('child', ctypes.c_uint32)]


class PropertyReply(ReplyHeader):
    _fields_ = [('type', ctypes.c_uint32), ('bytes_after', ctypes.c_uint32),
                ('value_length', ctypes.c_uint32)]


class ResourceClient(ctypes.Structure):
    _fields_ = [('base', ctypes.c_uint32), ('mask', ctypes.c_uint32)]


class Cookie(ctypes.Structure):
    _fields_ = [('sequence', ctypes.c_uint)]


def x11_drop_atoms(application, names):
    try:
        display = int(application.nativeInterface().display())
        if not display:
            return None
        atom = ctypes.CDLL('libX11.so.6').XInternAtom
        atom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
        atom.restype = ctypes.c_ulong
        return tuple(atom(display, name, 0) for name in names)
    except (AttributeError, OSError, TypeError):
        return None


def bind(library, name, result, *arguments):
    function = getattr(library, name)
    function.argtypes = arguments
    function.restype = result
    return function


FILE_TRANSFER_MIME = 'application/vnd.portal.filetransfer'


def start_file_transfer(mime, paths):
    """Offer a read-only portal transfer alongside the existing file URLs."""
    command = ['/usr/bin/python3', str(Path(__file__).with_name('gio_bridge.py')), 'file-transfer']
    process = None
    try:
        process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL, text=True, env=host_environment())
        process.stdin.write(json.dumps([str(path) for path in paths]) + '\n')
        process.stdin.flush()
        if select.select([process.stdout], [], [], 2.5)[0]:
            key = process.stdout.readline().strip()
            if key:
                mime.setData(FILE_TRANSFER_MIME, key.encode())
                return process
    except OSError:
        pass
    if process is not None:
        close_file_transfer(process)
    return None


def close_file_transfer(process):
    with suppress(OSError):
        process.stdin.close()
    process.stdout.close()
    process.poll()


class X11FileSelection:
    def __init__(self, application, window):
        self.connection = int(application.nativeInterface().connection())
        if not self.connection:
            raise ValueError('X11 connection unavailable')
        self.selection, self.aware, uri, portal = x11_drop_atoms(
            application, (b'XdndSelection', b'XdndAware', b'text/uri-list', FILE_TRANSFER_MIME.encode()))
        self.mime_types = {uri: 'text/uri-list', portal: FILE_TRANSFER_MIME}
        self.window = window
        xcb = ctypes.CDLL('libxcb.so.1')
        xres = ctypes.CDLL('libxcb-res.so.0')
        self.free = bind(ctypes.CDLL(None), 'free', None, ctypes.c_void_p)
        pointer, word, byte = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint8
        self.query_tree = self.query(xcb, 'xcb_query_tree', WindowReply, word)
        self.query_pointer = self.query(xcb, 'xcb_query_pointer', PointerReply, word)
        self.selection_owner = self.query(xcb, 'xcb_get_selection_owner', WindowReply, word)
        self.property = self.query(xcb, 'xcb_get_property', PropertyReply, byte, word, word, word, word, word)
        self.query_clients = self.query(xres, 'xcb_res_query_clients', ReplyHeader)
        self.client_list = bind(xres, 'xcb_res_query_clients_clients', ctypes.POINTER(ResourceClient), pointer)
        self.client_count = bind(xres, 'xcb_res_query_clients_clients_length', ctypes.c_int, pointer)
        self.max_request = bind(xcb, 'xcb_get_maximum_request_length', word, pointer)
        self.change_property = bind(xcb, 'xcb_change_property_checked', Cookie,
                                    pointer, byte, word, word, word, byte, word, ctypes.c_char_p)
        self.send_event = bind(xcb, 'xcb_send_event_checked', Cookie, pointer, byte, word, word, pointer)
        self.request_error = bind(xcb, 'xcb_request_check', pointer, pointer, Cookie)

    def query(self, library, name, layout, *arguments):
        request = bind(library, name, Cookie, ctypes.c_void_p, *arguments)
        reply = bind(library, name + '_reply', ctypes.POINTER(layout),
                     ctypes.c_void_p, Cookie, ctypes.c_void_p)
        return lambda *values: reply(self.connection, request(self.connection, *values), None)

    def read(self, reply, field):
        if not reply:
            return 0
        try:
            if isinstance(reply.contents, PointerReply) and not reply.contents.detail:
                return 0  # The pointer is on a different X screen.
            return getattr(reply.contents, field)
        finally:
            self.free(reply)

    def resource_owner(self, window):
        reply = self.query_clients()
        if not reply:
            return None
        try:
            clients = self.client_list(reply)
            return next(((client.base, client.mask)
                         for client in clients[:self.client_count(reply)]
                         if (window & ~client.mask) == client.base), None)
        finally:
            self.free(reply)

    def pointer_over_drop_target(self, requestor):
        client = self.resource_owner(requestor)
        if client is None:
            return False
        base, mask = client
        source_window = int(self.window.winId())
        if (source_window & ~mask) == base:
            return False
        window = self.read(self.query_tree(source_window), 'window')
        target = False
        for _ in range(32):
            if not window:
                return target
            if window != requestor and (window & ~mask) == base:
                # The hidden GTK selection window and the drop window share
                # an X server client, even though neither is an ancestor of the other.
                target = target or bool(self.read(self.property(0, window, self.aware, 0, 0, 1), 'value_length'))
            window = self.read(self.query_pointer(window), 'child')
        return False

    def send_checked(self, cookie):
        error = self.request_error(self.connection, cookie)
        if error:
            self.free(error)
        return not error

    def handle_request(self, event):
        # GTK may request file data from a hidden window without passing the
        # drag timestamp. Reply only to the client of the window under the
        # pointer, while this application's normal file drag still owns XDND.
        drag = getattr(self.window, 'native_file_drag', None)
        mime_type = self.mime_types.get(event.target)
        if (drag is None or event.time or event.selection != self.selection
                or mime_type is None or not drag['mime'].hasFormat(mime_type) or not event.property
                or self.read(self.selection_owner(self.selection), 'window') != event.owner
                or not self.pointer_over_drop_target(event.requestor)):
            return False
        data = bytes(drag['mime'].data(mime_type))
        if not data or len(data) + 32 > 4 * self.max_request(self.connection):
            return False
        if not self.send_checked(self.change_property(self.connection, 0, event.requestor, event.property,
                                                      event.target, 8, len(data), data)):
            return False
        reply = SelectionNotify(response_type=31, time=event.time, requestor=event.requestor,
                                selection=event.selection, target=event.target, property=event.property)
        return self.send_checked(self.send_event(self.connection, 0, event.requestor, 0, ctypes.byref(reply)))


class X11DropFilter(QAbstractNativeEventFilter):
    def __init__(self, window, atoms, selection):
        super().__init__()
        self.window = int(window.winId())
        self.position, self.move, self.copy = atoms
        self.selection = selection

    def nativeEventFilter(self, event_type, message):
        if event_type == b'xcb_generic_event_t' and int(message):
            event = ClientMessage.from_address(int(message))
            if event.response_type == 30 and self.selection is not None:
                handled = self.selection.handle_request(SelectionRequest.from_address(int(message)))
                if handled:
                    return True, 0
            # XCB_CLIENT_MESSAGE is 33. SendEvent sets the high bit.
            if ((event.response_type & 0x7f) == 33 and event.format == 32 and event.window == self.window
                    and event.type == self.position and event.data[4] == self.move):
                # XDND permits a Copy fallback. The Qt file handlers still
                # validate the MIME data and choose the requested operation.
                event.data[4] = self.copy
        return False, 0


def install_x11_drop_filter(application, window):
    names = (b'XdndPosition', b'XdndActionMove', b'XdndActionCopy')
    if application.platformName() != 'xcb' or not (atoms := x11_drop_atoms(application, names)):
        return None
    try:
        selection = X11FileSelection(application, window)
    except (AttributeError, OSError, TypeError, ValueError):
        selection = None
    handler = X11DropFilter(window, atoms, selection)
    application.installNativeEventFilter(handler)
    return handler
