"""Keep X11 file-drop acknowledgements separate from queued file moves."""

import ctypes

from PySide6.QtCore import QAbstractNativeEventFilter


class ClientMessage(ctypes.Structure):
    # xcb_client_message_event_t payload, in the connection's byte order.
    _fields_ = [('response_type', ctypes.c_uint8), ('format', ctypes.c_uint8),
                ('sequence', ctypes.c_uint16), ('window', ctypes.c_uint32),
                ('type', ctypes.c_uint32), ('data', ctypes.c_uint32 * 5)]


def x11_drop_atoms(application):
    try:
        display = int(application.nativeInterface().display())
        if not display:
            return None
        atom = ctypes.CDLL('libX11.so.6').XInternAtom
        atom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
        atom.restype = ctypes.c_ulong
        return tuple(atom(display, name, 0) for name in
                     (b'XdndPosition', b'XdndActionMove', b'XdndActionCopy'))
    except (AttributeError, OSError, TypeError):
        return None


class X11DropFilter(QAbstractNativeEventFilter):
    def __init__(self, window, atoms):
        super().__init__()
        self.window = int(window.winId())
        self.position, self.move, self.copy = atoms

    def nativeEventFilter(self, event_type, message):
        if event_type == b'xcb_generic_event_t' and int(message):
            event = ClientMessage.from_address(int(message))
            # XCB_CLIENT_MESSAGE is 33. SendEvent sets the high bit.
            if ((event.response_type & 0x7f) == 33 and event.format == 32 and event.window == self.window
                    and event.type == self.position and event.data[4] == self.move):
                # XDND permits a Copy fallback. The Qt file handlers still
                # validate the MIME data and choose the requested operation.
                event.data[4] = self.copy
        return False, 0


def install_x11_drop_filter(application, window):
    if application.platformName() != 'xcb' or not (atoms := x11_drop_atoms(application)):
        return None
    handler = X11DropFilter(window, atoms)
    application.installNativeEventFilter(handler)
    return handler
