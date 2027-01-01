#!/bin/sh
# Keep the Waydroid UI matched to the Daria Bond I 1080x2400 host panel.
#
# Logical dimensions follow Phosh. The optional Mali profile scales only
# Android's buffers, so the window still occupies the same logical area.
# After a phosh restart, the old Waydroid session can remain tracked by the
# root container service, causing "RuntimeError: Already tracking a session".
# This helper cleanly stops that stale session and relaunches show-full-ui as
# the desktop user without touching vendor.img, the GPU overlay, or phoc.ini.

set -u

LXC_PATH=/var/lib/waydroid/lxc
LXC_NAME=waydroid
WD_USER=${WAYDROID_USER:-droidian}
ANDROID_WIDTH=432
ANDROID_HEIGHT=960
EXPECTED_WIDTH=1080
EXPECTED_HEIGHT=2400
EXPECTED_SCALE=2.500000
LOG=/tmp/waydroid-session.log
ACTION=${1:-ensure}

usage() {
    echo "Usage: waydroid-fullscreen [ensure|restart|status]" >&2
    exit 2
}

case "$ACTION" in
    ensure|restart|status) ;;
    -h|--help|help) usage ;;
    *) usage ;;
esac

if [ "$(id -u)" -ne 0 ]; then
    echo "waydroid-fullscreen: run as root (e.g. sudo waydroid-fullscreen $ACTION)" >&2
    exit 1
fi

UID_NUM=$(id -u "$WD_USER")
USER_HOME=$(getent passwd "$WD_USER" | cut -d: -f6)
[ -n "$USER_HOME" ] || USER_HOME="/home/$WD_USER"
XDG_RUNTIME_DIR="/run/user/$UID_NUM"
DBUS_ADDR="unix:path=$XDG_RUNTIME_DIR/bus"
PULSE_PATH="$XDG_RUNTIME_DIR/pulse"
RUNUSER=$(command -v runuser || echo /usr/sbin/runuser)

# Dynamically match Phosh's current scale (falling back to /etc/phosh/phoc.ini or 2.5).
detect_phosh_scale() {
    sc=$(run_as_user timeout 4 gdbus call --session \
        --dest org.gnome.Mutter.DisplayConfig \
        --object-path /org/gnome/Mutter/DisplayConfig \
        --method org.gnome.Mutter.DisplayConfig.GetCurrentState 2>/dev/null \
        | python3 -c 'import re,sys; m=re.search(r"\[\(\s*-?\d+\s*,\s*-?\d+\s*,\s*([0-9]+(?:\.[0-9]+)?)\s*,\s*uint32", sys.stdin.read()); print(m.group(1) if m else "")' 2>/dev/null)
    if [ -z "$sc" ] && [ -f /etc/phosh/phoc.ini ]; then
        sc=$(awk '/^\[output:HWCOMPOSER-1\]/{f=1;next} /^\[/{f=0} f && /^scale *=/{print $3;exit}' /etc/phosh/phoc.ini)
    fi
    [ -n "$sc" ] || sc=2.5
    eval "$(python3 - "$sc" "$EXPECTED_WIDTH" "$EXPECTED_HEIGHT" <<'PY'
import sys
s = float(sys.argv[1])
w, h = int(sys.argv[2]), int(sys.argv[3])
if s < 1.0 or s > 4.0:
    s = 2.5
print(f"ANDROID_WIDTH={round(w/s)}")
print(f"ANDROID_HEIGHT={round(h/s)}")
PY
)"
}
log() {
    printf 'waydroid-fullscreen: %s\n' "$*" >&2
}

run_as_user() {
    "$RUNUSER" -u "$WD_USER" -- env \
        HOME="$USER_HOME" \
        XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
        DBUS_SESSION_BUS_ADDRESS="$DBUS_ADDR" \
        WAYLAND_DISPLAY=wayland-0 \
        PULSE_RUNTIME_PATH="$PULSE_PATH" \
        "$@"
}

