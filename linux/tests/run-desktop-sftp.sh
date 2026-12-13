#!/bin/bash
# Invoked on the disposable Linux CI runner as the ordinary runner user.
set -euo pipefail

program=$(realpath "$1")
archive=$(realpath "$2")
output=$(realpath -m "$3")
driver=$(dirname "$(realpath "$0")")
mkdir -p "$output"
fixture=$(sudo -n mktemp -d /var/lib/opencommander-qa.XXXXXX)
client_created=false
server_created=false

cleanup() {
    if sudo -n test -s "$fixture/server.pid"; then
        sudo -n kill "$(sudo -n cat "$fixture/server.pid")" 2>/dev/null || true
    fi
    if sudo -n test -d "$fixture/report"; then
        sudo -n cp -a "$fixture/report/." "$output/"
    fi
    if sudo -n test -f "$fixture/server.log"; then
        sudo -n install -m 0644 "$fixture/server.log" "$output/sshd.log"
    fi
    if "$client_created"; then sudo -n userdel ocqa-client; fi
    if "$server_created"; then sudo -n userdel ocqa-sftp; fi
    sudo -n rm -rf --one-file-system -- "$fixture"
}
trap cleanup EXIT

sudo -n chmod 0755 "$fixture"
sudo -n useradd -m -d "$fixture/client" -s /usr/sbin/nologin ocqa-client
client_created=true
sudo -n useradd -M -d /data -s /usr/sbin/nologin ocqa-sftp
server_created=true
sudo -n install -d -o ocqa-client -m 0755 "$fixture/report"
sudo -n install -d -m 0755 "$fixture/bin" "$fixture/sftp-root" /run/sshd
sudo -n install -d -o ocqa-sftp -m 0755 "$fixture/sftp-root/data"
sudo -n install -m 0755 "$(command -v rclone)" "$fixture/bin/rclone"
sudo -n install -m 0644 "$driver"/{desktop_sftp,desktop_acceptance,desktop_drag}.py "$fixture/"
sudo -n chmod 0755 "$(dirname "$(dirname "$program")")"
if [[ ! -c /dev/fuse ]]; then sudo -n modprobe fuse; fi
test -c /dev/fuse

secret=$(openssl rand -hex 16)
printf 'ocqa-sftp:%s\n' "$secret" | sudo -n chpasswd
sudo -n install -o ocqa-client -m 0600 /dev/null "$fixture/password"
printf '%s\n' "$secret" | sudo -n tee "$fixture/password" >/dev/null
unset secret
printf 'OpenCommander SFTP download fixture\n' | sudo -n tee "$fixture/sftp-root/data/Download test.txt" >/dev/null
sudo -n chmod 0644 "$fixture/sftp-root/data/Download test.txt"
sha256sum "$archive" | cut -d ' ' -f 1 | sudo -n tee "$fixture/package-sha256" >/dev/null
sudo -n ssh-keygen -q -t ed25519 -N '' -f "$fixture/host-key"
ssh-keygen -lf "$fixture/host-key.pub" -E sha256 | cut -d ' ' -f 2 | \
    sudo -n tee "$fixture/fingerprint" >/dev/null
port=$(/usr/bin/python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
printf '%s\n' "$port" | sudo -n tee "$fixture/port" >/dev/null
sudo -n chmod 0644 "$fixture/package-sha256" "$fixture/fingerprint" "$fixture/port"

sudo -n tee "$fixture/sshd.conf" >/dev/null <<EOF
AddressFamily inet
ListenAddress 127.0.0.1
Port $port
HostKey $fixture/host-key
PidFile $fixture/server.pid
UsePAM no
PermitRootLogin no
AllowUsers ocqa-sftp
ChrootDirectory $fixture/sftp-root
ForceCommand internal-sftp -d /data
DisableForwarding yes
PermitTTY no
KbdInteractiveAuthentication no
PasswordAuthentication yes
PubkeyAuthentication no
Subsystem sftp internal-sftp
EOF
sudo -n /usr/sbin/sshd -t -f "$fixture/sshd.conf"
sudo -n /usr/sbin/sshd -f "$fixture/sshd.conf" -E "$fixture/server.log"
ssh-keyscan -T 3 -p "$port" -t ed25519 127.0.0.1 >/dev/null 2>&1

cd "$fixture"
sudo -n -H -u ocqa-client env PATH="$fixture/bin:/usr/bin:/bin" LANG=C.UTF-8 \
    xvfb-run -a --server-args='-screen 0 1640x900x24' dbus-run-session -- \
    /usr/bin/python3 "$fixture/desktop_sftp.py" "$program" "$fixture" "$fixture/report"
