#!/usr/bin/env python3
import os, time

BRIGHTNESS_PATH = "/sys/class/leds/lcd-backlight/brightness"
DEFAULT_BR = 1200

def get_target_br():
    try:
        v = int(open(BRIGHTNESS_PATH).read().strip())
        return v if v > 0 else DEFAULT_BR
    except Exception:
        return DEFAULT_BR

def force_restore():
    br = get_target_br()
    alt = br - 1 if br > 1 else br + 1
    try:
        with open(BRIGHTNESS_PATH, "w") as f:
            f.write(str(alt))
        with open(BRIGHTNESS_PATH, "w") as f:
            f.write(str(br))
    except Exception:
        pass

force_restore()

while True:
    try:
        with open("/dev/kmsg", "r", errors="replace") as kmsg:
            os.lseek(kmsg.fileno(), 0, os.SEEK_END)
            for line in kmsg:
                if "Conninfra enter UNBLANK" in line or "lcm_panel_set_fod_status" in line or "eEvent[2]" in line:
                    time.sleep(0.15)
                    force_restore()
    except Exception:
        time.sleep(1)
