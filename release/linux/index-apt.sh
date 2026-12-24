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
architecture=${4:-amd64}
case "$architecture" in
    amd64|arm64) ;;
    *) printf 'Unsupported index architecture: %s\n' "$architecture" >&2; exit 1 ;;
esac
suite_dir="dists/$suite"
index="$suite_dir/main/binary-$architecture"
test ! -e "$suite_dir/Release"
test ! -e "$index"
mkdir -p "$index"
apt-ftparchive packages pool | awk -v arch="$architecture" '
    BEGIN { RS=""; FS="\n"; ORS="\n\n" }
    { for (i=1;i<=NF;i++) if ($i == "Architecture: " arch || $i == "Architecture: all") { print; break } }
' > "$index/Packages"
grep -qx 'Package: opencommander' "$index/Packages"
gzip -n -9c "$index/Packages" > "$index/Packages.gz"
architectures=
for candidate in amd64 arm64; do
    candidate_index="$suite_dir/main/binary-$candidate"
    if [[ -d $candidate_index ]]; then
        cmp "$candidate_index/Packages" <(gzip -cd "$candidate_index/Packages.gz")
        architectures="${architectures:+$architectures }$candidate"
    fi
done
apt-ftparchive -o APT::FTPArchive::Release::Origin=OpenCommander \
  -o APT::FTPArchive::Release::Label="OpenCommander Preview" \
  -o APT::FTPArchive::Release::Suite="$suite" -o APT::FTPArchive::Release::Codename="$suite" \
  -o APT::FTPArchive::Release::Architectures="$architectures" -o APT::FTPArchive::Release::Components=main \
  release "$suite_dir" > Release.tmp
mv Release.tmp "$suite_dir/Release"
gpg --batch --export-options export-minimal --export "$signer" > opencommander.gpg
test -s opencommander.gpg
gpg --batch --local-user "$signer" --digest-algo SHA256 --clearsign -o "$suite_dir/InRelease" "$suite_dir/Release"
gpg --batch --local-user "$signer" --digest-algo SHA256 --detach-sign -o "$suite_dir/Release.gpg" "$suite_dir/Release"
gpgv --keyring "$PWD/opencommander.gpg" "$suite_dir/InRelease"
