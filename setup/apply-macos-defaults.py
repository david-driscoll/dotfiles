#!/usr/bin/python3
"""Apply [bootstrap.settings.macos] and relaunch what needs it to notice."""
# `mise bootstrap macos defaults apply` writes preferences but never restarts
# anything, and most apps (Hidden Bar, menu bar icon positions, the Dock) only
# read them at launch. This asks mise which values differ, applies them, then:
#
#   - restarts Dock / Finder / ControlCenter / SystemUIServer if theirs changed
#   - quits and reopens running menu bar (LSUIElement) apps whose values changed
#   - lists any other running app that needs a relaunch, rather than closing
#     its windows for you
#
# Run it as `mise run mac:defaults`. `--dry-run` shows what would happen.
from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess  # nosec B404 - runs fixed system tools and mise, no shell
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

# Apple processes that re-read their preferences when restarted.
APPLE_RESTART = {
    "com.apple.dock": "Dock",
    "com.apple.finder": "Finder",
    "com.apple.controlcenter": "ControlCenter",
    "com.apple.systemuiserver": "SystemUIServer",
    "com.apple.screencapture": "SystemUIServer",
}
GLOBAL_DOMAINS = ("NSGlobalDomain", "-g")

# System tools by absolute path, so PATH can't swap them out.
OSASCRIPT = "/usr/bin/osascript"
OPEN = "/usr/bin/open"
KILLALL = "/usr/bin/killall"
MDFIND = "/usr/bin/mdfind"
LSAPPINFO = "/usr/bin/lsappinfo"
QUIT_TIMEOUT_S = 5.0


def run(cmd: list[str]) -> subprocess.CompletedProcess:
    """Run a command without a shell, capture its output, never raise."""
    return subprocess.run(cmd, capture_output=True, text=True, check=False)  # nosec B603 # nosemgrep


def mise_path() -> str:
    """Return mise's absolute path, or exit if it isn't installed."""
    path = shutil.which("mise")
    if path is None:
        sys.exit("mise not found on PATH")
    return path


def pending_domains(mise: str) -> set[str]:
    """Return the preference domains with at least one value mise would change."""
    out = run([mise, "bootstrap", "macos", "defaults", "status", "--json"])
    if out.returncode != 0:
        sys.exit(out.stderr or "mise bootstrap macos defaults status failed")
    entries = json.loads(out.stdout)["macos_defaults"]["entries"]
    return {e["domain"] for e in entries if e["state"] != "set"}


def running_apps() -> dict[str, int]:
    """Map the bundle id of each running app to its pid."""
    apps, bundle = {}, None
    for line in run([LSAPPINFO, "list"]).stdout.splitlines():
        line = line.strip()
        if line.startswith("bundleID="):
            bundle = line.split('"')[1] if '"' in line else None
        elif line.startswith("pid =") and bundle:
            apps[bundle] = int(line.split()[2])
            bundle = None
    return apps


def app_path(bundle: str) -> Path | None:
    """Find an app bundle by id, preferring /Applications."""
    out = run([MDFIND, f'kMDItemCFBundleIdentifier == "{bundle}"']).stdout
    paths = [Path(p) for p in out.splitlines() if p.endswith(".app")]
    return next((p for p in paths if str(p).startswith("/Applications")), paths[0] if paths else None)


def is_menu_bar_app(path: Path) -> bool:
    """Return True for apps with no Dock icon (LSUIElement / LSBackgroundOnly)."""
    try:
        with (path / "Contents/Info.plist").open("rb") as f:
            info = plistlib.load(f)
    except (OSError, plistlib.InvalidFileException):
        return False
    return bool(info.get("LSUIElement")) or bool(info.get("LSBackgroundOnly"))


def is_alive(pid: int) -> bool:
    """Return True while a process with this pid exists."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def relaunch(bundle: str, pid: int) -> None:
    """Quit an app politely, wait for it to exit, and reopen it in the background."""
    run([OSASCRIPT, "-e", f'tell application id "{bundle}" to quit'])
    deadline = time.monotonic() + QUIT_TIMEOUT_S
    while is_alive(pid) and time.monotonic() < deadline:
        time.sleep(0.1)
    run([OPEN, "-g", "-b", bundle])


@dataclass
class Plan:
    """What each changed domain needs before the change shows."""

    restart: set[str] = field(default_factory=set)  # Apple processes to killall
    relaunch: dict[str, str] = field(default_factory=dict)  # bundle id -> app name
    manual: list[str] = field(default_factory=list)  # running apps left to the user
    logout: list[str] = field(default_factory=list)  # domains read only at login


def classify(plan: Plan, domain: str, running: dict[str, int]) -> None:
    """Add one changed domain to the plan."""
    if domain in APPLE_RESTART:
        plan.restart.add(APPLE_RESTART[domain])
    elif domain.startswith("com.apple.") or domain in GLOBAL_DOMAINS:
        plan.logout.append(domain)
    elif domain in running:
        path = app_path(domain)
        name = path.stem if path else domain
        if path and is_menu_bar_app(path):
            plan.relaunch[domain] = name
        else:
            plan.manual.append(name)


def plan_for(domains: set[str], running: dict[str, int]) -> Plan:
    """Sort changed domains by what it takes to make each one take effect."""
    plan = Plan()
    for domain in sorted(domains):
        classify(plan, domain, running)
    return plan


def report(plan: Plan, dry: bool) -> None:
    """Print what was (or, with --dry-run, would be) restarted."""
    lines = [
        ("would restart" if dry else "restarted", sorted(plan.restart)),
        ("would relaunch" if dry else "relaunched", list(plan.relaunch.values())),
        ("relaunch these yourself to see their changes", plan.manual),
        ("log out and back in for", plan.logout),
    ]
    for label, items in lines:
        if items:
            print(f"{label}: {', '.join(items)}", flush=True)


def main(argv: list[str]) -> None:
    """Apply the defaults mise reports as different, then relaunch what needs it."""
    dry = "--dry-run" in argv
    mise = mise_path()
    domains = pending_domains(mise)
    if not domains:
        print("all macOS defaults already set; nothing to apply or relaunch")
        return
    print("changing: " + ", ".join(sorted(domains)), flush=True)
    if dry:
        print("(dry run: not applying)", flush=True)
    else:
        applied = subprocess.run([mise, "bootstrap", "macos", "defaults", "apply"], check=False)  # nosec B603 # nosemgrep
        if applied.returncode != 0:
            sys.exit(applied.returncode)
    running = running_apps()
    plan = plan_for(domains, running)
    if not dry:
        for bundle in plan.relaunch:
            relaunch(bundle, running[bundle])
        for proc in sorted(plan.restart):
            run([KILLALL, proc])
    report(plan, dry)


if __name__ == "__main__":
    main(sys.argv[1:])
