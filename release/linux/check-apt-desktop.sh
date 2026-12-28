#!/bin/bash
set -euo pipefail
mode=$1
# Older public packages predate the Secret Service dependency.
if [[ $mode == after && $(dpkg-query -W -f='${Depends}' opencommander) == *gir1.2-secret-1* ]]; then
    test -x /usr/lib/opencommander/_internal/opencommander/secret_bridge.py
    /usr/bin/python3 -I - <<'PY'
import gi
gi.require_version('Secret', '1')
from gi.repository import Secret
assert callable(Secret.password_store_sync) and callable(Secret.password_lookup_sync)
PY
fi
export LC_ALL=C.UTF-8 DISPLAY=:93 QT_QPA_PLATFORM=xcb
XDG_RUNTIME_DIR=$(mktemp -d)
export XDG_RUNTIME_DIR
xpid= wmpid= app=
trap 'for pid in "$app" "$wmpid" "$xpid"; do if [[ $pid ]]; then kill "$pid" 2>/dev/null || :; fi; done; rm -rf "$XDG_RUNTIME_DIR"' EXIT
Xvfb :93 -screen 0 1440x900x24 -nolisten tcp >"/qa/xvfb-$mode.log" 2>&1 &
xpid=$!
for i in $(seq 1 40); do xdpyinfo >/dev/null 2>&1 && break; sleep .15; done
xdpyinfo >/dev/null
openbox >"/qa/openbox-$mode.log" 2>&1 &
wmpid=$!
for i in $(seq 1 40); do
    xprop -root _NET_SUPPORTING_WM_CHECK | grep -q 'window id' && break
    sleep .15
done
profile=/qa/profile
config=$profile/settings.ini
start_app() {
    /usr/bin/opencommander --state-dir "$profile" "$@" >"/qa/app-$mode.log" 2>&1 &
    app=$!
    window=$(timeout 18 xdotool search --sync --onlyvisible --name '^OpenCommander · Linux [0-9]' | head -n1)
    test -n "$window"
    xdotool windowactivate --sync "$window"
    xwininfo -id "$window" >"/qa/window-$mode.txt"
    grep -q 'Map State: IsViewable' "/qa/window-$mode.txt"
}
stop_app() {
    xdotool windowactivate --sync "$window"
    xdotool key alt+F4
    for i in $(seq 1 65); do
        if ! kill -0 "$app" 2>/dev/null; then break; fi
        sleep .15
    done
    if kill -0 "$app" 2>/dev/null; then echo "Normal close timed out" >&2; exit 1; fi
    wait "$app"
    app=
}
read_location() {
    xdotool key --clearmodifiers ctrl+l ctrl+a ctrl+c
    sleep .2
    local value
    value=$(timeout 3 xclip -selection clipboard -o)
    case "$value" in
        file://*) value=${value#file://} ;;
    esac
    printf '%s\n' "${value%/}"
}
settings_subset() {
    grep -E '^(default_manager_prompted|hidden|pane1|pane2)=' "$config" | sort
}
if [[ $mode = before ]]; then
    mkdir -p /qa/{left,right,chosen}
    touch /qa/chosen/.synthetic-hidden
    start_app --left /qa/left --right /qa/right
    prompt=$(timeout 10 xdotool search --sync --onlyvisible --name '^Default file manager$' | head -n1)
    xdotool windowactivate --sync "$prompt" key Return
    xdotool windowactivate --sync "$window"
    xdotool key --clearmodifiers ctrl+l
    xdotool type --clearmodifiers -- /qa/chosen
    xdotool key Return
    sleep 1
    test "$(read_location)" = /qa/chosen
    xdotool key Escape
    xdotool key --clearmodifiers ctrl+h
    stop_app
    settings_subset > /qa/settings-before.txt
    grep -Fx 'hidden=true' /qa/settings-before.txt
    grep -Fx 'pane1=/qa/chosen' /qa/settings-before.txt
    grep -Fx 'pane2=/qa/right' /qa/settings-before.txt
    grep -Fx 'default_manager_prompted=true' /qa/settings-before.txt
    echo 'PASS: previous version saved GUI preferences and both pane locations on normal close'
else
    start_app
    sleep 1
    test "$(read_location)" = /qa/chosen
    xdotool key Escape
    settings_subset > /qa/settings-after-start.txt
    cmp /qa/settings-before.txt /qa/settings-after-start.txt
    xdotool key --clearmodifiers ctrl+h
    stop_app
    grep -Fx 'hidden=false' "$config"
    mode=restore
    start_app
    xdotool key --clearmodifiers ctrl+h
    stop_app
    settings_subset > /qa/settings-after.txt
    cmp /qa/settings-before.txt /qa/settings-after.txt
    echo 'PASS: normal start, restored location, identical preferences and restored hidden-files toggle'
    timeout 100 /usr/bin/opencommander --smoke-webp --smoke-report /qa/webp-smoke.json > /qa/webp.log 2>&1 || { cat /qa/webp.log; exit 1; }
    cat /qa/webp.log
    python3 -c 'import json; p=json.load(open("/qa/webp-smoke.json")); assert p["ok"] and p["webp_preview"] and p["qt_platform"] == "xcb" and p["window_exposed"]'
    echo 'PASS: internal WebP preview displayed expected dimensions and two pixel colours'
fi
