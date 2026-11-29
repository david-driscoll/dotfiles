#!/usr/bin/env python3
"""capture-app-defaults.py — print an app's preferences as a mise
[bootstrap.settings.macos.defaults] TOML table, ready to paste into
.config/mise/config.macos.toml.

    setup/capture-app-defaults.py com.ethanbills.DockDoor [more.domains ...]
    setup/capture-app-defaults.py --write [config.toml]

The first form only prints. --write refreshes, in place, every
[bootstrap.settings.macos.defaults."<bundle-id>"] block already in the config
(default: this checkout's .config/mise/config.macos.toml) from this Mac's
current settings, and touches nothing else in the file. It never runs
`defaults write` and never commits: the change waits in `git diff` for you to
review. The daily dev.mise.capture-app-defaults agent runs this form. Apps
whose plist isn't on this Mac keep their block as it is.

It reads the plist straight from disk (sandboxed apps' container copy wins
over a stale ~/Library/Preferences one), so types come out exactly as stored
(bool vs int vs real), which `defaults read` hides.

It drops keys that are machine state, not settings — window frames, menu-bar
icon positions, Sparkle updater bookkeeping, caches, timestamps, permission
prompts, licences and tokens — and anything mise can't write (binary data,
dates). Review the output before committing anyway: this repo is public, and
an app is free to keep something private under an innocent name. Values
that contain a UUID are dropped too: those ids are local to one Mac.
"""
from __future__ import annotations

import datetime
import plistlib
import re
import subprocess
import sys
from pathlib import Path

HOME = Path.home()

# Key patterns that are never worth syncing (state, secrets, per-machine).
SKIP_PATTERNS = [
    r"^NS(Window|StatusItem|Split ?View|Toolbar|Nav|OSP)",  # AppKit UI state
    r"^SU",  # Sparkle updater bookkeeping
    r"__DEFAULTS__",  # Defaults-library sync timestamps
    r"token|secret|password|licen[cs]e|serial|activation|receipt",
    r"^cached|^last|^has(Seen|Prompted|Launched)|firstLaunch|^launched$",
    r"launchAtLogin|isAutoStart",  # login items are managed by mise
    r"persisted|migrat|counter|usage$",
    r"^MASConfirmations$|^PathAt",
]
SKIP = re.compile("|".join(SKIP_PATTERNS), re.IGNORECASE)
# Values holding UUIDs (calendar, device, window ids) are local to one Mac.
UUID = re.compile(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}", re.IGNORECASE)


def plist_path(domain: str) -> Path:
    container = HOME / f"Library/Containers/{domain}/Data/Library/Preferences/{domain}.plist"
    plain = HOME / f"Library/Preferences/{domain}.plist"
    for p in (container, plain):
        if p.exists():
            return p
    return None


def toml_key(k: str) -> str:
    return k if re.fullmatch(r"[A-Za-z0-9_-]+", k) else '"' + k.replace("\\", "\\\\").replace('"', '\\"') + '"'


def toml_value(v):
    """Return a TOML literal, or None when mise couldn't write the value."""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return '"' + v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'
    if isinstance(v, (bytes, datetime.datetime)):
        return None
    if isinstance(v, list):
        items = [toml_value(x) for x in v]
        return None if None in items else "[" + ", ".join(items) + "]"
    if isinstance(v, dict):
        items = [(toml_key(k), toml_value(x)) for k, x in v.items()]
        if any(x is None for _, x in items):
            return None
        return "{ " + ", ".join(f"{k} = {x}" for k, x in items) + " }"
    return None


HEADER = re.compile(r'^\[bootstrap\.settings\.macos\.defaults\."([^"]+)"\]$')
DEFAULT_CONFIG = Path(__file__).resolve().parents[1] / ".config/mise/config.macos.toml"


def capture(domain: str):
    """Return (path, kept, dropped) for a domain, or None if it has no plist."""
    path = plist_path(domain)
    if path is None:
        return None
    try:
        with path.open("rb") as f:
            prefs = plistlib.load(f)
    except PermissionError:
        # macOS keeps other apps' sandbox containers from a launchd agent
        # (and `defaults export` there just returns an empty dict), so the
        # agent can't refresh sandboxed apps; a run from Terminal can.
        return None
    if not prefs:
        return None
    kept, dropped = [], []
    for k in sorted(prefs, key=str.lower):
        v = toml_value(prefs[k]) if not SKIP.search(k) else None
        if v is not None and UUID.search(v):
            v = None
        (kept if v is not None else dropped).append((k, v))
    return path, kept, dropped


def block(domain: str, kept) -> list[str]:
    return [f'[bootstrap.settings.macos.defaults."{domain}"]'] + [f"{toml_key(k)} = {v}" for k, v in kept]


def write(config: Path) -> None:
    """Refresh each per-app block in place. A block runs from its header to
    the next blank line, which is how this script writes them."""
    lines = config.read_text().split("\n")
    out, changed, i = [], [], 0
    while i < len(lines):
        m = HEADER.match(lines[i])
        if not m:
            out.append(lines[i])
            i += 1
            continue
        end = i
        while end < len(lines) and lines[end].strip():
            end += 1
        old, result = lines[i:end], capture(m.group(1))
        new = block(m.group(1), result[1]) if result else old
        if result and len(new) == 1 and len(old) > 1:
            # Never empty out a block: an unreadable or reset plist looks
            # like this, and committing it would throw the settings away.
            print(f"skip {m.group(1)}: nothing kept, leaving the block as it is")
            new, result = old, None
        if result is None:
            print(f"skip {m.group(1)}: no readable preferences (not installed here, or a sandboxed app under launchd)")
        elif new != old:
            changed.append(m.group(1))
        out += new
        i = end
    if not changed:
        print("no changes")
        return
    config.write_text("\n".join(out))
    print(f"updated {', '.join(changed)} in {config}")
    print("review with: git -C " + str(config.parents[2]) + " diff")
    note = f"App settings changed: {', '.join(changed)}. Review git diff in dotfiles."
    subprocess.run(["osascript", "-e", f'display notification "{note}" with title "capture-app-defaults"'], check=False)


def main(args: list[str]) -> None:
    if not args:
        sys.exit(__doc__)
    if args[0] == "--write":
        stamp = datetime.datetime.now().isoformat(timespec="seconds")
        print(f"===== {stamp}")
        write(Path(args[1]).expanduser() if len(args) > 1 else DEFAULT_CONFIG)
        return
    for domain in args:
        result = capture(domain)
        if result is None:
            sys.exit(f"no preferences file for {domain} (launch the app once?)")
        path, kept, dropped = result
        print(block(domain, kept)[0])
        print(f"# from {str(path).replace(str(HOME), '~')}; dropped: {', '.join(k for k, _ in dropped) or 'nothing'}")
        for line in block(domain, kept)[1:]:
            print(line)
        print()


if __name__ == "__main__":
    main(sys.argv[1:])
