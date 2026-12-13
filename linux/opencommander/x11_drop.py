"""Keep X11 file-drop acknowledgements separate from queued file moves."""

import ctypes


class ClientMessage(ctypes.Structure):
    # xcb_client_message_event_t payload, in the connection's byte order.
    _fields_ = [('response_type', ctypes.c_uint8), ('format', ctypes.c_uint8),
                ('sequence', ctypes.c_uint16), ('window', ctypes.c_uint32),
                ('type', ctypes.c_uint32), ('data', ctypes.c_uint32 * 5)]


def x11_drop_atoms(application):
    if application.platformName() != 'xcb':
        return None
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


def negotiate_copy(message, atoms):
    position, move, copy = atoms
    event = ClientMessage.from_address(int(message))
    # XCB_CLIENT_MESSAGE is 33. SendEvent sets the high bit.
    if (event.response_type & 0x7f) == 33 and event.format == 32 and event.type == position:
        if event.data[4] == move:
            # The XDND target may fall back to Copy. Present that action to
            # Qt, which otherwise refuses it on a Move-only GTK offer. Qt
            # still checks the actual modifier, MIME data and drop location.
            event.data[4] = copy
