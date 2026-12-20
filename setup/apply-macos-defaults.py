#!/usr/bin/python3
"""Apply [bootstrap.settings.macos], quitting the apps it changes first."""
# `mise bootstrap macos defaults apply` writes preferences but never stops or
# restarts anything. Most apps (Thaw, menu bar icon positions, the Dock)
# only read them at launch, and an app that is running while its preferences
# change can write its old in-memory values back when it quits. So this asks
# mise which values differ, then:
#
#   1. quits every running app whose values will change
#   2. applies the settings
#   3. reopens the apps it quit, and restarts Dock / Finder / ControlCenter /
#      SystemUIServer if theirs changed
#
# Apps are asked to quit, never killed: one with unsaved work may ask about
# it, and one that doesn't quit in time is left running and reported.
# `--menu-bar-only` quits only menu bar (LSUIElement) apps and lists running
# apps with windows instead, with a warning that they may undo their changes.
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


def quit_app(bundle: str, pid: int) -> bool:
    """Quit an app politely and wait for it to exit; False if it is still running."""
    run([OSASCRIPT, "-e", f'tell application id "{bundle}" to quit'])
    deadline = time.monotonic() + QUIT_TIMEOUT_S
    while is_alive(pid) and time.monotonic() < deadline:
        time.sleep(0.1)
    return not is_alive(pid)


def reopen(bundle: str) -> None:
    """Open an app in the background."""
    run([OPEN, "-g", "-b", bundle])


@dataclass
class Plan:
    """What each changed domain needs before the change shows."""

    restart: set[str] = field(default_factory=set)  # Apple processes to killall
    relaunch: dict[str, str] = field(default_factory=dict)  # bundle id -> app name, quit and reopened
    manual: dict[str, str] = field(default_factory=dict)  # bundle id -> app name, left to the user
    stuck: list[str] = field(default_factory=list)  # apps that didn't quit in time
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
            plan.manual[domain] = name


def plan_for(domains: set[str], running: dict[str, int], quit_all: bool = True) -> Plan:
    """Sort changed domains by what it takes to make each one take effect.
    Without quit_all, running apps with windows are left to the user."""
    plan = Plan()
    for domain in sorted(domains):
        classify(plan, domain, running)
    if quit_all:
        plan.relaunch.update(plan.manual)
        plan.manual = {}
    return plan


def report(plan: Plan, dry: bool) -> None:
    """Print what was (or, with --dry-run, would be) restarted."""
    lines = [
        ("would restart" if dry else "restarted", sorted(plan.restart)),
        ("would quit before applying, then reopen" if dry else "quit before applying, then reopened", [n for n in plan.relaunch.values() if n not in plan.stuck]),
        ("did not quit in time, so may undo their changes (quit them and run this again)", plan.stuck),
        (
            "running, so may undo their changes: quit these and run this again",
            list(plan.manual.values()),
        ),
        ("log out and back in for", plan.logout),
    ]
    for label, items in lines:
        if items:
            print(f"{label}: {', '.join(items)}", flush=True)


def main(argv: list[str]) -> None:
    """Quit the apps whose defaults differ, apply them, then reopen and restart."""
    unknown = [a for a in argv if a not in ("--dry-run", "--menu-bar-only")]
    if unknown:
        sys.exit(f"unknown argument: {' '.join(unknown)} (usage: mise run mac:defaults [--dry-run] [--menu-bar-only])")
    dry = "--dry-run" in argv
    mise = mise_path()
    domains = pending_domains(mise)
    if not domains:
        print("all macOS defaults already set; nothing to apply or relaunch")
        return
    print("changing: " + ", ".join(sorted(domains)), flush=True)
    running = running_apps()
    plan = plan_for(domains, running, quit_all="--menu-bar-only" not in argv)
    if dry:
        print("(dry run: not quitting or applying)", flush=True)
        report(plan, dry)
        return
    for bundle, name in plan.relaunch.items():
        print(f"quitting {name}", flush=True)
        if not quit_app(bundle, running[bundle]):
            plan.stuck.append(name)
    try:
        applied = subprocess.run([mise, "bootstrap", "macos", "defaults", "apply"], check=False)  # nosec B603 # nosemgrep
    finally:
        # Reopen what was quit even if the apply failed or was interrupted.
        for bundle in plan.relaunch:
            reopen(bundle)
    if applied.returncode != 0:
        sys.exit(applied.returncode)
    for proc in sorted(plan.restart):
        run([KILLALL, proc])
    report(plan, dry)


if __name__ == "__main__":
    main(sys.argv[1:])
