#!/usr/bin/env python3
"""Check that the package recipe substitutes text the Lua source still has.

`nix/browser.nix` copies extensions/rex-ladybird/init.lua into the package and
runs `substitute --replace-fail` over the copy, turning bare tool names into
absolute store paths. `--replace-fail` stops the build when a source string has
moved, so that drift is loud -- but only on a Linux host with the pinned input.
In the default gate the same drift is silence: the portable-tool rename in
f8e9166 passed `bash test/ephemeral_contract.sh` and broke the hosted build, and
eecc10f moved the anchors to match.

Every operand here comes from the recipe, so a deliberate change to the recipe
keeps this in step. Only the shape the recipe uses today is parsed: one
`substitute` line naming RECIPE_SOURCE, then one `--replace-fail 'source'
'target'` per continuation line. Anything else is reported, not skipped, because
a quiet skip is how the stanza drifts: a dropped backslash strands a replacement
line in a command of its own, a space after a continuation backslash ends the
command early, and an empty source operand occurs in every file. This is not a
Nix or shell parser: it cannot show a substitution is right, or that the packaged
copy behaves. The pinned Linux build stays the authority for that.

The command is found by the exact source token the recipe names, not by the file
name the command line supplies, so a scratch copy under any name still finds the
recipe command that would rewrite it. Only the Lua path's content is read.

    python3 test/nix_substitutions_check.py nix/browser.nix extensions/rex-ladybird/init.lua
"""

import re
import sys

USAGE = "usage: python3 test/nix_substitutions_check.py RECIPE LUA_SOURCE"

# The one source the recipe substitutes. This is deliberately the guard for that
# stanza, so the token is pinned rather than generalised: a recipe naming another
# file is a recipe this check cannot vouch for.
RECIPE_SOURCE = "${../extensions/rex-ladybird/init.lua}"

REPLACEMENT = re.compile(r"--replace-fail '([^']*)' '([^']*)'")


def read_text(path, problems):
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except OSError as error:
        problems.append(f"{path}: cannot be read: {error.strerror}")
        return None


def command_lines(lines, start, recipe, problems):
    """Return [(number, body)] for the continued command at `start`, or []."""
    collected = []
    for index in range(start, len(lines)):
        line = lines[index]
        if line != line.rstrip():
            problems.append(f"{recipe}:{index + 1}: trailing whitespace, which the shell does not "
                            f"read as a continuation: {line!r}")
            return []
        continues = line.endswith("\\")
        collected.append((index + 1, line[:-1].rstrip() if continues else line))
        if not continues:
            return collected
    problems.append(f"{recipe}:{start + 1}: the substitute command continues past "
                    "the end of the file")
    return []


def check(recipe, source_path):
    problems = []
    recipe_text = read_text(recipe, problems)
    lua_text = read_text(source_path, problems)
    if recipe_text is None or lua_text is None:
        return problems

    lines = recipe_text.splitlines()
    opening = ["substitute", RECIPE_SOURCE]
    openings = [i for i, line in enumerate(lines) if line.split()[:2] == opening]
    if not openings:
        problems.append(f"{recipe}: no substitute command names {RECIPE_SOURCE}")
        return problems
    if len(openings) > 1:
        where = ", ".join(str(index + 1) for index in openings)
        problems.append(f"{recipe}: {RECIPE_SOURCE} is the source of {len(openings)} "
                        f"substitute commands (lines {where}); expected one")
        return problems

    collected = command_lines(lines, openings[0], recipe, problems)
    if problems:
        return problems
    number, head = collected[0]
    if len(head.split()) != 3:
        problems.append(f"{recipe}:{number}: unsupported substitute form, expected "
                        f"'substitute SOURCE DEST': {head}")
        return problems
    if len(collected) == 1:
        problems.append(f"{recipe}:{number}: the substitute command has no --replace-fail line")
        return problems

    pairs = []
    for number, body in collected[1:]:
        match = REPLACEMENT.fullmatch(body.strip())
        if match is None:
            problems.append(f"{recipe}:{number}: unsupported replacement, expected "
                            f"--replace-fail 'SOURCE' 'TARGET': {body.strip()}")
            return problems
        if not match.group(1):
            problems.append(f"{recipe}:{number}: empty --replace-fail source operand, "
                            "which occurs in every file")
            return problems
        pairs.append((number, match.group(1)))

    # A replacement line whose predecessor lost its backslash is a command of its
    # own to the shell, and absent from the substitutions read above.
    last = collected[-1][0]
    ahead = [i for i, line in enumerate(lines[last:], start=last + 1) if line.strip()]
    if ahead and lines[ahead[0] - 1].split()[:1] == ["--replace-fail"]:
        problems.append(f"{recipe}:{ahead[0]}: this --replace-fail line is stranded; "
                        "the line before it does not continue")
        return problems

    for number, operand in pairs:
        if operand not in lua_text:
            problems.append(f"{recipe}:{number}: {operand!r} is not in {source_path}; "
                            "the packaged copy would keep the original text")
    return problems


def main(argv):
    if len(argv) != 2:
        print(USAGE, file=sys.stderr)
        return 2
    problems = check(argv[0], argv[1])
    for problem in problems:
        print(problem)
    if problems:
        return 1
    print(f"ok   every substitution in {argv[0]} still occurs in {argv[1]}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
