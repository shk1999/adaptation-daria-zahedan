"""Opt-in Waydroid MAINLINE graphics overlay for the MT6877 port."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import configparser
import hashlib
from http.client import HTTPException
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import urllib.request

ROOT = Path("/var/lib/waydroid")
DATA = Path("/usr/share/zahedan-waydroid-mali")
HOST = Path("/vendor")
REVISION = "6dd417b2c082b8aaa35e8eaec69455bbe0847be1"
URL = ("https://raw.githubusercontent.com/itisFarzin-Phone/"
       f"proprietary_vendor_daria_zahedan/{REVISION}/proprietary/vendor/")
COMPOSER = "lib64/hw/hwcomposer.waydroid.so"
STATE = "zahedan-mali.json"


def digest(path):
    with path.open("rb") as src:
        return hashlib.file_digest(src, "sha256").hexdigest()


def manifest(name):
    for line in (DATA / name).read_text().splitlines():
        checksum, relative = line.split()
        yield relative, checksum


def download(relative, target):
    for attempt in range(4):
        try:
            with urllib.request.urlopen(URL + relative, timeout=120) as src, target.open("wb") as out:
                shutil.copyfileobj(src, out)
            return
        except (OSError, HTTPException) as exc:
            if attempt == 3:
                raise OSError(f"Download failed for {relative}: {exc}") from exc
            time.sleep(2 ** attempt)


def stage(dest, source, composer):
    def copy(entry):
        relative, expected = entry
        target = dest / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        if base is None:
            download(relative, target)
        else:
            shutil.copyfile(base / relative, target)
        if digest(target) != expected:
            raise ValueError(f"SHA-256 mismatch for {manifest_name} entry {relative}")
        target.chmod(0o755 if relative.startswith("bin/") else 0o644)

    for manifest_name, base in (("host.sha256", HOST), ("vendor.sha256", source)):
        with ThreadPoolExecutor(max_workers=4 if base is None else 1) as pool:
            list(pool.map(copy, manifest(manifest_name)))

    xml = dest / "etc/vintf/manifest/zahedan_graphics.xml"
    xml.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(DATA / xml.name, xml)
    for lib in (dest / "lib", dest / "lib64"):
        for impl in (lib / "hw").glob("*-impl-mediatek.so"):
            impl.with_name(impl.name.replace("-mediatek", "")).symlink_to(impl.name)
        for driver in (lib / "mt6877").glob("*.so"):
            (lib / driver.name).symlink_to("mt6877/" + driver.name)
    if composer:
        with composer.open("rb") as src:
            header = src.read(20)
        if header[:6] != b"\x7fELF\x02\x01" or header[16:20] != b"\x03\x00\xb7\x00":
            raise ValueError("Composer must be an arm64 shared library")
        shutil.copyfile(composer, dest / COMPOSER)


def inventory(overlay):
    files = {}
    for path in overlay.rglob("*"):
        key = str(path.relative_to(overlay))
        if path.is_symlink():
            files[key] = "link:" + os.readlink(path)
        elif path.is_file():
            files[key] = digest(path)
        elif not path.is_dir():
            raise ValueError(f"Unexpected file {path}")
    return files


def profile(root):
    state = root / STATE
    if not state.exists():
        return None
    data = json.loads(state.read_text())
    if not data["files"] or inventory(root / "overlay/vendor") != data["files"]:
        raise ValueError("Waydroid overlay has changed. Inspect it before proceeding")
    return data


def install(root, source, composer, percent):
    if not 50 <= percent <= 100 or (percent != 100 and not composer):
        raise ValueError("Reduced resolution requires a custom composer and 50–100 percent")
    overlay = root / "overlay/vendor"
    if (root / STATE).exists() or any(overlay.iterdir()):
        raise ValueError("An overlay already exists. Refusing to overwrite it")
    # Preserve the lower directory inode that overlayfs recorded in overlay_rw.
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        staged = Path(tmp)
        stage(staged, source, composer)
        state = {"percent": percent, "files": inventory(staged)}
        moved = []
        try:
            for child in list(staged.iterdir()):
                moved.append(child.rename(overlay / child.name))
            (staged / STATE).write_text(json.dumps(state, indent=2) + "\n")
            (staged / STATE).rename(root / STATE)
        except Exception:
            for path in moved:
                path.rename(staged / path.name)
            raise


def remove(root):
    state = profile(root)
    if not state:
        raise ValueError("No managed Mali overlay")
    overlay = root / "overlay/vendor"
    for name in state["files"]:
        (overlay / name).unlink()
    for path in sorted(overlay.rglob("*"), reverse=True):
        if path.is_dir() and not any(path.iterdir()):
            path.rmdir()
    (root / STATE).unlink()
    update_base(root, graphics(None))


def graphics(state):
    props = {
        "ro.hardware.egl": "mali" if state else "angle",
        "ro.hardware.vulkan": "mali" if state else "pastel",
        "ro.hardware.gralloc": "default",
        "waydroid.stub_sensors_hal": "1" if state else "true",
    }
    if state:
        props["ro.vendor.waydroid.render_percent"] = str(state["percent"])
    return props


def update_base(root, props):
    # Session startup reads this file even when waydroid.cfg has changed.
    path = root / "waydroid_base.prop"
    if not path.is_file():
        return
    old = path.read_text()
    keys = set(props) | {"ro.vendor.waydroid.render_percent"}
    lines = [line for line in old.splitlines() if line.partition("=")[0] not in keys]
    lines.extend(f"{k}={v}" for k, v in props.items())
    new = "\n".join(lines) + "\n"
    if old != new:
        path.write_text(new)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    add = commands.add_parser("install")
    inputs = add.add_mutually_exclusive_group(required=True)
    inputs.add_argument("--source", type=Path, help="Local proprietary/vendor directory")
    inputs.add_argument("--download", action="store_true", help="Fetch the pinned vendor files")
    add.add_argument("--composer", type=Path, help="Trusted lineage-20 arm64 hwcomposer.waydroid.so")
    add.add_argument("--percent", type=int, default=100)
    commands.add_parser("verify")
    commands.add_parser("remove")
    args = parser.parse_args()
    if args.action == "verify":
        state = profile(ROOT)
        if not state:
            parser.error("No managed overlay")
        print(f"Verified {len(state['files'])} files, render scale {state['percent']}%")
        return
    if os.geteuid() != 0:
        parser.error("Run as root")
    cfg = configparser.ConfigParser(interpolation=None)
    cfg.read(ROOT / "waydroid.cfg")
    if (cfg.get("waydroid", "vendor_type", fallback="") != "MAINLINE"
            or not cfg.getboolean("waydroid", "mount_overlays", fallback=False)):
        parser.error("Initialize Waydroid MAINLINE with overlays enabled first")
    if (subprocess.check_output(["systemctl", "show", "-p", "ActiveState", "--value",
                                 "waydroid-container"], text=True).strip() != "inactive"
            or (ROOT / "rootfs/vendor").is_mount()):
        parser.error("Stop the Waydroid session and waydroid-container first")
    os.umask(0o022)
    if args.action == "install":
        install(ROOT, args.source, args.composer, args.percent)
    else:
        remove(ROOT)
    print("Start waydroid-container to apply the change")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        raise SystemExit(str(exc))
