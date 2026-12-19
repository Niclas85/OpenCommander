"""Build the iCloud and OneDrive helper for a Windows x64 bundle."""
import argparse
from hashlib import file_digest
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
from tempfile import TemporaryDirectory

SOURCE_SHA256 = '68afd7f68c84bd978966feae2116339aa7bf454b39c573910c462e87c3774d5a'
VERSION = 'v1.75.2-opencommander.5'
REPO = Path(__file__).resolve().parents[1]
PATCHES = (REPO / 'ios/rclone-icloud-file-revision-v1.75.2.patch',
           REPO / 'windows/rclone-icloud-session-validation-v1.75.2.patch',
           REPO / 'windows/rclone-onedrive-list-parent-v1.75.2.patch',
           REPO / 'windows/rclone-mount-renewal-v1.75.2.patch')
MAIN = '''package main

import (
    _ "github.com/rclone/rclone/backend/dropbox"
    _ "github.com/rclone/rclone/backend/drive"
    _ "github.com/rclone/rclone/backend/iclouddrive"
    _ "github.com/rclone/rclone/backend/local"
    _ "github.com/rclone/rclone/backend/onedrive"
    "github.com/rclone/rclone/cmd"
    _ "github.com/rclone/rclone/cmd/backend"
    _ "github.com/rclone/rclone/cmd/config"
    _ "github.com/rclone/rclone/cmd/cmount"
    _ "github.com/rclone/rclone/cmd/copy"
    _ "github.com/rclone/rclone/cmd/copyto"
    _ "github.com/rclone/rclone/cmd/deletefile"
    _ "github.com/rclone/rclone/cmd/lsjson"
    _ "github.com/rclone/rclone/cmd/mkdir"
    _ "github.com/rclone/rclone/cmd/move"
    _ "github.com/rclone/rclone/cmd/moveto"
    _ "github.com/rclone/rclone/cmd/obscure"
    _ "github.com/rclone/rclone/cmd/rmdir"
    _ "github.com/rclone/rclone/cmd/version"
)

func main() { cmd.Main() }
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source_archive', type=Path)
    parser.add_argument('output_directory', type=Path)
    parser.add_argument('go', type=Path)
    args = parser.parse_args()
    go = args.go.resolve(strict=True)
    output = args.output_directory.absolute()
    if output.exists() or output.is_symlink():
        raise SystemExit('Choose a new output directory.')
    with args.source_archive.open('rb') as stream:
        if file_digest(stream, 'sha256').hexdigest() != SOURCE_SHA256:
            raise SystemExit('Unexpected rclone v1.75.2 source SHA-256.')
    env = dict(os.environ, CGO_ENABLED='0', GOTOOLCHAIN='local', GOOS='windows', GOARCH='amd64',
               GOENV='off', GOWORK='off', GOFLAGS='', GOAMD64='v1')
    version = subprocess.check_output([go, 'version'], env=env, text=True).split()
    if version[2:] != ['go1.27.4', 'windows/amd64']:
        raise SystemExit('Go 1.27.4 for Windows amd64 is required.')
    with TemporaryDirectory(prefix='icloud-build-', dir=output.parent) as temporary:
        staging = Path(temporary)
        with tarfile.open(args.source_archive, 'r:gz') as archive:
            archive.extractall(staging, filter='data')
        source = staging / 'rclone-1.75.2'
        git_env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(staging))
        for original in PATCHES:
            patch = staging / original.name
            patch.write_bytes(original.read_bytes().replace(b'\r\n', b'\n'))
            options = (['--unidiff-zero'] if any(name in original.name for name in
                       ('mount-renewal', 'icloud-session-validation')) else [])
            subprocess.run(['git', 'apply', *options, '--check', patch], cwd=source, env=git_env, check=True)
            subprocess.run(['git', 'apply', *options, patch], cwd=source, env=git_env, check=True)
        entry = source / 'opencommander_main.go'
        entry.write_text(MAIN, encoding='utf-8', newline='\n')
        result = staging / 'runtime'
        result.mkdir()
        binary = result / 'OpenCommanderCloudRclone.exe'
        subprocess.run([go, 'build', '-tags', 'cmount', '-mod=readonly', '-trimpath', '-buildvcs=false',
                        '-ldflags', f'-s -w -X github.com/rclone/rclone/fs.Version={VERSION}',
                        '-o', binary, entry.name], cwd=source, env=env, check=True)
        observed = subprocess.check_output([binary, 'version'], text=True).splitlines()
        if not observed or observed[0] != 'rclone ' + VERSION:
            raise SystemExit('Built iCloud helper did not report its expected version.')
        licenses = result / 'OpenCommanderCloudRclone-Licenses'
        licenses.mkdir()
        goroot = Path(subprocess.check_output([go, 'env', 'GOROOT'], env=env, text=True).strip())
        shutil.copyfile(source / 'COPYING', licenses / 'rclone.txt')
        for name in ('LICENSE', 'PATENTS'):
            shutil.copyfile(goroot / name, licenses / f'Go-{name}.txt')
        template = '{{if and .Module (not .Module.Main)}}{{.Module.Path}}|{{.Module.Version}}|{{.Module.Dir}}{{end}}'
        modules = subprocess.check_output([go, 'list', '-tags', 'cmount', '-mod=readonly', '-deps', '-f', template, entry.name],
                                          cwd=source, env=env, text=True)
        for row in sorted(set(modules.splitlines()) - {''}):
            module, version, directory = row.split('|', 2)
            notices = [notice for notice in Path(directory).iterdir() if notice.is_file()
                       and notice.name.startswith(('LICENSE', 'COPYING', 'NOTICE', 'PATENTS'))]
            if not notices:
                raise SystemExit(f'No license notice found for {module}@{version}.')
            target = licenses / 'modules' / f'{module}@{version}'
            target.mkdir(parents=True)
            for notice in notices:
                shutil.copyfile(notice, target / notice.name)
        result.rename(output)
    print(output / binary.name)


if __name__ == '__main__':
    main()
