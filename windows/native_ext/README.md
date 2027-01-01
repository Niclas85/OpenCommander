# OpenCommander Ext for Windows x64

Experimental, separately built native file system process. It uses the installed WinFsp 2.1 x64 kernel component and implements ext access in a user-mode process. Neither the mount nor file operations start WSL. This is not a new kernel-mode .sys file. Use trusted, disposable media only until device acceptance has passed.

## Build

Use an x64 Microsoft developer command prompt (MSVC 14.29, SDK 10.0.19041 or newer), Python 3.12 and the standard WinFsp x64 installation. From the repository root:

    python windows/native_ext/build.py windows/build/extnative
    python windows/build.py --native-ext windows/build/extnative

The driver's build script verifies source tarballs by SHA-256 before unpacking selected source files. For an offline build, place the three archives in the build directory or set OC_EXT_CACHE to their folder. When packaging with a separate cache, copy the verified archives to the build directory as well. The opt-in app build includes the executable, driver source, upstream archives and license files. Do not distribute a standalone driver without its corresponding source.

## Use

In Connections choose Linux drives (native). For a single ext file system image select an .img file. Writing is opt-in each time. Leave the mounted drive in both panes, then return to the native dialog to unmount. The controller refuses to exit with the image still mounted.

For physical devices the candidate list uses Windows storage metadata. Linux GPT data alone does not prove the partition is ext. The driver uses a separate elevation request for the selected disk and partition number, locks that partition, checks its unique GPT ID, type and size, then checks the superblock. It never opens a whole physical disk. The device host displays its own confirmation and unmount window. Do not close it forcibly. No automatic repair, formatting or WSL fallback.

The current code requires 512-byte logical sectors and 1, 2 or 4 KiB ext block sizes. Do not use encrypted partitions, LVM, RAID, hibernated Linux installations, untrusted images or a device in use by another OS. Linux ownership and ACLs are not Windows account mappings. Mounting gives the initiating account owner-level access within the limits of the translated mode bits. Some ext feature combinations are refused. On test images 1, 2 and 4 KiB blocks passed. No guarantee of crash recovery or safe use with irreplaceable data.

## QA

    python windows/native_ext/check.py windows/build/extnative OpenCommander-Ubuntu-24.04

Linux tools create 16 MiB test fixtures and independently check the result via e2fsck -fn and debugfs. The Windows driver receives no Linux path and uses Win32 file I/O only. OC_EXT_BLOCK_SIZE selects 1024, 2048 or 4096 bytes (default). Optionally set OC_EXT_FIXTURES to a directory with compressed synthetic ext2.gz, ext3.gz and ext4.gz fixtures. Set OC_EXT_TEST_DIR to direct temporary files to another drive. With these fixtures and the development environment run:

    python -m pytest windows/tests/test_native_ext.py

make_test_disk.py accepts an output directory and the test ext4.gz. It writes a unique 20 MiB GPT VHD without attaching it. A Windows administrator must attach it for actual device acceptance. Match the disk number and exact partition GUID printed by the script. Never substitute an existing data partition. Test the detached VHD independently before considering a physical-media release.

## Source and license

The driver in this directory is GPL-2.0-or-later, separate from the MIT Qt application. The build adapts [Ext4Windows](https://github.com/Mateuscruz19/Ext4Windows/tree/e49edd511b062d961dee9a7b5d2b5e2802ea46ba) callbacks by Mateus Cruz, uses [lwext4](https://github.com/Mateuscruz19/lwext4/tree/5b38dee8a8d97abc48c155ba8fc8aa714e458413) and links to [WinFsp](https://github.com/winfsp/winfsp/tree/bcc52225ec7e6a9f5c889b5cdb8051adf41c4b91). See the original licenses and per-file notices in the pinned sources. Changes on 2027-01-01 include Windows account ACLs, device validation and bounded I/O, file cache flushing, busy checks and the host process lifecycle. No upstream installer, automatic updates or server component is included.

[WinFsp - Windows File System Proxy](https://github.com/winfsp/winfsp), Copyright (C) Bill Zissimopoulos.
