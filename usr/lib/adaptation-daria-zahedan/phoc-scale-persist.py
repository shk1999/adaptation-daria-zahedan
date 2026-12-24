#!/usr/bin/env python3
"""Persist Phosh/Mutter DisplayConfig scale changes into /etc/phosh/phoc.ini."""
import re
import subprocess
import sys
import time

INI_PATH = "/etc/phosh/phoc.ini"
SET_SCRIPT = "/usr/lib/adaptation-daria-zahedan/set-phoc-scale.sh"


def get_current_scale():
    try:
        out = subprocess.check_output(
            [
                "gdbus", "call", "--session",
                "--dest", "org.gnome.Mutter.DisplayConfig",
                "--object-path", "/org/gnome/Mutter/DisplayConfig",
                "--method", "org.gnome.Mutter.DisplayConfig.GetCurrentState",
            ],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
        )
    except Exception:
        return None
    # Match logical_monitors tuple: [(x, y, scale, transform, primary, ...)]
    m = re.search(r"\[\(\s*-?\d+\s*,\s*-?\d+\s*,\s*([0-9]+(?:\.[0-9]+)?)\s*,\s*uint32", out)
    if not m:
        return None
    val = float(m.group(1))
    if val < 1.0 or val > 4.0:
        return None
    return str(int(val)) if val.is_integer() else f"{val:.6f}".rstrip("0").rstrip(".")


def read_ini_scale():
    try:
        text = open(INI_PATH, "r", encoding="utf-8").read()
    except OSError:
        return None
    m = re.search(r"^\[output:HWCOMPOSER-1\][^\[]*?^scale\s*=\s*([0-9.]+)", text, re.MULTILINE | re.DOTALL)
    return m.group(1) if m else None


def sync_scale():
    cur = get_current_scale()
    if not cur:
        return
    ini = read_ini_scale()
    if ini is None or abs(float(cur) - float(ini)) > 0.001:
        subprocess.run(["sudo", "-n", SET_SCRIPT, cur], check=False)


def main():
    # Wait briefly for Phosh DisplayConfig to appear, then sync current state
    for _ in range(20):
        if get_current_scale():
            sync_scale()
            break
        time.sleep(1)

    proc = subprocess.Popen(
        [
            "gdbus", "monitor", "--session",
            "--dest", "org.gnome.Mutter.DisplayConfig",
            "--object-path", "/org/gnome/Mutter/DisplayConfig",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    assert proc.stdout is not None
    for line in proc.stdout:
        if "MonitorsChanged" in line:
            time.sleep(0.5)
            sync_scale()


if __name__ == "__main__":
    sys.exit(main())
