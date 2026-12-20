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
whose plist isn't on this Mac keep their block as it is. Values keyed by app
bundle id (PER_APP_KEYS; none at present) are merged: this Mac
updates the apps it has, and the other Mac's apps keep their entries. The
maps among them go in sub-tables after the block, one app per line. Blocks
that sit next to each other are kept in bundle-id order, keys in key order.

--write also regenerates the "menu bar layout" region (between the
`## >>> menu bar layout` and `## <<< menu bar layout` lines): every menu-bar
icon's position (`NSStatusItem Preferred Position <name>`), its System Settings >
Menu Bar "Allow in the Menu Bar" switch (`NSStatusItem VisibleCC <name>`),
and Control Center's per-Mac module settings (Wi-Fi, Sound, Battery, ...,
`-currentHost`), plus System Settings > Menu Bar itself (MENUBAR_SETTINGS:
auto-hide, icon spacing, the clock's options, the Input menu).

--write also refreshes `apps` in [bootstrap.settings.macos.dock] from the
Dock's app tiles, merged the same way as the per-app keys: this Mac decides
for apps it has, apps it doesn't have keep their place, and tiles whose app
is gone ("?" tiles) aren't added. Only icons of apps installed or running here, or Apple's,
are taken; entries it can't read right now (sandboxed apps under launchd, apps
only on the other Mac) are kept as they are.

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
import urllib.parse
from pathlib import Path

HOME = Path.home()

# Key patterns that are never worth syncing (state, secrets, per-machine).
SKIP_PATTERNS = [
    r"^NS(Window|StatusItem|Split ?View|Toolbar|Nav|OSP|OutlineView)",  # AppKit UI state
    r"^SU",  # Sparkle updater bookkeeping
    r"__DEFAULTS__",  # Defaults-library sync timestamps
    r"token|secret|password|licen[cs]e|serial|activation|receipt",
    r"^cached|(^|\.)last|^has(Seen|Prompted|Launched)|firstLaunch|firstSeen|^launched$",
    r"pending|ForBuild$|^total|^recent|ColumnSelection|PreferencesVersion$",  # run state
    r"firebase",  # analytics SDK state
    r"launchAtLogin|isAutoStart",  # login items are managed by mise
    r"persisted|migrat|counter|usage$",
    r"^MASConfirmations$|^PathAt",
]
SKIP = re.compile("|".join(SKIP_PATTERNS), re.IGNORECASE)
# Extra keys to leave out for one app (matched case-sensitively).
DOMAIN_SKIP = {
    # Thaw: which section each menu bar item is in, the items and displays it
    # has seen, and onboarding state. Thaw's docs list these as per-Mac, and
    # it rewrites them while running; its profiles are how they move (the
    # Profiles folder is linked into this repo as thaw/Profiles).
    "com.stonerl.Thaw": re.compile(
        r"^MenuBar|^(Stranded|Unresponsive|CannotComplete)MenuBarItems$|Bookmark$|^Display|^KnownDisplays$"
        r"|^dismissed|^OnboardingVersion$"
        r"|^RecordingAlertsReturned$|^SkippedModuleStandIns$"
    ),
}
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
        skip = SKIP.search(k) or (domain in DOMAIN_SKIP and DOMAIN_SKIP[domain].search(k))
        v = toml_value(prefs[k]) if not skip else None
        if v is not None and UUID.search(v):
            v = None
        (kept if v is not None else dropped).append((k, v))
    return path, kept, dropped


# Keys whose value is keyed by app bundle id, so each Mac only knows about the
# apps installed on it. --write merges these instead of replacing them: this
# Mac decides for apps it has, the config keeps entries for apps it doesn't,
# and keys are sorted so both Macs write the same text. The maps among them are
# written as sub-tables ([...defaults."<bundle-id>".<key>], one app per line)
# after the block's own keys, so a diff shows the apps that changed.
PER_APP_KEYS: dict[str, set[str]] = {
    # Hidden Bar's pinnedSections / nativeVisibilityLastSections / pinnedDragLocks
    # were the only ones; Thaw, which replaced it, keeps its layout out of reach
    # (see DOMAIN_SKIP). Add "<bundle id>": {"<key>", ...} to use this again.
}
_DICT_ITEM = re.compile(r'"((?:[^"\\]|\\.)*)" = (-?\d+(?:\.\d+)?|true|false|"(?:[^"\\]|\\.)*")')
_LIST_ITEM = re.compile(r'"((?:[^"\\]|\\.)*)"')


def parse_per_app(literal: str):
    """Parse the flat inline table / string array this script writes for
    PER_APP_KEYS (no tomllib: the launchd agent runs the system Python 3.9)."""
    literal = literal.strip()
    if literal.startswith("{"):
        return dict(_DICT_ITEM.findall(literal))
    if literal.startswith("["):
        return _LIST_ITEM.findall(literal)
    return None


