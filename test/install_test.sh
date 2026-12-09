#!/usr/bin/env bash
# Installs into a temporary account, against a `rex` that only answers, and
# checks what the installer leaves behind:
#
#   * the collection and every extension are symlinks, the helpers are on PATH,
#     and the load line went in once;
#   * installing one extension links only that one, under the same line;
#   * a single-extension line written by the old installer is replaced, not
#     left to register the same actions twice;
#   * a config Rex rejects is left exactly as it was;
#   * a config that already loads the collection in its own words -- a managed
#     file's `pcall(require, "rex-extensions")` -- is left byte for byte as it
#     is and still counts as loaded, while one that does not load it and cannot
#     be written is refused before the first link;
#   * a directory where a symlink belongs is not touched;
#   * a destination this installer did not make -- a file, a directory, a link
#     into another checkout, a dangling link -- stops the run before a single
#     link is made, so a late collision cannot leave half an install behind;
#   * a name that is not a directory under extensions/ is refused, not followed,
#     and the same extension named twice is refused before anything is linked;
#   * a destination with a tab or a newline in its path is linked whole rather
#     than split into two, and an account path with an ordinary space in it
#     installs exactly as one without;
#   * a fresh load of the installed config registers the actions of the modules
#     that are linked and no others, including after a removal, so an extension
#     still sitting in the checkout does not keep an action it lost its link to;
#   * installed whole, it registers exactly the set the checkout itself
#     registers, measured rather than listed, so a new action does not need this
#     file edited.
#
#   bash test/install_test.sh

set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
failed=0
pass() { echo "  ok   $1"; }
fail() {
    echo "  FAIL $1"
    [ -n "${2:-}" ] && echo "       $2"
    failed=1
    return 0
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/rex-extensions-install.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

# shellcheck source=/dev/null
. "$root/test/lib.sh"
# No Lua, no green run: `expect_actions` loads the installed config in a real
# interpreter, and a suite that reports success while skipping that has said
# nothing about what the links load. Fail once here, then again per check.
if ! lua_bin=$(find_lua); then
    lua_bin=
    fail "a Lua interpreter is available for the installed-config checks" \
        "no luajit, lua5.1 or lua found; set LUA_BIN"
fi

# Three account paths the installer has to keep whole: one with the ordinary
# space a home directory may have, and two with characters a line-per-link plan
# would have split a record on.
tab=$(printf '\t')
newline='
'
odd_prefix="$tmp/pre${tab}fix"
odd_config="$tmp/conf${newline}ig"
odd_home="$tmp/My Account"

# A fixture directory is made, never reused. `mkdir -p` on a path that is
# already a symlink succeeds, and the file written into it a moment later lands
# in whatever that link points at -- this checkout, in the cases below.
own_dir() {
    rm -rf -- "$1"
    mkdir -p -- "$1"
}

# A `rex` that records what it was asked and can reject the config, so the
# rollback is exercised without a Rex server.
own_dir "$tmp/path"
cat >"$tmp/path/rex" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$REX_LOG"
case "$1 $2" in
    "config check") [ "${REX_CHECK:-ok}" = ok ] ;;
    "config reload") exit 0 ;;
    *) exit 0 ;;
esac
FAKE
chmod +x "$tmp/path/rex"

install_into() {
    env HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" PREFIX="$tmp/prefix" \
        REX_CONFIG="$tmp/config/rex/init.lua" REX_LOG="$tmp/rex.log" \
        PATH="$tmp/path:$PATH" "$root/install.sh" "$@"
}

# The same run with a tab in the bin directory, for the sections that ask
# whether a path survives being handed over as a path.
install_into_tabbed_prefix() {
    env HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" PREFIX="$odd_prefix" \
        REX_CONFIG="$tmp/config/rex/init.lua" REX_LOG="$tmp/rex.log" \
        PATH="$tmp/path:$PATH" "$root/install.sh" "$@"
}

fresh_account() {
    # `rm -rf` on a link removes the link, not its target, so a directory left
    # behind here can never be one that points into this checkout.
    rm -rf -- "${tmp:?}/config" "${tmp:?}/prefix" "${tmp:?}/home" \
        "${tmp:?}/elsewhere" "$odd_prefix" "$odd_config" "$odd_home"
    own_dir "$tmp/config/rex"
    own_dir "$tmp/home"
    : >"$tmp/config/rex/init.lua"
}

