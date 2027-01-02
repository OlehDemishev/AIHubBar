#!/usr/bin/env python3
"""Writes ui/tokens.css from docs/design/tokens.json (design D), the colours the Mac app and the phone app share.
`--check` only says whether it is current."""
import json
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parents[2]
tokens = json.loads((root / "docs/design/tokens.json").read_text(encoding="utf-8"))
target = root / "desktop/ui/tokens.css"


def colours(mode):
    for name, pair in tokens["base"].items():
        yield f"--d-{name}", pair[mode]
    for name, state in tokens["state"].items():
        yield f"--s-{name}", state[mode]
        yield f"--s-{name}-chip", state["chip"][mode]
        yield f"--s-{name}-text", state["chipText"][mode]
    for name, pair in tokens["limit"].items():
        yield f"--limit-{name}", pair[mode]


def block(mode, indent):
    return "\n".join(f"{indent}{name}: {value.lower()};" for name, value in colours(mode))


css = (
    "/* Written by scripts/tokens.py from docs/design/tokens.json: change it there. */\n"
    f":root {{\n{block('light', '  ')}\n}}\n\n"
    f"@media (prefers-color-scheme: dark) {{\n  :root {{\n{block('dark', '    ')}\n  }}\n}}\n"
)
if "--check" in sys.argv:
    if not target.exists() or target.read_text(encoding="utf-8") != css:
        sys.exit("ui/tokens.css is not current: run python3 scripts/tokens.py")
    print("ui/tokens.css is current")
else:
    target.write_bytes(css.encode("utf-8"))
