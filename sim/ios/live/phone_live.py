#!/usr/bin/env python3
"""Free USB live-test helper for SquachWatch on iPhone (Windows, macOS, Linux).

Uses pymobiledevice3 (pip install --user pymobiledevice3). No account, no cloud.
Run from the workspace root so files land in ./.live:

  python SquachWatch-CYD/sim/ios/live/phone_live.py check
  python SquachWatch-CYD/sim/ios/live/phone_live.py mount
  python SquachWatch-CYD/sim/ios/live/phone_live.py shot
  python SquachWatch-CYD/sim/ios/live/phone_live.py logs --seconds 20
  python SquachWatch-CYD/sim/ios/live/phone_live.py live

Add --dry-run before the command to print the pymobiledevice3 commands without
running them.
"""
import argparse
import json
import os
import shlex
import subprocess
import sys
import time

DEFAULT_DIR = ".live"


def pmd_cmd(args):
    return [sys.executable, "-m", "pymobiledevice3", *args]


def print_cmd(args):
    print("+ " + " ".join(shlex.quote(c) for c in pmd_cmd(args)))


def run_pmd(args, capture=False):
    cmd = pmd_cmd(args)
    try:
        proc = subprocess.run(cmd, capture_output=capture, text=True)
    except OSError as exc:
        print(f"Could not start pymobiledevice3: {exc}")
        return 1, ""
    if capture:
        return proc.returncode, (proc.stdout or "") + (proc.stderr or "")
    return proc.returncode, ""


def have_helper(dry_run):
    if dry_run:
        return True
    proc = subprocess.run(
        [sys.executable, "-m", "pymobiledevice3", "version"],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        print("pymobiledevice3 is not installed. Run:")
        print("  python -m pip install --user -U pymobiledevice3")
        return False
    return True


def list_devices():
    rc, out = run_pmd(["usbmux", "list"], capture=True)
    if rc != 0:
        print(out.strip() or "usbmux list failed")
        return []
    try:
        data = json.loads(out.strip() or "[]")
    except json.JSONDecodeError:
        print(out.strip())
        return []
    if isinstance(data, dict):
        data = data.get("deviceList", data.get("devices", [data]))
    return data if isinstance(data, list) else []


def ensure_dir(path):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)


def cmd_check(args):
    if args.dry_run:
        print_cmd(["usbmux", "list"])
        return 0
    devices = list_devices()
    if not devices:
        print(
            "No iPhone found over USB. Unlock the phone, tap 'Trust This Computer', "
            "check the cable, then try again."
        )
        return 1
    print(f"Found {len(devices)} device(s):")
    for dev in devices:
        if not isinstance(dev, dict):
            print(f"  {dev}")
            continue
        udid = dev.get("UniqueDeviceID") or dev.get("udid") or "?"
        name = dev.get("DeviceName") or dev.get("name") or ""
        version = dev.get("ProductVersion") or dev.get("version") or ""
        extra = " ".join(x for x in (name, f"iOS {version}" if version else "") if x)
        print(f"  {udid}  {extra}".rstrip())
    return 0


def cmd_mount(args):
    print("Mounting Apple's developer image (free; needs internet; unlock the iPhone).")
    print("Run this again if the iPhone was restarted.")
    if args.dry_run:
        print_cmd(["mounter", "auto-mount"])
        return 0
    rc, _ = run_pmd(["mounter", "auto-mount"])
    if rc != 0:
        print(
            "auto-mount failed. Check Developer Mode, the USB trust prompt, "
            "and the internet connection."
        )
    return rc


def cmd_shot(args):
    out = args.out or os.path.join(DEFAULT_DIR, "iphone.png")
    if args.dry_run:
        print_cmd(["developer", "core-device", "screen-capture", "screenshot", out])
        print("  (fallback if that fails:)")
        print_cmd(["developer", "dvt", "screenshot", out])
        return 0
    ensure_dir(out)
    rc, _ = run_pmd(
        ["developer", "core-device", "screen-capture", "screenshot", out]
    )
    if rc != 0:
        print("core-device screenshot failed; trying the older DVT screenshot command.")
        rc, _ = run_pmd(["developer", "dvt", "screenshot", out])
    if rc == 0 and os.path.exists(out):
        print(f"Screenshot saved: {out}")
        return 0
    print(
        "Screenshot failed. Run 'mount' first; on iOS 17.0-17.3 Windows needs "
        "extra admin steps."
    )
    return rc or 1


def cmd_logs(args):
    out = args.out or os.path.join(DEFAULT_DIR, "iphone-log.txt")
    cmd = pmd_cmd(["syslog", "live", "-m", "SquachWatch", "-o", out])
    if args.dry_run:
        duration = f"for {args.seconds:g}s" if args.seconds > 0 else "until Ctrl+C"
        print("+ " + " ".join(shlex.quote(c) for c in cmd) + f"   ({duration})")
        return 0
    ensure_dir(out)
    print(f"Saving live SquachWatch log lines to {out} (Ctrl+C stops).")
    try:
        proc = subprocess.Popen(cmd)
    except OSError as exc:
        print(f"Could not start pymobiledevice3: {exc}")
        return 1
    try:
        if args.seconds > 0:
            time.sleep(args.seconds)
        else:
            proc.wait()
    except KeyboardInterrupt:
        pass
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
    if os.path.exists(out):
        print(f"Log saved: {out}")
        return 0
    print("No log file was written. Check the USB connection and run 'mount' first.")
    return 1


def cmd_live(args):
    print(
        "Live screen mirror (needs iOS 27 or later). Open http://127.0.0.1:8080/ "
        "in a browser; Ctrl+C stops."
    )
    if args.dry_run:
        print_cmd(["developer", "core-device", "display", "serve-web"])
        return 0
    rc, _ = run_pmd(["developer", "core-device", "display", "serve-web"])
    if rc != 0:
        print(
            "Live mirror failed. It needs an iOS 27+ iPhone, Developer Mode "
            "and the mounted developer image. If the error says the camera or "
            "microphone is in use, close the app that holds it and try again."
        )
    return rc


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Free USB live-test helper for SquachWatch on iPhone."
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="print the pymobiledevice3 commands without running them",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("check", help="list connected iPhones").set_defaults(func=cmd_check)
    sub.add_parser(
        "mount", help="mount Apple's developer image (again after a reboot)"
    ).set_defaults(func=cmd_mount)

    p = sub.add_parser("shot", help="save a screenshot to .live/iphone.png")
    p.add_argument("--out", help="output PNG path (default: .live/iphone.png)")
    p.set_defaults(func=cmd_shot)

    p = sub.add_parser("logs", help="save live firmware log lines tagged SquachWatch")
    p.add_argument(
        "--seconds",
        type=float,
        default=20.0,
        help="seconds to capture (0 = until Ctrl+C; default 20)",
    )
    p.add_argument("--out", help="output log path (default: .live/iphone-log.txt)")
    p.set_defaults(func=cmd_logs)

    sub.add_parser(
        "live", help="serve the live screen at http://127.0.0.1:8080/ (iOS 27+)"
    ).set_defaults(func=cmd_live)

    args = parser.parse_args(argv)
    if not have_helper(args.dry_run):
        return 1
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