linked_to() {
    [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]
}

expect_link() {
    if linked_to "$1" "$2"; then
        pass "$3"
    else
        fail "$3" "$(readlink "$1" 2>/dev/null || echo "no such link")"
    fi
}

expect_executable() {
    if [ -x "$1" ]; then pass "$2"; else fail "$2" "$1 is not executable"; fi
}

expect_absent() {
    # -L as well as -e: a dangling link is there, and taking it for nothing is
    # how a collision walks through the check below.
    if [ -e "$1" ] || [ -L "$1" ]; then fail "$2" "$1 exists"; else pass "$2"; fi
}

expect_line_count() {
    local count
    count=$(grep -cF -- "$2" "$1" 2>/dev/null)
    if [ "$count" = "$3" ]; then pass "$4"; else fail "$4" "found $count in $(cat "$1")"; fi
}

# The installed config, loaded in a fresh interpreter: the links decide which
# extensions exist. `test/installed_loader.lua` puts the account directory on
# package.path and nothing else, so a module left in the checkout but unlinked
# cannot load. No names after the label means no action at all.
expect_actions() {
    local label=$1
    shift
    if [ -z "$lua_bin" ]; then
        fail "$label" "no Lua interpreter on PATH; set LUA_BIN"
        return 0
    fi
    local out
    if out=$("$lua_bin" "$root/test/installed_loader.lua" "$tmp/config/rex" "$@" 2>&1); then
        pass "$label"
    else
        fail "$label" "$out"
    fi
}

# The checkout's own action set, measured in a fresh interpreter of its own --
# never in the one the installed load above ran in. The full install is compared
# against this instead of against a list written down here: an extension that
# adds an action moves the baseline with it, where a pinned set fails on a
# correct change -- the pending browser extension adds browser_open to a
# collection that is otherwise unchanged.
checkout_actions() {
    [ -n "$lua_bin" ] || return 1
    "$lua_bin" "$root/test/installed_loader.lua" --checkout-actions "$root"
}

line='require("rex-extensions").setup{}'

# Every destination the installer could write, as it is right now: the link
# text rather than whether it resolves, because a dangling link is a
# destination somebody made and must survive a refusal too.
links_now() {
    local path
    for path in "$tmp/config/rex/rex-extensions" "$tmp/config/rex/appearance" \
        "$tmp/config/rex/resume-doctor" "$tmp/config/rex/rex-ladybird" \
        "$tmp/config/rex/tui-launcher" "$tmp/prefix/bin/ladyctl" \
        "$tmp/prefix/bin/ladybird-import-chrome-cookies" "$tmp/prefix/bin/rexchat"; do
        if [ -L "$path" ]; then
            printf '%s -> %s\n' "$path" "$(readlink -- "$path")"
        elif [ -e "$path" ]; then
            printf '%s is not a link\n' "$path"
        else
            printf '%s is absent\n' "$path"
        fi
    done
}

# A refusal has to be a no-change outcome, so every collision below asks the
# same questions: it said no, it named what is in the way, and the account --
# config bytes, link texts, sentinel files -- is what it was. `out` carries the
# installer's output to expect_says.
refuse_install() {
    local label=$1
    shift
    cp -- "$tmp/config/rex/init.lua" "$tmp/before.config"
    links_now >"$tmp/before.links"
    : >"$tmp/rex.log"
    if out=$(install_into "$@" 2>&1); then
        fail "$label" "$out"
    else
        pass "$label"
    fi
}

expect_says() {
    case "$out" in
        *"$1"*) pass "$2" ;;
        *) fail "$2" "$out" ;;
    esac
}

# `ls -A` before and after: a link made *inside* somebody's directory leaves the
# files they had alone, so comparing one file would miss it.
expect_same_listing() {
    ls -A "$1" >"$tmp/listing.after"
    if cmp -s "$2" "$tmp/listing.after"; then
        pass "$3"
    else
        fail "$3" "$(diff "$2" "$tmp/listing.after")"
    fi
}