def render_per_app(value) -> str:
    if isinstance(value, dict):
        return "{ " + ", ".join(f'"{k}" = {v}' for k, v in sorted(value.items(), key=lambda e: e[0].lower())) + " }"
    return "[" + ", ".join(f'"{x}"' for x in sorted(value, key=str.lower)) + "]"


def merge_per_app(domain: str, kept, old_lines: list[str]):
    keys = PER_APP_KEYS.get(domain)
    if not keys:
        return kept
    old, table = {}, None
    for line in old_lines[1:]:
        sub = subtable_key(domain, line)
        if sub is not None:
            table = old[sub] = {} if sub in keys else None
            continue
        if table is not None:
            table.update(_DICT_ITEM.findall(line))
            continue
        m = re.match(r'^("?)([^"=]+?)\1 = (.+)$', line)
        if m and m.group(2) in keys:  # also the inline form older versions wrote
            old[m.group(2)] = parse_per_app(m.group(3))
    running, present = running_bundle_ids(), {}

    def here(bundle_id: str) -> bool:
        if bundle_id not in present:
            present[bundle_id] = app_present(bundle_id, running)
        return present[bundle_id]

    merged, seen = [], set()
    for k, v in kept:
        if k in keys:
            seen.add(k)
            new, prev = parse_per_app(v), old.get(k)
            if isinstance(new, dict) and isinstance(prev, dict):
                new = {**{a: s for a, s in prev.items() if a not in new and not here(a)}, **new}
            elif isinstance(new, list) and isinstance(prev, list):
                new = new + [a for a in prev if a not in new and not here(a)]
            if new is not None:
                v = render_per_app(new)
        merged.append((k, v))
    # This Mac's app doesn't store the key at all (an older version): keep the
    # config's value as it is rather than dropping it.
    for k, prev in old.items():
        if k not in seen and prev is not None:
            merged.append((k, render_per_app(prev)))
    return sorted(merged, key=lambda e: e[0].lower())


def subtable_key(domain: str, line: str):
    """The key a `[...defaults."<domain>".<key>]` header line names, else None."""
    prefix = f'[bootstrap.settings.macos.defaults."{domain}".'
    if not (line.startswith(prefix) and line.endswith("]")):
        return None
    key = line[len(prefix) : -1]
    return key[1:-1].replace('\\"', '"').replace("\\\\", "\\") if key.startswith('"') else key


def block_end(lines: list[str], start: int, domain: str) -> int:
    """Index just past a block: its header and keys up to the next blank
    line, plus each sub-table of the same domain that follows one blank line."""
    end = start
    while True:
        while end < len(lines) and lines[end].strip():
            end += 1
        if end + 1 < len(lines) and subtable_key(domain, lines[end + 1]) is not None:
            end += 1
        else:
            return end


def block(domain: str, kept) -> list[str]:
    header = f'[bootstrap.settings.macos.defaults."{domain}"'
    lines, tables = [header + "]"], []
    for k, v in kept:
        if k in PER_APP_KEYS.get(domain, ()) and v.startswith("{"):
            tables += ["", f"{header}.{toml_key(k)}]"] + [f'"{a}" = {s}' for a, s in _DICT_ITEM.findall(v)]
        else:
            lines.append(f"{toml_key(k)} = {v}")
    return lines + tables


def sort_blocks(out: list[str], spans) -> bool:
    """Put each run of per-app blocks (blocks with one blank line between
    them) in bundle-id order, ignoring case. `spans` are (start, end, domain)
    indexes into `out`; a sort moves lines only within a run."""
    moved, i = False, 0
    while i < len(spans):
        j = i
        while j + 1 < len(spans) and spans[j + 1][0] == spans[j][1] + 1 and out[spans[j][1]] == "":
            j += 1
        run = spans[i : j + 1]
        ordered = sorted(run, key=lambda span: span[2].lower())
        if ordered != run:
            lines = []
            for start, end, _ in ordered:
                lines += out[start:end] + [""]
            out[run[0][0] : run[-1][1]] = lines[:-1]
            moved = True
        i = j + 1
    return moved


