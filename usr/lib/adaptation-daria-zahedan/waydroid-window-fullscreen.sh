#!/bin/sh

set -eu

export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}

while :; do
    wlrctl toplevel waitfor app_id:Waydroid
    wlrctl toplevel fullscreen app_id:Waydroid
    wlrctl toplevel wait app_id:Waydroid
done