expect_no_change() {
    if cmp -s "$tmp/before.config" "$tmp/config/rex/init.lua"; then
        pass "the config is byte for byte what it was"
    else
        fail "the config is byte for byte what it was" "$(cat "$tmp/config/rex/init.lua")"
    fi
    links_now >"$tmp/after.links"
    if cmp -s "$tmp/before.links" "$tmp/after.links"; then
        pass "no link was made, replaced or removed"
    else
        fail "no link was made, replaced or removed" "$(diff "$tmp/before.links" "$tmp/after.links")"
    fi
    if [ -s "$tmp/rex.log" ]; then
        fail "Rex was never asked to check or reload" "$(cat "$tmp/rex.log")"
    else
        pass "Rex was never asked to check or reload"
    fi
}

echo "== install every extension into an empty account"
fresh_account
out=$(install_into 2>&1) || fail "the installer succeeded" "$out"
expect_link "$tmp/config/rex/rex-extensions" "$root" "the collection is linked"
expect_link "$tmp/config/rex/rex-ladybird" "$root/extensions/rex-ladybird" "rex-ladybird is linked"
expect_link "$tmp/config/rex/appearance" "$root/extensions/appearance" "appearance is linked"
expect_link "$tmp/config/rex/tui-launcher" "$root/extensions/tui-launcher" "tui-launcher is linked"
expect_absent "$tmp/config/rex/rexchat" "an extension without init.lua is not linked as a module"
expect_executable "$tmp/prefix/bin/ladyctl" "ladyctl is linked"
expect_executable "$tmp/prefix/bin/rexchat" "rexchat is linked"
expect_executable "$tmp/prefix/bin/ladybird-import-chrome-cookies" "the cookie importer is linked"
expect_line_count "$tmp/config/rex/init.lua" "$line" 1 "the load line went in once"
if grep -q "config check" "$tmp/rex.log"; then pass "the result was checked"; else fail "the result was checked"; fi
# The full install is measured against the checkout, not against a list: a fresh
# interpreter loads the checkout's own module first, and the installed config has
# to register exactly that set. One action per module is asserted by name, so an
# empty or half-loaded baseline cannot agree with an empty or half-linked install.
checkout=$(checkout_actions 2>&1) || fail "the checkout's own actions were measured" "$checkout"
for sentinel in terminal_theme tui_launcher resume_doctor ladybird_open; do
    case " $checkout " in
        *" $sentinel "*) pass "the checkout's baseline has the $sentinel action" ;;
        *) fail "the checkout's baseline has the $sentinel action" "$checkout" ;;
    esac
done
# Declared empty first: bash 3.2 refuses to expand "${baseline[@]}" under `set
# -u` when nothing was measured, and a suite that dies there stops reporting.
baseline=()
read -r -a baseline <<<"$checkout"
if [ "${#baseline[@]}" -eq 0 ]; then
    fail "a fresh load registers exactly what the checkout registers" \
        "no baseline: the checkout's actions could not be measured"
else
    expect_actions "a fresh load registers exactly what the checkout registers" \
        "${baseline[@]}"
fi

echo
echo "== running it again changes nothing"
before=$(cat "$tmp/config/rex/init.lua")
install_into >/dev/null 2>&1 || fail "the second run succeeded"
if [ "$(cat "$tmp/config/rex/init.lua")" = "$before" ]; then pass "the config is unchanged"; else fail "the config is unchanged"; fi
expect_line_count "$tmp/config/rex/init.lua" "$line" 1 "still one load line"

echo
echo "== installing one extension links only that one"
fresh_account
install_into appearance >/dev/null 2>&1 || fail "the installer succeeded"
expect_link "$tmp/config/rex/appearance" "$root/extensions/appearance" "appearance is linked"
expect_absent "$tmp/config/rex/rex-ladybird" "rex-ladybird is left out"
expect_absent "$tmp/prefix/bin/ladyctl" "its helpers are left out"
expect_line_count "$tmp/config/rex/init.lua" "$line" 1 "the same line loads it"
expect_actions "a fresh load registers its action and no other" terminal_theme

echo
echo "== adding another extension adds only its action"
install_into tui-launcher >/dev/null 2>&1 || fail "the second install succeeded"
expect_actions "the launcher's action joins the one already there" terminal_theme tui_launcher

