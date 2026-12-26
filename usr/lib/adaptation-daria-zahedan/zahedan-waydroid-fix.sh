#!/usr/bin/env python3
"""Ensure Waydroid on Halium Android 15 (zahedan/algiz) uses anbox-* binder
nodes, keeps its MAINLINE ANGLE/Pastel EGL stack, and enables the stub
sensors HAL so SystemServer does not block waiting for sensorservice."""

import configparser
import os
import re

WAYDROID_HELPERS = "/usr/lib/waydroid/tools/helpers"
IMAGES_PY = os.path.join(WAYDROID_HELPERS, "images.py")
DRIVERS_PY = os.path.join(WAYDROID_HELPERS, "drivers.py")
CFG_PATH = "/var/lib/waydroid/waydroid.cfg"
NODES_PATH = "/var/lib/waydroid/lxc/waydroid/config_nodes"


def patch_images_py():
    if not os.path.isfile(IMAGES_PY):
        return
    src = open(IMAGES_PY, "r").read()
    old = (
        '    for egl_path in ["/vendor/lib/egl", "/vendor/lib64/egl"]:\n'
        '        if os.path.isdir(egl_path):\n'
        '            helpers.mount.bind(\n'
        '                args, egl_path, tools.config.defaults["rootfs"] + egl_path)'
    )
    new = (
        '    if cfg["waydroid"]["vendor_type"] != "MAINLINE":\n'
        '        for egl_path in ["/vendor/lib/egl", "/vendor/lib64/egl"]:\n'
        '            if os.path.isdir(egl_path):\n'
        '                helpers.mount.bind(\n'
        '                    args, egl_path, tools.config.defaults["rootfs"] + egl_path)'
    )
    if old in src and new not in src:
        open(IMAGES_PY, "w").write(src.replace(old, new, 1))


def patch_drivers_py():
    if not os.path.isfile(DRIVERS_PY):
        return
    src = open(DRIVERS_PY, "r").read()
    pattern = re.compile(
        r"(args\.(?:BINDER|VNDBINDER|HWBINDER)_DRIVER = node)\n(?!\s+break\b)"
    )
    patched = pattern.sub(r"\1\n                break\n", src)
    if patched != src:
        open(DRIVERS_PY, "w").write(patched)


def patch_config():
    if not os.path.isfile(CFG_PATH):
        return
    cp = configparser.ConfigParser()
    cp.optionxform = str
    cp.read(CFG_PATH)
    if "waydroid" not in cp:
        return
    changed = False
    for key, val in [
        ("binder", "anbox-binder"),
        ("vndbinder", "anbox-vndbinder"),
        ("hwbinder", "anbox-hwbinder"),
    ]:
        if cp["waydroid"].get(key) != val:
            cp["waydroid"][key] = val
            changed = True

    if cp["waydroid"].get("vendor_type") == "MAINLINE":
        if "properties" not in cp:
            cp["properties"] = {}
        for key, val in [
            ("ro.hardware.egl", "angle"),
            ("ro.hardware.vulkan", "pastel"),
            ("ro.hardware.gralloc", "default"),
            ("waydroid.stub_sensors_hal", "true"),
        ]:
            if cp["properties"].get(key) != val:
                cp["properties"][key] = val
                changed = True

    if changed:
        with open(CFG_PATH, "w") as f:
            cp.write(f)


def patch_nodes():
    if not os.path.isfile(NODES_PATH):
        return
    src = open(NODES_PATH, "r").read()
    patched = src
    for node in ("binder", "vndbinder", "hwbinder"):
        patched = patched.replace(f"/dev/{node} ", f"/dev/anbox-{node} ")
    if patched != src:
        open(NODES_PATH, "w").write(patched)


def main():
    patch_images_py()
    patch_drivers_py()
    patch_config()
    patch_nodes()


if __name__ == "__main__":
    main()
