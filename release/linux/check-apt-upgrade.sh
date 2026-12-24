#!/bin/bash
set -euo pipefail

suite=${1:?Expected the APT suite}
published=${2:?Expected the published APT commit}
candidate=${3:?Expected the staged APT commit}
[[ $suite == jammy || $suite == bookworm ]]
[[ $published =~ ^[a-f0-9]{40}$ && $candidate =~ ^[a-f0-9]{40}$ ]]
export DEBIAN_FRONTEND=noninteractive
test "$(dpkg --print-architecture)" = arm64
. /etc/os-release
test "$VERSION_CODENAME" = "$suite"
cat /etc/os-release

origin=https://raw.githubusercontent.com/Niclas85/OpenCommander
initial=80d23e43205f070ed73a931ebe52830808f3fdfe
key=/etc/apt/keyrings/opencommander.gpg
source_list=/etc/apt/sources.list.d/opencommander.list
app_packages=(opencommander opencommander-qt)

apt-get update --error-on=any
apt-get install -y --no-install-recommends ca-certificates curl xvfb x11-utils openbox xdotool xclip
# Keep the app's own documentation even in container images that omit it.
cat > /etc/dpkg/dpkg.cfg.d/zz-opencommander-docs <<'DPKG'
path-include=/usr/share/doc/opencommander
path-include=/usr/share/doc/opencommander/*
path-include=/usr/share/doc/opencommander-qt
path-include=/usr/share/doc/opencommander-qt/*
DPKG
install -d /etc/apt/keyrings
curl -fsSL "$origin/$published/opencommander.gpg" -o "$key"
printf '%s  %s\n' 632f297a8836110a21c0f788a3bd13bc98e43f1139a941855c404e47839e9754 "$key" | sha256sum -c -

use_source() {
    printf 'deb [arch=arm64 signed-by=%s] %s/%s %s main\n' "$key" "$origin" "$1" "$suite" > "$source_list"
    apt-get update --error-on=any
}

package_set() {
    for package in "${app_packages[@]}"; do
        local version digest
        version=$(apt-cache policy "$package" | awk '$1=="Candidate:"{print $2}')
        test -n "$version" && test "$version" != '(none)'
        digest=$(apt-cache show "$package=$version" | awk '$1=="SHA256:"{print $2}')
        [[ $digest =~ ^[a-f0-9]{64}$ ]]
        printf '%s %s %s\n' "$package" "$version" "$digest"
    done
}

common_version() {
    awk 'NR==1{version=$2} $2!=version{exit 1} END{if(NR!=2)exit 1; print version}' "$1"
}

verify_installed() {
    for package in "${app_packages[@]}"; do
        test "$(dpkg-query -W -f='${Version}/${Architecture}' "$package")" = "$1/arm64"
        dpkg-query -W -f='${Package} ${Version} ${Architecture}\n' "$package"
    done
}

use_source "$published"
package_set > /qa/published-packages.txt
public_version=$(common_version /qa/published-packages.txt)

use_source "$candidate"
package_set > /qa/candidate-packages.txt
candidate_version=$(common_version /qa/candidate-packages.txt)
dpkg --compare-versions "$candidate_version" ge "$public_version"

baseline=$published
if [[ $candidate_version == "$public_version" ]]; then
    # Unchanged ARM64 packages still get an upgrade test from the last
    # preview release before WebP support. Reject changing bytes in place.
    cmp /qa/published-packages.txt /qa/candidate-packages.txt
    baseline=$initial
fi
printf 'Suite: %s\nPublished: %s\nBaseline: %s\nCandidate: %s\n' \
    "$suite" "$published" "$baseline" "$candidate" | tee /qa/commits.txt

use_source "$baseline"
package_set > /qa/baseline-packages.txt
old_version=$(common_version /qa/baseline-packages.txt)
dpkg --compare-versions "$candidate_version" gt "$old_version"
apt-get install -y --no-install-recommends "opencommander=$old_version" "opencommander-qt=$old_version"
verify_installed "$old_version"

useradd -m tester
chown tester /qa
runuser -u tester -- bash /test/check-apt-desktop.sh before

use_source "$candidate"
apt-cache policy "${app_packages[@]}" | tee /qa/apt-policy.txt
grep -F "$origin/$candidate" /qa/apt-policy.txt
apt-get -y --no-install-recommends --only-upgrade install "${app_packages[@]}"
verify_installed "$candidate_version"
verification=$(dpkg --verify "${app_packages[@]}")
if [[ -n $verification ]]; then
    printf '%s\n' "$verification" >&2
    exit 1
fi
runuser -u tester -- bash /test/check-apt-desktop.sh after