def write(config: Path) -> None:
    """Refresh each per-app block in place. A block runs from its header to
    the next blank line (and on through its sub-tables, see block_end),
    which is how this script writes them."""
    lines = config.read_text().split("\n")
    out, changed, spans, i = [], [], [], 0
    while i < len(lines):
        m = HEADER.match(lines[i])
        if not m:
            out.append(lines[i])
            i += 1
            continue
        end = block_end(lines, i, m.group(1))
        old, result = lines[i:end], capture(m.group(1))
        new = block(m.group(1), merge_per_app(m.group(1), result[1], old)) if result else old
        if result and len(new) == 1 and len(old) > 1:
            # Never empty out a block: an unreadable or reset plist looks
            # like this, and committing it would throw the settings away.
            print(f"skip {m.group(1)}: nothing kept, leaving the block as it is")
            new, result = old, None
        if result is None:
            print(f"skip {m.group(1)}: no readable preferences (not installed here, or a sandboxed app under launchd)")
        elif new != old:
            changed.append(m.group(1))
        spans.append((len(out), len(out) + len(new), m.group(1)))
        out += new
        i = end
    if sort_blocks(out, spans):
        changed.append("per-app block order")
    if DOCK_HEADER in out:
        a = out.index(DOCK_HEADER)
        b = a
        while b < len(out) and out[b].strip():
            b += 1
        table = dock_table(out[a:b])
        if table != out[a:b]:
            changed.append("Dock apps")
            out[a:b] = table
    if MENUBAR_BEGIN in out and MENUBAR_END in out:
        a, b = out.index(MENUBAR_BEGIN), out.index(MENUBAR_END)
        region = menubar_region(out[a + 1 : b])
        if region != out[a + 1 : b]:
            changed.append("menu bar layout")
            out[a + 1 : b] = region
    if not changed:
        print("no changes")
        return
    config.write_text("\n".join(out))
    print(f"updated {', '.join(changed)} in {config}")
    print("review with: git -C " + str(config.parents[2]) + " diff")
    note = f"App settings changed: {', '.join(changed)}. Review git diff in dotfiles."
    subprocess.run(["osascript", "-e", f'display notification "{note}" with title "capture-app-defaults"'], check=False)


DOCK_HEADER = "[bootstrap.settings.macos.dock]"


def dock_apps():
    """The Dock's app tiles, in order, as paths; None if unreadable."""
    prefs = load(HOME / "Library/Preferences/com.apple.dock.plist")
    if prefs is None or not isinstance(prefs.get("persistent-apps"), list):
        return None
    paths = []
    for tile in prefs["persistent-apps"]:
        url = tile.get("tile-data", {}).get("file-data", {}).get("_CFURLString", "")
        if url.startswith("file://"):
            paths.append(urllib.parse.unquote(url[len("file://") :]).rstrip("/"))
    return paths


def dock_table(lines: list[str]) -> list[str]:
    """Rewrite the dock table's `apps` array from this Mac's Dock. Apps that
    aren't installed here keep their place from the config (after the app
    before them), and tiles whose app is gone (a "?" tile) aren't added."""
    new = dock_apps()
    if new is None:
        return lines
    start = next((i for i, l in enumerate(lines) if re.match(r"^apps\s*=", l)), None)
    old, end = [], start
    if start is not None:
        end = start
        while "]" not in lines[end]:
            end += 1
        old = _LIST_ITEM.findall("\n".join(lines[start : end + 1]))
    here = lambda p: Path(p).exists()  # noqa: E731
    merged = [p for p in new if here(p)]
    for i, p in enumerate(old):
        if p in merged or here(p):
            continue
        before = next((q for q in reversed(old[:i]) if q in merged), None)
        merged.insert(merged.index(before) + 1 if before else 0, p)
    if not merged:
        return lines  # never empty the Dock
    body = ["apps = ["] + [f'    "{p}",' for p in merged] + ["]"]
    if start is None:
        return lines + body
    return lines[:start] + body + lines[end + 1 :]


MENUBAR_BEGIN = "## >>> menu bar layout"
MENUBAR_END = "## <<< menu bar layout"
STATUS_KEY = re.compile(r"^NSStatusItem (Preferred Position|VisibleCC|Visible) (.+)$")
# Apple's own legacy "Visible Item-N" slots are leftovers, not settings.
APPLE_LEGACY_SLOT = re.compile(r"^NSStatusItem Visible Item-\d+$")
CC_BYHOST = re.compile(r"^com\.apple\.controlcenter\.[0-9A-F-]{36}\.plist$", re.IGNORECASE)
ENTRY = re.compile(r'^\s*\{ domain = "([^"]+)", key = "([^"]+)",(?: host = "(current)",)? value = (.+) \},$')


def running_bundle_ids() -> set[str]:
    r = subprocess.run(["/usr/bin/lsappinfo", "list"], capture_output=True, text=True)
    return set(re.findall(r'bundleID="([^"]+)"', r.stdout))


def app_present(domain: str, running: set[str]) -> bool:
    if domain.startswith("com.apple.") or domain in running:
        return True
    r = subprocess.run(["/usr/bin/mdfind", f"kMDItemCFBundleIdentifier == '{domain}'"], capture_output=True, text=True)
    return bool(r.stdout.strip())


def scalar(v):
    """TOML literal for a bool/int/float, else None."""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    return None


