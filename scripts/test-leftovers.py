#!/usr/bin/env python3
"""The Mac tests must leave no preferences file behind (104,000 had gathered in ~/Library/Preferences by 2027-01-02).

    python3 scripts/test-leftovers.py --sources          # no test opens a real suite: TestDefaults is the way
    python3 scripts/test-leftovers.py --before <list>    # write down the `<name>-<UUID>.plist` files there are
    python3 scripts/test-leftovers.py --after <list>     # fail when the run added one of ours

Only looks, never deletes. A new file counts as ours when the code or the tests contain its prefix; another program's
(they use such names too) is only mentioned.
"""
import pathlib
import re
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
PREFERENCES = pathlib.Path.home() / "Library/Preferences"
NAME = re.compile(r"(.*?)[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}\.plist")
HELPER = "TestDefaults.swift"


def files():
    return {p.name for p in PREFERENCES.iterdir() if NAME.fullmatch(p.name)}


def sources():
    bad = []
    for path in sorted((ROOT / "AIHubBarTests").rglob("*.swift")):
        if path.name == HELPER:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if re.search(r"UserDefaults(\.init)?\(", line) or "CFPreferencesSet" in line:
                bad.append(f"{path.relative_to(ROOT)}:{number}: {line.strip()}")
    if bad:
        print("Tests must use TestDefaults(), UserDefaults(suiteName:) leaves a file in ~/Library/Preferences:", *bad, sep="\n  ", file=sys.stderr)
    return not bad


def after(listing):
    known = set(pathlib.Path(listing).read_text(encoding="utf-8").splitlines())
    # The system writes preferences a little after the program that set them.
    time.sleep(5)
    new = sorted(files() - known)
    code = "\n".join(p.read_text(encoding="utf-8") for folder in ("AIHubBar", "AIHubBarTests") for p in (ROOT / folder).rglob("*.swift"))
    ours = [name for name in new if not (prefix := NAME.fullmatch(name)[1]) or f'"{prefix}' in code]
    others = [name for name in new if name not in ours]
    if others:
        print(f"Not ours, new during the run: {', '.join(others[:5])}")
    if ours:
        print(f"The tests left {len(ours)} files in ~/Library/Preferences:", *ours[:20], sep="\n  ", file=sys.stderr)
    else:
        print("The tests left no preferences file behind.")
    return not ours


arguments = sys.argv[1:]
if arguments == ["--sources"]:
    ok = sources()
elif len(arguments) == 2 and arguments[0] == "--before":
    pathlib.Path(arguments[1]).write_text("\n".join(sorted(files())), encoding="utf-8")
    ok = True
elif len(arguments) == 2 and arguments[0] == "--after":
    ok = after(arguments[1])
else:
    sys.exit(__doc__)
sys.exit(0 if ok else 1)
