#!/usr/bin/python3
"""Apply [bootstrap.settings.macos] and relaunch what needs it to notice.

`mise bootstrap macos defaults apply` writes preferences but never restarts
anything, and most apps (Hidden Bar, menu bar icon positions, the Dock) only
read them at launch. This asks mise which values differ, applies them, then:

  - restarts Dock / Finder / ControlCenter / SystemUIServer if theirs changed
  - quits and reopens running menu bar (LSUIElement) apps whose values changed
  - lists any other running app that needs a relaunch, rather than closing
    its windows for you

Run it as `mise run mac:defaults`. `--dry-run` shows what would happen.
"""
from __future__ import annotations

import json
import plistlib
import subprocess
import sys
import time
from pathlib import Path

# Apple processes that re-read their preferences when restarted.
APPLE_RESTART = {
    "com.apple.dock": "Dock",
    "com.apple.finder": "Finder",
    "com.apple.controlcenter": "ControlCenter",
    "com.apple.systemuiserver": "SystemUIServer",
    "com.apple.screencapture": "SystemUIServer",
}


def mise(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(["mise", "bootstrap", "macos", "defaults", *args], capture_output=True, text=True)


def pending_domains() -> set[str]:
    out = mise("status", "--json")
    if out.returncode != 0:
        sys.exit(out.stderr or "mise bootstrap macos defaults status failed")
    entries = json.loads(out.stdout)["macos_defaults"]["entries"]
    return {e["domain"] for e in entries if e["state"] != "set"}


def running_apps() -> dict[str, int]:
    """bundle id -> pid of running apps."""
    out = subprocess.run(["lsappinfo", "list"], capture_output=True, text=True).stdout
    apps, bundle = {}, None
    for line in out.splitlines():
        line = line.strip()
        if line.startswith("bundleID="):
            bundle = line.split('"')[1] if '"' in line else None
        elif line.startswith("pid =") and bundle:
            apps[bundle] = int(line.split()[2])
            bundle = None
    return apps


def app_path(bundle: str) -> Path | None:
    out = subprocess.run(["mdfind", f'kMDItemCFBundleIdentifier == "{bundle}"'], capture_output=True, text=True).stdout
    paths = [Path(p) for p in out.splitlines() if p.endswith(".app")]
    return next((p for p in paths if str(p).startswith("/Applications")), paths[0] if paths else None)


def is_menu_bar_app(path: Path) -> bool:
    try:
        with (path / "Contents/Info.plist").open("rb") as f:
            info = plistlib.load(f)
    except (OSError, plistlib.InvalidFileException):
        return False
    return bool(info.get("LSUIElement")) or bool(info.get("LSBackgroundOnly"))


def relaunch(bundle: str, pid: int) -> None:
    subprocess.run(["osascript", "-e", f'tell application id "{bundle}" to quit'], capture_output=True)
    for _ in range(50):  # up to 5s for it to exit
        if subprocess.run(["kill", "-0", str(pid)], capture_output=True).returncode != 0:
            break
        time.sleep(0.1)
    subprocess.run(["open", "-g", "-b", bundle], check=False)


def main(argv: list[str]) -> None:
    sys.stdout.reconfigure(line_buffering=True)  # keep order with mise output
    dry = "--dry-run" in argv
    domains = pending_domains()
    if not domains:
        print("all macOS defaults already set; nothing to apply or relaunch")
        return
    print("changing: " + ", ".join(sorted(domains)))
    if dry:
        print("(dry run: not applying)")
    else:
        res = subprocess.run(["mise", "bootstrap", "macos", "defaults", "apply"])
        if res.returncode != 0:
            sys.exit(res.returncode)

    running = running_apps()
    restart, relaunched, manual, logout = set(), [], [], []
    for domain in sorted(domains):
        if domain in APPLE_RESTART:
            restart.add(APPLE_RESTART[domain])
        elif domain.startswith("com.apple.") or domain in ("NSGlobalDomain", "-g"):
            logout.append(domain)
        elif domain in running:
            path = app_path(domain)
            if path and is_menu_bar_app(path):
                relaunched.append(path.stem)
                if not dry:
                    relaunch(domain, running[domain])
            else:
                manual.append(path.stem if path else domain)
    for proc in sorted(restart):
        if not dry:
            subprocess.run(["killall", proc], capture_output=True)
    verb = "would " if dry else ""
    if restart:
        print(f"{verb}restart: " + ", ".join(sorted(restart)))
    if relaunched:
        print(f"{verb}relaunch: " + ", ".join(relaunched))
    if manual:
        print("relaunch these yourself to see their changes: " + ", ".join(manual))
    if logout:
        print("log out and back in for: " + ", ".join(logout))


if __name__ == "__main__":
    main(sys.argv[1:])
