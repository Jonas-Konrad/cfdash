#!/usr/bin/env python3
"""Checks that every text in the code has a translation in every language, with the same number of placeholders."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def key(src, i):
    """Key of the Swift string that starts at the quote src[i]: every interpolation becomes %@."""
    out, i = "", i + 1
    while src[i] != '"':
        if src.startswith("\\(", i):
            depth, i = 1, i + 2
            while depth:
                if src[i] == '"':
                    i = src.index('"', i + 1)
                depth += (src[i] == "(") - (src[i] == ")")
                i += 1
            out += "%@"
        elif src[i] == "\\":
            out, i = out + src[i:i + 2], i + 2
        else:
            out, i = out + src[i], i + 1
    return out


used = set()
for folder in ("App", "Core", "Link", "Shared", "Share", "Broadcast"):
    for f in (ROOT / folder).rglob("*.swift"):
        s = f.read_text()
        used |= {key(s, m.end() - 1) for m in re.finditer(r'\btr\("', s)}

bad = 0
for f in sorted((ROOT / "Resources").glob("*.lproj/Localizable.strings")):
    if f.parent.name == "en.lproj":
        continue
    table = dict(re.findall(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', f.read_text(), re.M))
    problems = [f"missing: {k}" for k in sorted(used - set(table))]
    problems += [f"placeholders differ: {k}" for k, v in table.items() if len(re.findall(r"%(?:\d\$)?@", k)) != len(re.findall(r"%(?:\d\$)?@", v))]
    print(f"{f.parent.name}: {len(used & set(table))} of {len(used)} texts translated")
    for p in problems:
        print("  " + p)
    bad += len(problems)
sys.exit(1 if bad else 0)