echo
echo "== a removed extension is not loaded from the checkout it came from"
# The checkout still has extensions/appearance/init.lua: only the link is gone.
# Loading it from the checkout would register an action the account no longer
# asked for, and a stale key binding would run it.
install_into --remove appearance >/dev/null 2>&1 || fail "the removal succeeded"
expect_absent "$tmp/config/rex/appearance" "the link is gone"
expect_actions "a fresh load registers only what is still linked" tui_launcher

echo
echo "== an extension that ships only a helper registers no action"
# rexchat is a program with a Rex module beside it, not a module: installing it
# puts the helper on PATH and nothing on package.path.
fresh_account
install_into rexchat >/dev/null 2>&1 || fail "the installer succeeded"
expect_executable "$tmp/prefix/bin/rexchat" "the helper is on PATH"
expect_absent "$tmp/config/rex/rexchat" "no module link is made"
expect_actions "and nothing registers an action"

echo
echo "== an extension that does not exist is named"
if out=$(install_into nosuch 2>&1); then
    fail "the installer refuses an unknown name"
else
    pass "the installer refuses an unknown name"
fi
case "$out" in
    *"no extension called 'nosuch'"*) pass "and says so" ;;
    *) fail "and says so" "$out" ;;
esac

echo
echo "== a name that is not a directory under extensions/ is refused"
# `..` and `a/b` are directories as far as `-d` is concerned, so the check is
# the name itself: an extension is one child of extensions/, not a path.
fresh_account
refuse_install "the installer refuses a parent directory as a name" ..
expect_says "not an extension name: .." "and says the name is not an extension name"
expect_no_change

fresh_account
refuse_install "the installer refuses a slashed path as a name" rex-ladybird/bin
expect_says "not an extension name: rex-ladybird/bin" "and says the name is not an extension name"
expect_no_change

fresh_account
refuse_install "the installer refuses '.' as a name" .
expect_says "not an extension name: ." "and says the name is not an extension name"
expect_absent "$tmp/config/rex/rex-extensions" "the collection was not linked on the way"
expect_no_change

fresh_account
if install_into --remove .. >"$tmp/parent.log" 2>&1; then
    fail "removal refuses a parent directory as a name"
else
    pass "removal refuses a parent directory as a name"
fi
if grep -q "not an extension name: \.\." "$tmp/parent.log"; then
    pass "and says the name is not an extension name"
else
    fail "and says the name is not an extension name" "$(cat "$tmp/parent.log")"
fi

echo
echo "== the same extension named twice is refused before anything is linked"
fresh_account
refuse_install "the installer refuses a repeated name" appearance appearance
expect_says "would be linked twice" "and says the destination would be linked twice"
expect_absent "$tmp/config/rex/rex-extensions" "the collection was not linked first"
expect_absent "$tmp/config/rex/appearance" "nor the extension named twice"
expect_no_change

echo
echo "== a single-extension load line is replaced, not left beside it"
fresh_account
printf 'rex.bind("ctrl+b>z", "ladybird_open")\nrequire("rex-ladybird").setup{}\n' >"$tmp/config/rex/init.lua"
install_into >/dev/null 2>&1 || fail "the installer succeeded"
expect_line_count "$tmp/config/rex/init.lua" 'require("rex-ladybird")' 0 "the old line is gone"
expect_line_count "$tmp/config/rex/init.lua" "$line" 1 "the collection line is there once"
if grep -qF 'rex.bind("ctrl+b>z", "ladybird_open")' "$tmp/config/rex/init.lua"; then
    pass "the rest of the file is untouched"
else
    fail "the rest of the file is untouched" "$(cat "$tmp/config/rex/init.lua")"
fi

echo
echo "== a config Rex rejects is left as it was"
fresh_account
printf 'rex.bind("ctrl+b>z", "nothing")\n' >"$tmp/config/rex/init.lua"
before=$(cat "$tmp/config/rex/init.lua")
if REX_CHECK=fail install_into >"$tmp/rejected.log" 2>&1; then
    fail "the installer refuses a config Rex rejects"
else
    pass "the installer refuses a config Rex rejects"
fi
if [ "$(cat "$tmp/config/rex/init.lua")" = "$before" ]; then
    pass "the config is byte for byte what it was"
else
    fail "the config is byte for byte what it was" "$(cat "$tmp/config/rex/init.lua")"
