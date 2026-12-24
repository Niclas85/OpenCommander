#!/bin/bash
# Build a fresh, signed, single-suite repository. Never modify a live index.
set -euo pipefail
umask 022
cd "${1:?Expected staging repository root}"
signer=${2:?Expected the fingerprint of the authorised signing key}
[[ $signer =~ ^[A-Fa-f0-9]{40}$ ]]
test ! -e dists
index=dists/noble/main/binary-amd64
mkdir -p "$index"
apt-ftparchive packages pool > "$index/Packages"
grep -qx 'Package: opencommander' "$index/Packages"
gzip -n -9c "$index/Packages" > "$index/Packages.gz"
apt-ftparchive -o APT::FTPArchive::Release::Origin=OpenCommander \
  -o APT::FTPArchive::Release::Label="OpenCommander Preview" \
  -o APT::FTPArchive::Release::Suite=noble -o APT::FTPArchive::Release::Codename=noble \
  -o APT::FTPArchive::Release::Architectures=amd64 -o APT::FTPArchive::Release::Components=main \
  release dists/noble > Release.tmp
mv Release.tmp dists/noble/Release
gpg --batch --export-options export-minimal --export "$signer" > opencommander.gpg
test -s opencommander.gpg
gpg --batch --local-user "$signer" --digest-algo SHA256 --clearsign -o dists/noble/InRelease dists/noble/Release
gpg --batch --local-user "$signer" --digest-algo SHA256 --detach-sign -o dists/noble/Release.gpg dists/noble/Release
gpgv --keyring "$PWD/opencommander.gpg" dists/noble/InRelease
