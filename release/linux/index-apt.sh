#!/bin/bash
# Build a fresh, signed, single-suite repository. Never modify a live index.
set -euo pipefail
umask 022
cd "${1:?Expected staging repository root}"
signer=${2:?Expected the fingerprint of the authorised signing key}
[[ $signer =~ ^[A-Fa-f0-9]{40}$ ]]
suite=${3:-noble}
case "$suite" in
  jammy|noble|resolute|bookworm|trixie) ;;
  *) printf 'Unsupported APT suite: %s\n' "$suite" >&2; exit 1 ;;
esac
suite_dir="dists/$suite"
test ! -e "$suite_dir"
index="$suite_dir/main/binary-amd64"
mkdir -p "$index"
apt-ftparchive packages pool > "$index/Packages"
grep -qx 'Package: opencommander' "$index/Packages"
gzip -n -9c "$index/Packages" > "$index/Packages.gz"
apt-ftparchive -o APT::FTPArchive::Release::Origin=OpenCommander \
  -o APT::FTPArchive::Release::Label="OpenCommander Preview" \
  -o APT::FTPArchive::Release::Suite="$suite" -o APT::FTPArchive::Release::Codename="$suite" \
  -o APT::FTPArchive::Release::Architectures=amd64 -o APT::FTPArchive::Release::Components=main \
  release "$suite_dir" > Release.tmp
mv Release.tmp "$suite_dir/Release"
gpg --batch --export-options export-minimal --export "$signer" > opencommander.gpg
test -s opencommander.gpg
gpg --batch --local-user "$signer" --digest-algo SHA256 --clearsign -o "$suite_dir/InRelease" "$suite_dir/Release"
gpg --batch --local-user "$signer" --digest-algo SHA256 --detach-sign -o "$suite_dir/Release.gpg" "$suite_dir/Release"
gpgv --keyring "$PWD/opencommander.gpg" "$suite_dir/InRelease"
