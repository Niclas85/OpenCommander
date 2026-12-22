# Qt Wayland runtime for the Linux package

Use the QtBase archive pinned in `runtime-source-manifest.json` and the Qt directory from the project's PySide6 6.11.2 wheel. Build on Ubuntu with a C++ compiler, CMake, Ninja, Wayland, xkbcommon, EGL, libdrm, Vulkan headers, Fontconfig and FreeType development libraries. You can supply an extracted private dependency prefix with `--sysroot`.

```sh
python3 release/linux/qt-wayland/build-runtime.py \
  "$QTBASE_ARCHIVE" "$QT_WORK_DIR" "$PYSIDE_QT_DIR" "$WAYLAND_RUNTIME"
OPENCOMMANDER_QT_WAYLAND_RUNTIME="$WAYLAND_RUNTIME" sh linux/build.sh
```

The first command verifies the source archive and ordered patches, then builds the three Wayland modules. Use a fresh work directory or a private directory already prepared with this recipe. The package build checks the runtime files and the original wheel modules before replacement. It includes the patches, matching Qt source reference and module checksums in `docs/qt-wayland`.