fi
if grep -q "is unchanged" "$tmp/rejected.log"; then
    pass "and says so, with the way to check it"
else
    fail "and says so, with the way to check it" "$(cat "$tmp/rejected.log")"
fi

echo
echo "== a config file that did not exist is not left behind"
fresh_account
rm -f -- "$tmp/config/rex/init.lua"
if REX_CHECK=fail install_into >/dev/null 2>&1; then
    fail "the installer refuses to create a config Rex rejects"
else
    pass "the installer refuses to create a config Rex rejects"
fi
expect_absent "$tmp/config/rex/init.lua" "no half-written init.lua is left"

echo
echo "== a config that already loads the collection in its own words is left alone"
# What a managed account looks like: home-manager writes its own line -- a
# `pcall(require, "rex-extensions")`, not the installer's -- and the file is a
# read-only symlink into a store. Neither is a reason to add a second setup call,
# and neither is a reason to fail.
fresh_account
own_dir "$tmp/managed"
cat >"$tmp/managed/init.lua" <<'MANAGED'
local available, collection = pcall(require, "rex-extensions")
if not available then
  error(collection, 0)
end
collection.setup{}
MANAGED
chmod 444 "$tmp/managed/init.lua"
rm -f -- "$tmp/config/rex/init.lua"
ln -s -- "$tmp/managed/init.lua" "$tmp/config/rex/init.lua"
cp -- "$tmp/managed/init.lua" "$tmp/managed.before"
if out=$(install_into 2>&1); then
    pass "it succeeds"
else
    fail "it succeeds" "$out"
fi
expect_says "already loads the collection" "and says the collection is already loaded"
if cmp -s "$tmp/managed.before" "$tmp/managed/init.lua"; then
    pass "the managed file is byte for byte what it was"
else
    fail "the managed file is byte for byte what it was" "$(cat "$tmp/managed/init.lua")"
fi
expect_link "$tmp/config/rex/init.lua" "$tmp/managed/init.lua" "and the config is still the link it was"
expect_link "$tmp/config/rex/appearance" "$root/extensions/appearance" "the extensions are linked all the same"

echo
echo "== a config it cannot write is refused before the first link"
# The line is missing and the file is a read-only symlink into a store: there is
# no way to add it, so the run stops before a link is made rather than after two
# thirds of them.
fresh_account
own_dir "$tmp/managed"
printf '%s\n' '-- a managed config with no collection line in it' >"$tmp/managed/init.lua"
chmod 444 "$tmp/managed/init.lua"
rm -f -- "$tmp/config/rex/init.lua"
ln -s -- "$tmp/managed/init.lua" "$tmp/config/rex/init.lua"
refuse_install "the installer refuses a config it cannot write"
expect_says "does not load the collection and is not writable" "and says the file cannot be written"
expect_says "Add this line to it yourself" "and gives the line to add"
expect_absent "$tmp/config/rex/rex-extensions" "the collection was not linked first"
expect_absent "$tmp/config/rex/appearance" "nor any extension"
expect_absent "$tmp/prefix" "nothing was made under the prefix at all"
expect_no_change

echo
echo "== a directory where a symlink belongs is not deleted"
fresh_account
own_dir "$tmp/config/rex/rex-ladybird"
printf 'mine\n' >"$tmp/config/rex/rex-ladybird/init.lua"
if install_into >/dev/null 2>&1; then
    fail "the installer refuses to replace a directory"
else
    pass "the installer refuses to replace a directory"
fi
if [ "$(cat "$tmp/config/rex/rex-ladybird/init.lua" 2>/dev/null)" = "mine" ]; then
    pass "and the directory's contents are untouched"
else
    fail "and the directory's contents are untouched"
fi

echo
echo "== a file where a helper belongs is refused, and kept"
fresh_account
own_dir "$tmp/prefix/bin"
printf 'sentinel: not a link\n' >"$tmp/prefix/bin/rexchat"
cp -- "$tmp/prefix/bin/rexchat" "$tmp/rexchat.before"
refuse_install "the installer refuses a helper destination it did not make"
expect_says "$tmp/prefix/bin/rexchat" "and names the file"
if cmp -s "$tmp/rexchat.before" "$tmp/prefix/bin/rexchat"; then
    pass "the file is byte for byte what it was"