detect_phosh_scale

lxc_state() {
    lxc-info -P "$LXC_PATH" -n "$LXC_NAME" -s 2>/dev/null | awk '/State:/ {print $2; exit}'
}

android_cmd() {
    timeout 10 lxc-attach -P "$LXC_PATH" -n "$LXC_NAME" -- "$@" 2>/dev/null
}

android_prop() {
    android_cmd /system/bin/getprop "$1" | tr -d '\r\n'
}

android_ready() {
    [ "$(lxc_state)" = "RUNNING" ] || return 1
    [ "$(android_prop sys.boot_completed)" = "1" ] || return 1
    return 0
}

ui_running() {
    ps -u "$UID_NUM" -ww -o args= 2>/dev/null | grep -Fq '/usr/bin/waydroid show-full-ui'
}

wait_android_ready() {
    max=${1:-120}
    i=0
    while [ "$i" -lt "$max" ]; do
        if android_ready; then
            return 0
        fi
        # If show-full-ui exited early (e.g. stale session error), fail fast.
        if [ "$i" -ge 10 ] && ! ui_running; then
            return 1
        fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

stop_session() {
    log "stopping current Waydroid session"
    run_as_user timeout 30 waydroid session stop >/dev/null 2>&1 || true

    i=0
    while [ "$i" -lt 30 ]; do
        case "$(lxc_state)" in
            ""|STOPPED) break ;;
        esac
        sleep 1
        i=$((i + 1))
    done

    if ui_running; then
        pkill -TERM -u "$UID_NUM" -f '/usr/bin/waydroid show-full-ui' >/dev/null 2>&1 || true
        sleep 1
    fi
    if ui_running; then
        pkill -KILL -u "$UID_NUM" -f '/usr/bin/waydroid show-full-ui' >/dev/null 2>&1 || true
        sleep 1
    fi

    i=0
    while [ "$i" -lt 15 ]; do
        case "$(lxc_state)" in
            ""|STOPPED) return 0 ;;
        esac
        sleep 1
        i=$((i + 1))
    done
    log "warning: Waydroid container still reports state '$(lxc_state)'"
    return 0
}

launch_ui() {
    log "starting Waydroid full UI as $WD_USER"
    rm -f "$LOG"
    run_as_user setsid --fork /bin/sh -c \
        "exec /usr/bin/python3 /usr/bin/waydroid show-full-ui </dev/null >$LOG 2>&1"
    sleep 1
    if ! wait_android_ready 120; then
        log "Waydroid did not become ready; recent session log:"
        [ -f "$LOG" ] && tail -n 40 "$LOG" >&2 || true
        return 1
    fi
    return 0
}

