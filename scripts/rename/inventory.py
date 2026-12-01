#!/usr/bin/env python3
"""Lists every use of the old product name in tracked files, by class.

    inventory.py [--full]   counts by class and file, or every line

The rename and the search gate in the tests both read the classes here, so they
can not disagree. Upstream copies under vendor are never looked at.
"""
import collections
import re
import subprocess
import sys

# First match wins, so the narrow ones stand before the word itself.
CLASSES = [
    ("env", r"\bBUILD_RT(?:_[A-Z0-9_]+)?\b"),
    ("crate", r"\bbuild[_-]cli\b|\bbuild-cli=|CARGO_BIN_EXE_build-cli"),
    ("launchd", r"\bdev\.build\.[a-zA-Z_.*-]+"),
    ("socket", r"\bbuild(?:-client)?\.sock\b|\bbuild-server\.log\b|\bbuild-handoff[-a-z*]*"),
    ("hook", r"\bbuild-agent-state\b[.\w*]*"),
    ("plugin", r"\bbuild-plugin\.toml\b"),
    ("skill", r"skills/build\b"),
    ("directory", r"\.config/build(?:-dev)?\b|\bbuild-dev\b|\.local/(?:state|share)/build(?:-work)?\b"),
    ("schema", r"\bbuild-api\.schema\.json\b"),
    ("source tag", r"\bbuild:(?:claude|codex|pi|omp|opencode|gemini|copilot|cursor|droid|kimi|hermes|kilo|qwen|amp|grok|devin|custom|[a-z_]+)\b"),
    ("swift module", r"\bBuild(?:Core|UI|Desktop|TestRuntime)(?:Tests)?\b|\bbuild-desktop\b|\bBuild\.app\b|\bbuild\.app\b"),
    ("thread name", r"\"build-[a-z-]+\""),
    ("old product", r"\bherdr\b|\bHERDR_[A-Z_]+\b|\bvcer\b"),
    ("tool, stays", r"\b(?:cargo|swift|xcodebuild|nix|npm|bun|pnpm|zig|docker|go) (?:-[^ ]+ )*build\b|\bbuild\.rs\b|\bbuild-(?:dependencies|essential|script|system|time|std)\b|\bbuild(?:_script|Inputs|RustPackage|Phase)\b|\.build/|\bbuild/\b|\bbuild_id\b"),
    ("command", r"(?:`|\$ |\"|'|^\s*|! |exec )build (?:agent|pane|tab|workspace|session|server|runtime|handoff|integration|update|attach|worktree|terminal|api|config|machine|plugin|remote|status|wait|ui|popup|layout|channel|--[a-z-]+)\b"),
    ("product name", r"\bbuild(?:'s)?\b(?=[ ,.:;)`\"']|$)"),
]
COMPILED = [(name, re.compile(pattern)) for name, pattern in CLASSES]
# The verb and the noun of making software, which are no name.
ORDINARY = re.compile(
    r"\b(?:to|can|not|then|and|will|must|should|never|only|or|debug|release|test|a|the|this|new|clean|dev|local|each|every|"
    r"same|your|full|old|stable|nightly|preview|failed|source|from-source|rust|app|last) builds?\b"
    r"|\bbuild (?:a|an|the|it|them|from|on|with|in|for|and|is|was|failed|fails|time|flags?|target|profile|output|artifacts?|"
    r"directory|metadata|number|version|type|step|script|config|matrix|cache|job|command|your|this|up|one|id|info)\b",
    re.I)


def tracked():
    out = subprocess.run(["git", "ls-files", "-z"], capture_output=True, check=True).stdout.decode()
    for path in out.split("\0"):
        if path and not path.startswith(("vendor/", "desktop/vendor/")) and path != "scripts/rename/inventory.py":
            yield path


def classify(line):
    taken = []
    for name, pattern in COMPILED:
        for match in pattern.finditer(line):
            if any(match.start() < end and start < match.end() for start, end in taken):
                continue
            taken.append(match.span())
            found = name
            if name == "product name":
                around = line[max(0, match.start() - 14): match.end() + 14]
                if any(m.start() <= match.start() - max(0, match.start() - 14) < m.end() for m in ORDINARY.finditer(around)):
                    found = "ordinary word, look"
            yield found, match.group(0)


def main():
    full = "--full" in sys.argv
    counts = collections.Counter()
    files = collections.defaultdict(collections.Counter)
    for path in tracked():
        try:
            text = open(path, encoding="utf-8").read()
        except (UnicodeDecodeError, IsADirectoryError, FileNotFoundError):
            continue
        for number, line in enumerate(text.split("\n"), 1):
            for name, word in classify(line):
                counts[name] += 1
                files[name][path] += 1
                if full:
                    print(f"{name}\t{path}:{number}\t{word}")
    if full:
        return
    print("# Every use of the old name, by class\n")
    print("| class | uses | files |\n|---|---|---|")
    for name, count in counts.most_common():
        print(f"| {name} | {count} | {len(files[name])} |")
    for name, _ in counts.most_common():
        print(f"\n## {name}\n")
        for path, count in files[name].most_common(12):
            print(f"- {count} {path}")
        if len(files[name]) > 12:
            print(f"- and {len(files[name]) - 12} more files")


if __name__ == "__main__":
    main()
