"""Keep a Linux browser sign-in backend tied to the GUI that started it."""
import ctypes
import os
import signal
import sys


PR_SET_PDEATHSIG = 1


def main():
    parent = int(sys.argv[1])
    command = sys.argv[2:]
    # Set the signal after exec in this helper. Running Python in a threaded
    # GUI's pre-exec hook can deadlock before the child executable starts.
    prctl = ctypes.CDLL(None, use_errno=True).prctl
    prctl.argtypes = [ctypes.c_int] + [ctypes.c_ulong] * 4
    if prctl(PR_SET_PDEATHSIG, signal.SIGKILL, 0, 0, 0) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    if os.getppid() != parent:
        return 1  # The GUI exited before registration.
    os.execvp(command[0], command)


if __name__ == '__main__':
    raise SystemExit(main())
