"""Shared OpenCommander desktop for Linux and Windows."""
from .platform_support import initialize
initialize()
import sys
__version__ = "0.3.25rc23" if sys.platform == "win32" else "0.3.25rc14"
