#!/usr/bin/env python3
"""Every use of the old product name that remains, each with its reason.

    gate.py            fails on a use that is not listed in remaining.tsv, or on one too many
    gate.py --list     writes remaining.tsv anew, keeping the reasons (say why for the new ones)

The classes are those of inventory.py. The tool sense (cargo build) and the ordinary word are
not counted. desktop/ follows with the Swift module.
"""
import collections
import pathlib
import sys

import inventory

LIST = pathlib.Path(__file__).with_name("remaining.tsv")
NOT_COUNTED = ("tool, stays", "ordinary word, look")
OWN = ("scripts/rename/", "scripts/rename-everything", "scripts/test_rename_everything.py", "scripts/test_rename_gate.py", "desktop/", "scripts/install-desktop")


def found():
    counts = collections.Counter()
    for path in inventory.tracked():
        if path.startswith(OWN):
            continue
        try:
            text = pathlib.Path(path).read_text(encoding="utf-8")
        except (UnicodeDecodeError, IsADirectoryError, FileNotFoundError):
            continue
        for line in text.split("\n"):
            for name, _ in inventory.classify(line):
                if name not in NOT_COUNTED:
                    counts[name, path] += 1
    return counts


def listed():
    rows = {}
    if LIST.exists():
        for line in LIST.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#"):
                name, path, count, why = line.split("\t")
                rows[name, path] = (int(count), why)
    return rows


def problems():
    rows = listed()
    out = []
    for (name, path), count in sorted(found().items()):
        allowed, why = rows.get((name, path), (0, ""))
        if count > allowed:
            out.append(f"{path}: {count} uses of class \'{name}\', {allowed} are listed")
        elif not why:
            out.append(f"{path}: no reason is given for class \'{name}\'")
    return out


def main():
    if "--list" in sys.argv:
        rows = listed()
        lines = ["# class, file, how many, why it stays"]
        for (name, path), count in sorted(found().items()):
            lines.append(f"{name}\t{path}\t{count}\t{rows.get((name, path), (0, ''))[1]}")
        LIST.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return 0
    found_problems = problems()
    print("\n".join(found_problems) or "every use is listed")
    return 1 if found_problems else 0


if __name__ == "__main__":
    sys.exit(main())
