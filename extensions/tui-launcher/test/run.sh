#!/usr/bin/env bash
# Two suites. The ranking suite answers the launcher's three history queries from
# canned rows and checks the Lua's decisions, so it runs everywhere, needs no Rex
# and never skips. The live fixture builds a real sqlite3 history and reads the
# live server's sessions and the client's own actions, so that half skips loudly
# when there is no Rex: a skipped check that reads as green is worse than a loud
# skip, and CI has no Rex at all.
#
#   bash extensions/tui-launcher/test/run.sh              # the ranking suite, then the live one
#   bash extensions/tui-launcher/test/run.sh --offline    # the ranking suite alone, no live probe

set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd -- "$here/../../.." && pwd -P)
# shellcheck source=/dev/null
. "$root/test/lib.sh"

offline=0
for argument in "$@"; do
    case $argument in
        --offline) offline=1 ;;
        *)
            echo "!! unknown option: $argument (usage: run.sh [--offline])" >&2
            exit 2
            ;;
    esac
done

if ! lua=$(find_lua); then
    echo "!! no Lua interpreter found (luajit, lua5.1 or lua; set LUA_BIN)" >&2
    exit 1
fi
"$lua" "$here/ranking_test.lua" || exit 1

if [ "$offline" -eq 1 ]; then
    echo
    echo "skip: --offline, so the live history fixture was not built"
    exit 0
fi

echo
if ! command -v rex >/dev/null 2>&1; then
    echo "skip: the live history fixture needs rex on PATH"
    exit 0
fi
if ! command -v sqlite3 >/dev/null 2>&1 && [ ! -x /usr/bin/sqlite3 ]; then
    echo "skip: the live history fixture needs sqlite3"
    exit 0
fi
if ! rex whoami >/dev/null 2>&1; then
    echo "skip: the live history fixture needs a Rex server, and none answered (start one, then run this again)"
    exit 0
fi

db=$(mktemp "${TMPDIR:-/tmp}/atuin-fixture.XXXXXX") || exit 1
# shellcheck disable=SC1010  # "do" here is rex's subcommand, not a keyword
TUI_LAUNCHER_DB="$db" rex do "$here/launcher_test.lua"
status=$?
rm -f -- "$db"
exit $status
