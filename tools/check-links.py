#!/usr/bin/env python3
"""Checks that every relative Markdown link in this repository resolves to a
file or folder. Exits 1 and lists the broken ones if any don't."""
import pathlib
import re
import sys

top = pathlib.Path(__file__).resolve().parent.parent
link = re.compile(r"\[[^\]]*\]\(([^)\s]+)\)")
bad = []
for md in sorted(top.rglob("*.md")):
    if ".git" in md.parts:
        continue
    text = md.read_text()
    # Links inside code blocks and inline code aren't links.
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    text = re.sub(r"`[^`\n]*`", "", text)
    for target in link.findall(text):
        if re.match(r"^[a-z][a-z0-9+.-]*:", target) or target.startswith("#"):
            continue
        path = target.split("#", 1)[0]
        if not (md.parent / path).exists():
            bad.append(f"{md.relative_to(top)}: {target}")
for b in bad:
    print("broken:", b)
print(f"{'ok' if not bad else 'FAIL'}: relative links checked")
sys.exit(1 if bad else 0)