def load(path: Path):
    try:
        with path.open("rb") as f:
            d = plistlib.load(f)
        return d if isinstance(d, dict) and d else None
    except (OSError, plistlib.InvalidFileException, ValueError):
        return None


def menubar_capture():
    """Return ({(domain, key, host): value}, set of (domain, host) read)."""
    running = running_bundle_ids()
    entries, readable = {}, set()
    # mise writes a sandboxed app's domain into its container, so for those
    # apps only the container copy's keys can be applied. (Control Center
    # also writes "Allow in the Menu Bar" into the plain ~/Library copy of a
    # sandboxed app, where mise can't reach it: those are left out.)
    containers = {c.name: c / f"Data/Library/Preferences/{c.name}.plist" for c in (HOME / "Library/Containers").glob("*")}
    containers = {d: p for d, p in containers.items() if p.exists()}
    files = [(p.stem, p) for p in (HOME / "Library/Preferences").glob("*.plist") if p.stem not in containers]
    files += list(containers.items())
    for domain, path in files:
        if not path.exists():
            continue
        prefs = load(path)
        if prefs is None:
            continue
        keys = [k for k in prefs if STATUS_KEY.match(k)]
        if not keys or not app_present(domain, running):
            continue
        readable.add((domain, None))
        for k in keys:
            v = scalar(prefs[k])
            if v is None or UUID.search(k) or (domain.startswith("com.apple.") and APPLE_LEGACY_SLOT.match(k)):
                continue
            entries[(domain, k, None)] = v
    for path in (HOME / "Library/Preferences/ByHost").glob("com.apple.controlcenter.*.plist"):
        if not CC_BYHOST.match(path.name):
            continue
        prefs = load(path)
        if prefs is None:
            continue
        readable.add(("com.apple.controlcenter", "current"))
        for k, val in prefs.items():
            v = scalar(val)
            if v is not None and not SKIP.search(k):
                entries[("com.apple.controlcenter", k, "current")] = v
    for domain, host, keys in MENUBAR_SETTINGS:
        prefs = load(settings_path(domain, host))
        if prefs is None:
            continue
        readable.add((domain, host))
        for k, val in prefs.items():
            v = scalar(val)
            # Listed keys bypass SKIP: NSStatusItemSpacing looks like UI state to it.
            if v is not None and (k in keys if keys else not SKIP.search(k)):
                entries[(domain, k, host)] = v
    return entries, readable


# System Settings > Menu Bar (and the clock's options) that live outside the
# NSStatusItem keys: (domain, host, keys), where keys=None takes every scalar.
MENUBAR_SETTINGS = [
    # "Automatically hide and show the menu bar", Fast User Switching menu style
    ("NSGlobalDomain", None, {"_HIHideMenuBar", "AppleMenuBarVisibleInFullscreen", "userMenuExtraStyle"}),
    # icon spacing and highlight padding (per Mac, `defaults -currentHost`)
    ("NSGlobalDomain", "current", {"NSStatusItemSpacing", "NSStatusItemSelectionPadding"}),
    ("com.apple.menuextra.clock", None, None),  # date, seconds, AM/PM, analog, ...
    ("com.apple.TextInputMenu", None, {"visible"}),  # Input menu (keyboard layouts)
]


def hardware_uuid() -> str:
    r = subprocess.run(["/usr/sbin/ioreg", "-rd1", "-c", "IOPlatformExpertDevice"], capture_output=True, text=True)
    m = re.search(r'"IOPlatformUUID" = "([^"]+)"', r.stdout)
    return m.group(1) if m else ""


def settings_path(domain: str, host) -> Path:
    name = ".GlobalPreferences" if domain == "NSGlobalDomain" else domain
    if host:
        return HOME / f"Library/Preferences/ByHost/{name}.{hardware_uuid()}.plist"
    return HOME / f"Library/Preferences/{name}.plist"


def menubar_region(old_lines: list[str]) -> list[str]:
    """Rebuild the region body, keeping old entries for anything unreadable."""
    old = {}
    for line in old_lines:
        m = ENTRY.match(line)
        if m:
            old[(m.group(1), m.group(2), m.group(3))] = m.group(4)
    entries, readable = menubar_capture()
    for (domain, key, host), v in old.items():
        if (domain, host) not in readable:
            entries[(domain, key, host)] = v
    if not entries:
        return old_lines
    def q(x):
        return '"' + x.replace("\\", "\\\\").replace('"', '\\"') + '"'
    body = ["[bootstrap.settings.macos]", "defaults_entries = ["]
    for (domain, key, host), v in sorted(entries.items(), key=lambda e: (e[0][0].lower(), e[0][2] or "", e[0][1].lower())):
        h = ' host = "current",' if host else ""
        body.append(f"    {{ domain = {q(domain)}, key = {q(key)},{h} value = {v} }},")
    body.append("]")
    return body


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
