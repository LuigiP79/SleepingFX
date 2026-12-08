#!/usr/bin/env python3
"""Checks that every user-visible text in the Swift sources has a translation.

Keys are the English texts used in the code: L("…") calls and the first literal of the
SwiftUI labels Text, Button, Toggle, Menu, Section, Label, LabeledContent, Link and .help. For every
<language>.lproj/Localizable.strings except English it reports:
  - keys used in the code without a translation;
  - translations whose key is no longer used;
  - translations whose placeholders (%@, %d…) differ from the key's;
  - interpolation inside a localized literal (it would change the key at runtime).

Usage: Tools/check_localization.py   (exit code 1 if anything is wrong)
"""
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / "SleepingFX"
RESOURCES = SOURCES / "Resources"
CALL = re.compile(r'(?<![A-Za-z0-9_])(?:L|Text|Button|Toggle|Menu|Section|Label|LabeledContent|Link|\.help)\(\s*"')
PLACEHOLDER = re.compile(r"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:ll|l|h|hh|q|z|t|j)?[@dDiuUxXoOfeEgGcCsSaA]")


def read_literal(text, start):
    """Reads the Swift string literal whose opening quote is at text[start]."""
    i, out = start + 1, []
    while i < len(text):
        c = text[i]
        if c == "\\":
            nxt = text[i + 1]
            if nxt == "(":
                return None, i  # interpolation
            out.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\"}.get(nxt, nxt))
            i += 2
        elif c == '"':
            return "".join(out), i + 1
        else:
            out.append(c)
            i += 1
    raise ValueError("unterminated string")


def used_keys():
    keys, problems = {}, []
    for path in sorted(SOURCES.rglob("*.swift")):
        text = path.read_text()
        for match in CALL.finditer(text):
            line_start = text.rfind("\n", 0, match.start()) + 1
            if "//" in text[line_start:match.start()]:
                continue  # inside a comment
            quote = match.end() - 1
            line = text.count("\n", 0, quote) + 1
            key, _ = read_literal(text, quote)
            where = f"{path.relative_to(ROOT)}:{line}"
            if key is None:
                problems.append(f"{where}: interpolation inside a localized literal")
            else:
                keys.setdefault(key, where)
    return keys, problems


def load_strings(path):
    out = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(path)],
                         check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def main():
    keys, problems = used_keys()
    for lproj in sorted(RESOURCES.glob("*.lproj")):
        if lproj.stem == "en":
            continue
        table = load_strings(lproj / "Localizable.strings")
        for key, where in sorted(keys.items(), key=lambda kv: kv[1]):
            if key not in table:
                problems.append(f"{where}: no {lproj.stem} translation for {key!r}")
            elif sorted(PLACEHOLDER.findall(key)) != sorted(PLACEHOLDER.findall(table[key])):
                problems.append(f"{lproj.stem}: placeholders differ for {key!r} → {table[key]!r}")
        for key in sorted(set(table) - set(keys)):
            problems.append(f"{lproj.stem}: unused translation {key!r}")
    for problem in problems:
        print(problem)
    print(f"{len(keys)} texts, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
