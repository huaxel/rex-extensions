#!/usr/bin/env python3
"""Report programs run by an absolute path that some hosts do not have.

`rex.exec` searches PATH for a bare name and returns nil when the program is
missing, so `{ "test", ... }` works everywhere a `test` exists. `{ "/bin/test", ... }`
does not: on NixOS `/bin` holds only `sh`, and `/usr/bin` holds only `env`, so an
absolute path turns a present tool into a probe that always fails -- a binary
that "is not executable", a history file that "is not there", a port that looks
free. Each of those read as an ordinary answer, not as a missing tool.

What is checked is the program position of an argv: the first string after
`rex.exec({`, `run({` or `exec_ok(`. `/bin/sh` is allowed, because every POSIX
host has it. A program that is genuinely one platform's (macOS's `open`,
`scutil`) is allowed by name below, with the reason; a path in a candidate list
that is probed rather than run is not in the program position and is not seen.

    python3 test/tool_paths_check.py extensions/*/init.lua
"""

import re
import sys

PROGRAM = re.compile(r'(?:rex\.exec\(\s*\{|\brun\(\s*\{|\bexec_ok\()\s*"(/[^"]+)"')

ALLOWED = {
    "/bin/sh": "present on every POSIX host, NixOS included",
    # macOS-only on purpose: these paths are the platform's own, and the callers
    # treat nil (not run) as "not on this platform".
    "/usr/bin/open": "macOS's opener; callers handle nil",
    "/usr/sbin/scutil": "macOS's host name; callers handle nil",
}


def check(path):
    problems = []
    with open(path, encoding="utf-8") as handle:
        for number, line in enumerate(handle, 1):
            code = re.sub(r"--.*$", "", line)
            for match in PROGRAM.finditer(code):
                program = match.group(1)
                if program in ALLOWED:
                    continue
                name = program.rsplit("/", 1)[-1]
                problems.append(f"{path}:{number}: runs {program}; use \"{name}\" so PATH finds it")
    return problems


def main(paths):
    problems = [problem for path in paths for problem in check(path)]
    for problem in problems:
        print(problem)
    if problems:
        return 1
    print(f"ok   no program is run by a path a host may lack ({len(paths)} files)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
