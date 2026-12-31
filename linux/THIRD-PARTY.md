# Linux distribution components

OpenCommander application source is MIT-licensed; see the repository LICENSE.
The desktop uses dynamically linked PySide6 Essentials + Addons / Qt 6.11.2 and
Shiboken6 6.11.2. Their wheel metadata declares
`LGPL-3.0-only OR GPL-2.0-only OR GPL-3.0-only`.
LGPL-3.0 and its referenced GPL-3.0 text are included under `licenses/`.

Upstream source, license notices and build information:

- Qt for Python: https://code.qt.io/pyside/pyside-setup.git/tree/?h=6.11.2
- Qt: https://code.qt.io/qt/qtbase.git/tree/?h=v6.11.2
- Python: https://www.python.org/downloads/source/
- PyInstaller (build tooling): https://github.com/pyinstaller/pyinstaller

The portable build uses PyInstaller's directory layout. Python and Qt libraries
remain separate in `_internal`; it does not use a one-file encrypted or sealed
bundle. The Python sources and pinned dependency requirements are also shipped
so the application can be run or rebuilt with alternative compatible libraries.
PyInstaller's bundled dependency metadata/license files are retained. No NTFS
engine or macOS extension is included in the Linux package.

The Ubuntu 24.04 portable package includes X11 helpers from the configured
Ubuntu repository. Copyright and permission notices accompany each package
under `licenses/<package>-copyright`. The Ubuntu source packages are
[`xcb-util-cursor`](https://launchpad.net/ubuntu/+source/xcb-util-cursor),
[`xcb-util-wm`](https://launchpad.net/ubuntu/+source/xcb-util-wm),
[`xcb-util-keysyms`](https://launchpad.net/ubuntu/+source/xcb-util-keysyms),
[`libxcb`](https://launchpad.net/ubuntu/+source/libxcb),
[`libxkbcommon`](https://launchpad.net/ubuntu/+source/libxkbcommon),
[`xcb-util-image`](https://launchpad.net/ubuntu/+source/xcb-util-image),
[`xcb-util-renderutil`](https://launchpad.net/ubuntu/+source/xcb-util-renderutil)
and [`xcb-util`](https://launchpad.net/ubuntu/+source/xcb-util).

The Jammy ARM64 compatibility build uses PySide6 and Qt 6.8.0.2 with
the WebP plugin from Ubuntu's
[`qt6-imageformats` source package version 6.2.4-1](https://launchpad.net/ubuntu/+source/qt6-imageformats/6.2.4-1).
Its copyright notice is included in the distribution. The plugin links to
the system WebP libraries so Ubuntu and Debian can update the decoder.

Qt Multimedia uses the dynamically linked FFmpeg libraries supplied by the Qt wheel.
Video thumbnail generation optionally calls the separately installed system ffmpeg;
that executable is not included in the portable package.

Qt Multimedia source: https://code.qt.io/qt/qtmultimedia.git/tree/?h=v6.11.2
FFmpeg upstream source: https://ffmpeg.org/releases/
LGPL-2.1 and GPL-2.0 license texts are also included under `licenses/`.

The desktop PDF viewer uses Qt PDF and Qt PDF Widgets from the PySide6
Addons wheel. Qt PDF includes PDFium and its associated components.
See [Qt PDF licensing and bundled notices](https://doc.qt.io/qt-6/qtpdf-licensing.html)
and the [matching Qt source](https://code.qt.io/cgit/qt/qtwebengine.git/tree/src/pdf?h=v6.11.2).

Online account setup may download an app-private rclone executable from the official
HTTPS release server after SHA-256 verification. rclone is MIT-licensed; its release
README is retained beside the executable. System rclone is not replaced.
Source and license: https://github.com/rclone/rclone and https://rclone.org/licence/

Archive reading uses libarchive-c 5.3 (CC0) and dynamically linked libarchive
(BSD and upstream component notices). The portable Ubuntu build includes
libarchive.so.13 and its collected runtime dependencies. Installed Ubuntu package
copyright notices are copied to licenses/*-copyright; the libarchive-c wheel
license metadata is retained. Source: https://github.com/Changaco/python-libarchive-c
and https://github.com/libarchive/libarchive; distribution source packages can
be obtained with apt source for the corresponding installed library packages.
The tiny RAR regression fixture derives from libarchive v3.7.2 (see tests/fixtures/README.md).

DrawCompare uses [NumPy 2.2.6](https://github.com/numpy/numpy/tree/v2.2.6)
for raster operations and [ezdxf 1.4.5](https://github.com/mozman/ezdxf)
for reading DXF geometry. NumPy is BSD-3-Clause and ezdxf is MIT. The
binary distribution retains the wheels' license metadata and uses Qt PDF,
Qt SVG, and the Qt JPEG, PNG, and TIFF decoders.