else
    fail "the file is byte for byte what it was" "$(head -n 1 "$tmp/prefix/bin/rexchat")"
fi
expect_no_change

echo
echo "== a module link into another checkout is not taken over"
fresh_account
own_dir "$tmp/elsewhere/appearance"
printf 'not this checkout\n' >"$tmp/elsewhere/appearance/init.lua"
ln -s -- "$tmp/elsewhere/appearance" "$tmp/config/rex/appearance"
refuse_install "the installer refuses a link it did not make"
expect_says "$tmp/config/rex/appearance" "and names the link"
expect_link "$tmp/config/rex/appearance" "$tmp/elsewhere/appearance" "and the link still points where it did"
expect_no_change

echo
echo "== a dangling link into somewhere else is a destination too"
fresh_account
own_dir "$tmp/prefix/bin"
ln -s -- "$tmp/nowhere/ladyctl" "$tmp/prefix/bin/ladyctl"
if [ -L "$tmp/prefix/bin/ladyctl" ] && [ ! -e "$tmp/prefix/bin/ladyctl" ]; then
    pass "the fixture is a dangling link, which -e alone would miss"
else
    fail "the fixture is a dangling link, which -e alone would miss"
fi
refuse_install "the installer refuses a dangling link"
expect_says "$tmp/prefix/bin/ladyctl" "and names the link"
expect_link "$tmp/prefix/bin/ladyctl" "$tmp/nowhere/ladyctl" "and the link is still there, pointing where it did"
expect_no_change

echo
echo "== a directory where a helper belongs is not written into"
fresh_account
own_dir "$tmp/prefix/bin/ladyctl"
printf 'mine\n' >"$tmp/prefix/bin/ladyctl/notes"
ls -A "$tmp/prefix/bin/ladyctl" >"$tmp/ladyctl.listing"
refuse_install "the installer refuses to link into a directory" rex-ladybird
expect_says "$tmp/prefix/bin/ladyctl" "and names the directory"
expect_same_listing "$tmp/prefix/bin/ladyctl" "$tmp/ladyctl.listing" "and nothing was linked inside it"
expect_absent "$tmp/config/rex/rex-ladybird" "and the extension is not linked either"
expect_no_change

echo
echo "== a collision on the last helper leaves no install behind"
fresh_account
own_dir "$tmp/prefix/bin/rexchat"
printf 'mine\n' >"$tmp/prefix/bin/rexchat/notes"
ls -A "$tmp/prefix/bin/rexchat" >"$tmp/rexchat.listing"
refuse_install "the installer refuses a late collision"
expect_says "$tmp/prefix/bin/rexchat" "and names it"
expect_absent "$tmp/config/rex/rex-extensions" "the collection was not linked first"
expect_absent "$tmp/config/rex/rex-ladybird" "nor the extension before the collision"
expect_absent "$tmp/config/rex/appearance" "nor any other extension"
expect_absent "$tmp/prefix/bin/ladyctl" "nor the helpers that came before it"
expect_absent "$tmp/prefix/bin/ladybird-import-chrome-cookies" "nor the second of them"
expect_same_listing "$tmp/prefix/bin/rexchat" "$tmp/rexchat.listing" "the directory in the way is untouched"
expect_no_change

echo
echo "== an account path with an ordinary space in it installs exactly"
# A space is ordinary: home directories have them, and nothing here may refuse
# one or link half of it.
fresh_account
if out=$(env HOME="$odd_home" XDG_CONFIG_HOME="$odd_home/.config" \
    PREFIX="$odd_home/.local" REX_LOG="$tmp/rex.log" \
    PATH="$tmp/path:$PATH" "$root/install.sh" 2>&1); then
    pass "it succeeds"
else
    fail "it succeeds" "$out"
fi
expect_link "$odd_home/.config/rex/appearance" "$root/extensions/appearance" \
    "the extension is linked inside the space-containing path"
expect_link "$odd_home/.local/bin/ladyctl" "$root/extensions/rex-ladybird/bin/ladyctl" \
    "so is a helper"
expect_line_count "$odd_home/.config/rex/init.lua" "$line" 1 "the load line went in once"