PROP_CHANGED=0
ensure_props() {
    PROP_CHANGED=0
    for entry in \
        "persist.waydroid.width:$ANDROID_WIDTH" \
        "persist.waydroid.height:$ANDROID_HEIGHT" \
        "persist.waydroid.multi_windows:false"
    do
        key=${entry%%:*}
        want=${entry#*:}
        got=$(android_prop "$key")
        if [ "$got" != "$want" ]; then
            log "setting Android $key=$want (was '$got')"
            if ! android_cmd /system/bin/setprop "$key" "$want" >/dev/null 2>&1; then
                log "failed to set $key"
                return 1
            fi
            PROP_CHANGED=1
        fi
    done
    return 0
}

show_summary() {
    echo "Waydroid show-full-ui: $(ui_running && echo running || echo 'not running')"
    echo "Android sizing properties:"
    echo "  persist.waydroid.width=$(android_prop persist.waydroid.width)"
    echo "  persist.waydroid.height=$(android_prop persist.waydroid.height)"
    echo "  persist.waydroid.multi_windows=$(android_prop persist.waydroid.multi_windows)"
    echo "  waydroid.display_width=$(android_prop waydroid.display_width)"
    echo "  waydroid.display_height=$(android_prop waydroid.display_height)"
    echo "  waydroid.display_scale=$(android_prop waydroid.display_scale)"
    echo "  ro.sf.lcd_density=$(android_prop ro.sf.lcd_density)"
    echo "  wm size: $(android_cmd /system/bin/wm size | tr -d '\r' | tr '\n' ' ')"
}

ensure_window_fullscreen() {
    if ! run_as_user timeout 10 wlrctl toplevel waitfor app_id:Waydroid >/dev/null 2>&1; then
        log "Waydroid window did not appear"
        return 1
    fi
    if ! run_as_user timeout 5 wlrctl toplevel fullscreen app_id:Waydroid >/dev/null 2>&1; then
        log "could not fullscreen the Waydroid window"
        return 1
    fi
}

verify_display() {
    dw=$(android_prop waydroid.display_width)
    dh=$(android_prop waydroid.display_height)
    ds=$(android_prop waydroid.display_scale)
    wm=$(android_cmd /system/bin/wm size | tr -d '\r' | awk '/Physical size:/ {print $3; exit}')
    EXPECTED_WIDTH=$(awk -v n="$ANDROID_WIDTH" -v s="$ds" 'BEGIN { if (s <= 0) exit 1; printf "%.0f", n*s }') || return 1
    EXPECTED_HEIGHT=$(awk -v n="$ANDROID_HEIGHT" -v s="$ds" 'BEGIN { if (s <= 0) exit 1; printf "%.0f", n*s }') || return 1
    EXPECTED_SCALE=$ds
    if [ "$dw" = "$EXPECTED_WIDTH" ] && \
       [ "$dh" = "$EXPECTED_HEIGHT" ] && \
       [ "$wm" = "${EXPECTED_WIDTH}x${EXPECTED_HEIGHT}" ]; then
        return 0
    fi
    log "display mismatch: waydroid.display=${dw}x${dh} scale=$ds wm=${wm:-unknown} (expected ${EXPECTED_WIDTH}x${EXPECTED_HEIGHT} scale $EXPECTED_SCALE)"
    return 1
}

do_relaunch() {
    stop_session
    launch_ui || return 1

    ensure_props || return 1
    if [ "$PROP_CHANGED" -ne 0 ]; then
        log "persistent sizing properties changed; restarting session to apply"
        stop_session
        launch_ui || return 1
    fi
    return 0
}

if [ "$ACTION" = "status" ]; then
    if [ "$(lxc_state)" = "RUNNING" ] && android_ready; then
        show_summary
    else
        echo "Waydroid container/Android is not running (lxc state: $(lxc_state))"
        ui_running && echo "show-full-ui process is present"
    fi
    exit 0
fi

if [ "$ACTION" = "ensure" ] && ui_running && [ "$(lxc_state)" = "RUNNING" ]; then
    if ! android_ready; then
        log "Waydroid UI present; waiting for Android to finish booting"
        wait_android_ready 60 || log "wait timed out; session will be restarted"
    fi
    if android_ready; then
        ensure_props || exit 1
        if [ "$PROP_CHANGED" -eq 0 ] && verify_display; then
            ensure_window_fullscreen || exit 1
            log "already full-screen (${EXPECTED_WIDTH}x${EXPECTED_HEIGHT}, scale $EXPECTED_SCALE)"
            show_summary
            exit 0
        fi
        log "restarting session to refresh display calibration"
    fi
fi

do_relaunch || {
    log "failed to bring up Waydroid full UI; see $LOG"
    exit 1
}

ensure_window_fullscreen || exit 1
if ! verify_display; then
    log "display not calibrated after first relaunch; retrying once"
    do_relaunch || exit 1
    ensure_window_fullscreen || exit 1
    if ! verify_display; then
        log "check Phosh scale, guest composer and persistent size properties"
        show_summary >&2
        exit 1
    fi
fi

log "Waydroid is full-screen (${EXPECTED_WIDTH}x${EXPECTED_HEIGHT}, scale $EXPECTED_SCALE)"
show_summary
exit 0
