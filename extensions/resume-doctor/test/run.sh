#!/usr/bin/env bash
# The resume doctor against the shared fake Rex: classification, generated
# rules, and the picker. No server or terminal is involved.
#
#   bash extensions/resume-doctor/test/run.sh

set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd -- "$here/../../.." && pwd -P)
# shellcheck source=/dev/null
. "$root/test/lib.sh"

if lua=$(find_lua); then
    "$lua" "$here/doctor_test.lua"
    exit $?
fi
echo "!! no Lua interpreter found (luajit, lua5.1 or lua; set LUA_BIN)"
exit 1