echo
echo "== a config path with a newline in it is one destination"
# A record that ends at the newline would link "$tmp/conf" at "ig/rex/...".
fresh_account
if out=$(env HOME="$tmp/home" XDG_CONFIG_HOME="$odd_config" PREFIX="$tmp/prefix" \
    REX_CONFIG="$odd_config/rex/init.lua" REX_LOG="$tmp/rex.log" \
    PATH="$tmp/path:$PATH" "$root/install.sh" appearance 2>&1); then
    pass "it succeeds"
else
    fail "it succeeds" "$out"
fi
expect_link "$odd_config/rex/appearance" "$root/extensions/appearance" \
    "the extension is linked inside the newline path"
expect_line_count "$odd_config/rex/init.lua" "$line" 1 "the load line went in once"
expect_absent "$tmp/conf" "nothing was linked at the text before the newline"
expect_absent "$tmp/ig" "nor at the text after it"

echo
echo "== a destination with a tab in its path is one destination"
# Read back as tab-separated fields, this prefix would split into "$tmp/pre"
# and "fix/bin/ladyctl": a link at the first with the second as its target. It
# is passed as an argument instead, so it stays one path.
fresh_account
if out=$(install_into_tabbed_prefix 2>&1); then
    pass "it succeeds"
else
    fail "it succeeds" "$out"
fi
expect_link "$odd_prefix/bin/ladyctl" "$root/extensions/rex-ladybird/bin/ladyctl" \
    "the helper is linked inside the tab-containing prefix"
expect_link "$odd_prefix/bin/rexchat" "$root/extensions/rexchat/bin/rexchat" \
    "so is the next one"
expect_absent "$tmp/pre" "nothing was linked at the text before the tab"
expect_absent "$tmp/fix" "nor at the text after it"
expect_line_count "$tmp/config/rex/init.lua" "$line" 1 "the load line went in once"

echo
echo "== removing from a path with a tab in it removes only that extension"
if out=$(install_into_tabbed_prefix --remove rex-ladybird 2>&1); then
    pass "it succeeds"
else
    fail "it succeeds" "$out"
fi
expect_absent "$odd_prefix/bin/ladyctl" "the helper inside the tab path is gone"
expect_absent "$odd_prefix/bin/ladybird-import-chrome-cookies" "and its second helper"
expect_link "$odd_prefix/bin/rexchat" "$root/extensions/rexchat/bin/rexchat" \
    "another extension's helper in the same path stays"
expect_absent "$tmp/pre" "and no fragment was made or removed"
expect_absent "$tmp/fix" "nor at the text after the tab"

echo
echo "== a single helper in a tab path lands at the full path, not before it"
# The case with nothing to collide with: a record read as fields would link
# "$tmp/pre" at "fix/bin/rexchat" and report success.
fresh_account
if out=$(install_into_tabbed_prefix rexchat 2>&1); then
    pass "it succeeds"
else
    fail "it succeeds" "$out"
fi
expect_link "$odd_prefix/bin/rexchat" "$root/extensions/rexchat/bin/rexchat" \
    "the helper is linked at the full path"
expect_absent "$tmp/pre" "and nothing was linked at the text before the tab"
expect_absent "$tmp/fix" "nor at the text after it"
expect_line_count "$tmp/config/rex/init.lua" "$line" 1 "the load line went in once"

echo
echo "== removing an extension unlinks it and its helpers, and nothing else"
fresh_account
install_into >/dev/null 2>&1 || fail "the install succeeded"
before=$(cat "$tmp/config/rex/init.lua")
install_into --remove rex-ladybird >/dev/null 2>&1 || fail "the remove succeeded"
expect_absent "$tmp/config/rex/rex-ladybird" "its own link is gone"
expect_absent "$tmp/prefix/bin/ladyctl" "its helper is gone"
expect_absent "$tmp/prefix/bin/ladybird-import-chrome-cookies" "its second helper is gone"
expect_executable "$tmp/prefix/bin/rexchat" "another extension's helper stays"
expect_link "$tmp/config/rex/appearance" "$root/extensions/appearance" "another extension's link stays"
if [ "$(cat "$tmp/config/rex/init.lua")" = "$before" ]; then
    pass "the load line is untouched"
else
    fail "the load line is untouched" "$(cat "$tmp/config/rex/init.lua")"
