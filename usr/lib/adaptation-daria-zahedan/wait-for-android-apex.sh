#!/bin/sh
# Wait until zahedan-apex-setup.service has staged the Android 16 APEX
# libraries into /android/apex.  pulseaudio starts with the user session,
# which can happen several seconds before lxc@android is ready; loading
# module-droid-card before libandroidicu.so exists aborts pulseaudio and
# leaves the host without audio (and with a stale start-limit failure).
#
# zahedan-apex-setup.sh touches /run/zahedan-apex-ready after copying all
# APEX libs.  Fall back to checking the staged library directly so this also
# works on an already-booted system where the marker was not created yet.
i=0
while [ "$i" -lt 600 ]; do
    if [ -e /run/zahedan-apex-ready ]; then
        exit 0
    fi
    if [ -f /android/apex/com.android.i18n/lib64/libandroidicu.so ] && \
       [ -f /android/apex/com.android.runtime/lib64/bionic/libc.so ]; then
        exit 0
    fi
    sleep 0.1
    i=$((i + 1))
done

echo "zahedan: timed out waiting for Android APEX staging; starting pulseaudio anyway" >&2
exit 0
