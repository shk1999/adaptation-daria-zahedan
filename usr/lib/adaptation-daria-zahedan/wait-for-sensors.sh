#!/bin/sh
# The vendor HAL can register before Android's bionic property client is ready.
# Keep the Droidian waitforservice gate; retry transient startup failures so
# systemd does not cancel the dependent iio-sensor-proxy start job.
ulimit -c 0
for attempt in 1 2 3 4 5 6; do
    if /usr/bin/timeout -k 1s 10s /usr/bin/waitforservice \
        'init.svc.vendor.sensors-hal-*' 'init.svc.sensors-hal-*'; then
        exit 0
    fi
    if [ "$attempt" -lt 6 ]; then
        sleep 1
    fi
done
echo 'Zahedan: waiting for the sensor HAL failed after six attempts' >&2
exit 1
