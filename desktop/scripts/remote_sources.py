#!/usr/bin/env python3
"""The programs AI Hub Bar puts on another computer reached over SSH, taken from the Mac app's sources.

The Mac keeps them as Swift raw strings: `RemoteScript.helper` (AIHubBar/Services/RemoteScript.swift, the helper that
`watch`es the hook's files there) and `HookScript.source` (AIHubBar/Services/HookScript.swift, the hook itself). The
Windows and Linux app installs the very same programs on the very same computers, so it must never carry other ones:
this script writes them to `core/remote/helper.py` and `core/remote/hook.py`, which `core/src/remote.rs` includes, and
`--check` fails when they differ from the Mac's — CI runs it, as it does `strings.py --check`.

Swift strips the closing delimiter's indentation from every line of a multi-line string; so does this script. The
strings have no interpolation (`\\#(`): that is checked too.
"""

import re
import sys
from pathlib import Path

DESKTOP = Path(__file__).resolve().parent.parent
MAC = DESKTOP.parent / "AIHubBar" / "Services"
OUT = DESKTOP / "core" / "remote"

SOURCES = [
    (MAC / "RemoteScript.swift", "    static let helper = #\"\"\"\n", OUT / "helper.py"),
    (MAC / "HookScript.swift", "    static let source = #\"\"\"\n", OUT / "hook.py"),
]


def raw_string(path, opening):
    text = path.read_text(encoding="utf-8")
    start = text.index(opening) + len(opening)
    match = re.compile(r'^( *)"""#$', re.M).search(text, start)
    if not match:
        raise SystemExit(f"{path.name}: the raw string has no end")
    body = text[start:match.start()]
    indent = match.group(1)
    lines = []
    for number, line in enumerate(body.split("\n")[:-1], 1):
        if line.strip() == "":
            lines.append("")
        elif line.startswith(indent):
            lines.append(line[len(indent):])
        else:
            raise SystemExit(f"{path.name}: line {number} of the string is not indented like its end")
    value = "\n".join(lines)
    if "\\#(" in value:
        raise SystemExit(f"{path.name}: the string interpolates; this script can't copy it")
    return value


def mac_format():
    text = (MAC / "RemoteScript.swift").read_text(encoding="utf-8")
    return int(re.search(r"static let format = (\d+)", text).group(1))


def main():
    check = "--check" in sys.argv[1:]
    stale = []
    for path, opening, out in SOURCES:
        value = raw_string(path, opening)
        if out.name == "helper.py":
            found = re.search(r"^FORMAT = (\d+)$", value, re.M)
            if not found or int(found.group(1)) != mac_format():
                raise SystemExit("helper.py's FORMAT is not RemoteScript.format")
        current = out.read_text(encoding="utf-8") if out.exists() else None
        if current != value:
            stale.append(out.name)
            if not check:
                out.parent.mkdir(parents=True, exist_ok=True)
                out.write_text(value, encoding="utf-8", newline="\n")
    if check and stale:
        raise SystemExit("not the Mac's: " + ", ".join(stale) + " — run python3 scripts/remote_sources.py")
    print(f"remote programs: format {mac_format()}, " + ("current" if not stale else "written: " + ", ".join(stale)))


if __name__ == "__main__":
    main()