fi
expect_actions "the modules still linked still register their actions" \
    terminal_theme tui_launcher resume_doctor

echo
echo "== a hand-written extension list is left as its author wrote it"
# A list in the config is the user's, not a place for the installer to record
# what it installed: rewriting it on every install and removal is how the
# installed set and the file drift apart.
fresh_account
handwritten='require("rex-extensions").setup{ extensions = { "appearance" } }'
printf '%s\n' "$handwritten" >"$tmp/config/rex/init.lua"
install_into >/dev/null 2>&1 || fail "the install succeeded"
expect_line_count "$tmp/config/rex/init.lua" "$handwritten" 1 "installing leaves the list alone"
install_into --remove tui-launcher >/dev/null 2>&1 || fail "the removal succeeded"
expect_line_count "$tmp/config/rex/init.lua" "$handwritten" 1 "so does removing"

echo
echo "== removal refuses a directory it did not create"
fresh_account
own_dir "$tmp/config/rex/appearance"
printf 'mine\n' >"$tmp/config/rex/appearance/init.lua"
if install_into --remove appearance >"$tmp/removal.log" 2>&1; then
    fail "the installer refuses to remove a directory"
else
    pass "the installer refuses to remove a directory"
fi
if [ "$(cat "$tmp/config/rex/appearance/init.lua" 2>/dev/null)" = "mine" ]; then
    pass "and its contents are untouched"
else
    fail "and its contents are untouched"
fi

echo
echo "== removing something that was never linked says so and succeeds"
fresh_account
if install_into --remove appearance >"$tmp/unlinked.log" 2>&1; then
    pass "it succeeds"
else
    fail "it succeeds" "$(cat "$tmp/unlinked.log")"
fi
if grep -q "is not linked" "$tmp/unlinked.log"; then
    pass "and says it was not linked"
else
    fail "and says it was not linked" "$(cat "$tmp/unlinked.log")"
fi

echo
echo "== --help prints the two directions and touches nothing"
fresh_account
if out=$(install_into --help 2>&1); then
    pass "it succeeds"
else
    fail "it succeeds" "$out"
fi
case "$out" in
    *"--remove"*) pass "it documents removal" ;;
    *) fail "it documents removal" "$out" ;;
esac
expect_absent "$tmp/config/rex/rex-extensions" "nothing was linked"

echo
echo "== the collection's own link can be removed too"
fresh_account
install_into >/dev/null 2>&1 || fail "the install succeeded"
install_into --remove rex-extensions >/dev/null 2>&1 || fail "the remove succeeded"
expect_absent "$tmp/config/rex/rex-extensions" "the collection link is gone"
expect_link "$tmp/config/rex/appearance" "$root/extensions/appearance" "the extensions stay linked"

echo
echo "== removal works without a rex that answers"
fresh_account
install_into >/dev/null 2>&1 || fail "the install succeeded"
# A `rex` that can only fail, shadowing the real one, rather than a stripped
# PATH: what this asks is whether removal survives Rex being unavailable, and a
# bare /usr/bin:/bin also drops `dirname` on a host where coreutils is not there
# (NixOS), which the installer is entitled to use.
own_dir "$tmp/norex"
printf '#!/bin/sh\nexit 1\n' >"$tmp/norex/rex"
chmod +x "$tmp/norex/rex"
if env HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" PREFIX="$tmp/prefix" \
    REX_CONFIG="$tmp/config/rex/init.lua" PATH="$tmp/norex:$PATH" \
    "$root/install.sh" --remove appearance >"$tmp/norex.log" 2>&1; then
    pass "it succeeds"
else
    fail "it succeeds" "$(cat "$tmp/norex.log")"
fi
expect_absent "$tmp/config/rex/appearance" "the link is gone"
# Removal asks the server to reload, but only as a courtesy: a `rex` on PATH that
# fails leaves a warning and an exit status of zero, not a half-removal.
if grep -q "rex config reload failed" "$tmp/norex.log"; then
    pass "and says the reload is what it could not do"
else
    fail "and says the reload is what it could not do" "$(cat "$tmp/norex.log")"
fi

echo
if [ "$failed" -ne 0 ]; then
    echo "some checks failed"
    exit 1
fi
echo "all checks passed"
