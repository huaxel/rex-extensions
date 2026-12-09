#!/usr/bin/env bash
# The Linux adapter, checked without Rex and without the browser.
#
# The adapter is two files that only ever run on a provisioned host: a shell
# fragment spliced into the packaged launcher, and a Node entry that patches the
# audited browser bundle in memory. Neither can start here, but the mistakes
# that cost an afternoon on that host are the cheap ones -- a syntax error, a
# lint finding, a Node entry that no longer parses, a digest gate that stopped
# refusing a bundle it does not know, and a substitution that no longer matches
# the file it rewrites. This script covers those.
#
#   bash test/ephemeral_contract.sh
#   bash test/ephemeral_contract.sh --nix-build   # plus the pinned Linux build
#
# The build gate needs Linux and a reviewed nixpkgs input. It pins one revision
# and verifies the hash recorded beside it, so a moving tarball or a host
# channel cannot stand in for the input this was checked against. It names that
# store path in the build itself, and it never starts the launcher: the host
# that builds the package has no browser. The real lifecycle -- Electron, an
# isolated tab, a usable agent client -- is test/ephemeral_live.sh, which
# nothing here calls.

set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root" || exit 1

# Framearch's dotfiles flake.lock pins this nixpkgs node (nixpkgs_2). The same
# revision built nix/browser.nix when this gate was written. Change both lines
# together, after reviewing the new tree.
nixpkgs_revision=c555305170f8bdcc9d420912c04cdf3d6d61d08c
nixpkgs_nar_hash=sha256-P2MPChVGraSc3Lt8RCUpTwu07reSinLxqmVV/rzq2io=

failed=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; failed=1; }

want_nix_build=0
case ${1:-} in
  --nix-build) want_nix_build=1 ;;
  '') ;;
  *) echo "usage: bash test/ephemeral_contract.sh [--nix-build]" >&2; exit 2 ;;
esac

# Node, shellcheck and python3 are requirements, not conveniences: with any of
# them missing this gate would report success for checks it never ran. CI
# installs all three on every runner, so a local failure here means install it,
# not skip.
for tool in node shellcheck python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "!! $tool is not on PATH, so part of this contract cannot be checked" >&2
    echo "   install $tool and run this again; CI installs node, shellcheck and" >&2
    echo "   python3 on both runners, and this check does not skip to green without them" >&2
    exit 1
  fi
done

echo "== the adapter parses"
if bash -n nix/ephemeral.sh 2>&1; then pass "bash -n nix/ephemeral.sh"; else fail "bash -n nix/ephemeral.sh"; fi
if node --check nix/ephemeral.cjs 2>&1; then pass "node --check nix/ephemeral.cjs"; else fail "node --check nix/ephemeral.cjs"; fi

echo
echo "== the adapter lints"
# test/run.sh lints the scripts; this fragment has no shebang of its own, so it
# is never in that glob and needs its shell named explicitly.
if shellcheck -s bash nix/ephemeral.sh; then pass "shellcheck -s bash nix/ephemeral.sh"; else fail "shellcheck -s bash nix/ephemeral.sh"; fi

echo
echo "== the entry refuses a bundle it does not know"
# A synthetic bundle, never the real one: vendoring the audited file would make
# every run depend on a copy that can drift from the install it describes.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bundle/browser/dist"
printf '// synthetic: not the audited bundle\nmodule.exports = {};\n' >"$tmp/bundle/browser/dist/main.js"
if TERMINAL_BROWSER_DIST_ROOT="$tmp/bundle" node nix/ephemeral.cjs >"$tmp/out" 2>&1; then
  fail "the entry accepted a bundle whose digest it does not know"
else
  if grep -q 'Unsupported terminal-browser bundle for ephemeral sessions' "$tmp/out"; then
    pass "it refuses with the unsupported-bundle message"
  else
    fail "it failed without saying the bundle is unsupported"
    sed -n '1,10p' "$tmp/out"
  fi
  if grep -q 'MODULE_NOT_FOUND' "$tmp/out"; then
    fail "the refusal is a missing module, not a digest mismatch"
    sed -n '1,10p' "$tmp/out"
  else
    pass "the refusal is the digest gate, not a missing module"
  fi
fi

echo
echo "== the idle bound the live test waits on"
# The live harness waits out AGENT_BROWSER_IDLE_TIMEOUT_MS. If the adapter drops
# it the helper never expires and that wait would sit until its own timeout.
if grep -qE '^[[:space:]]*export AGENT_BROWSER_IDLE_TIMEOUT_MS=[0-9]+' nix/ephemeral.sh; then
  pass "ephemeral.sh exports a numeric AGENT_BROWSER_IDLE_TIMEOUT_MS"
else
  fail "ephemeral.sh no longer exports AGENT_BROWSER_IDLE_TIMEOUT_MS, which test/ephemeral_live.sh waits on"
fi

echo
echo "== the packaged copy substitutes text the source still has"
# nix/browser.nix copies rex-ladybird/init.lua and rewrites bare tool names into
# store paths with `substitute --replace-fail`, which stops the build when a
# source string has moved. That stop only happens on a Linux host with the
# pinned input, so here the same drift is silence: the portable-tool rename in
# f8e9166 passed this gate and broke the hosted build. The check reads its
# operands from the recipe and pins the source that recipe names, so a moved
# anchor and a recipe pointed at some other file both fail here. What the
# package actually contains stays the pinned build's business.
if python3 test/nix_substitutions_check.py nix/browser.nix extensions/rex-ladybird/init.lua; then
  pass "nix/browser.nix substitutes text rex-ladybird/init.lua still has"
else
  fail "nix/browser.nix substitutes text rex-ladybird/init.lua no longer has"
fi

[ "$want_nix_build" = 1 ] || { echo; echo "== the pinned Linux build: skipped (pass --nix-build)"; exit $failed; }

echo
echo "== the pinned nixpkgs input"
if [ "$(uname -s)" != Linux ]; then
  echo "!! the package build targets Linux; run this gate on a Linux host or runner" >&2
  exit 1
fi
for tool in nix-instantiate nix-build jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "!! $tool is not on PATH, so the pinned build cannot be checked" >&2
    exit 1
  fi
done
# fetchTarball hashes the unpacked tree, so this is the flake.lock narHash: if
# the revision resolves to different content, the fetch fails with the hash it
# found instead of building an input nobody reviewed. It is evaluated rather
# than built -- it is a store path, not a derivation. --eval --json plus jq
# rather than --raw, which older nix-instantiate releases do not accept.
if ! raw=$(nix-instantiate --eval --json -E "
  builtins.fetchTarball {
    url = \"https://github.com/NixOS/nixpkgs/archive/$nixpkgs_revision.tar.gz\";
    sha256 = \"$nixpkgs_nar_hash\";
  }" 2>"$tmp/fetch"); then
  fail "nixpkgs $nixpkgs_revision does not match $nixpkgs_nar_hash"
  sed -n '1,12p' "$tmp/fetch"
  nixpkgs=''
elif ! nixpkgs=$(jq -r . <<<"$raw"); then
  fail "the evaluated input is not a store path: $raw"
  nixpkgs=''
else
  pass "nixpkgs $nixpkgs_revision matches $nixpkgs_nar_hash: $nixpkgs"
fi

echo
echo "== the package builds from that input"
# The build names the verified store path itself, so nothing in the environment
# -- a host channel, an inherited NIX_PATH -- can stand in for the input above.
if [ "$failed" = 0 ] && out=$(nix-build --no-out-link \
  -E "with import (builtins.storePath \"$nixpkgs\") {}; callPackage ./nix/browser.nix {}" 2>"$tmp/build"); then
  pass "nix-build --no-out-link from $nixpkgs"
else
  fail "the package did not build from the verified input"
  # Nix lists what it will fetch first and says what went wrong last; the head of
  # this log is a download list, so show the end (a hosted run once hid its error).
  tail -n 40 "$tmp/build" 2>/dev/null
fi

if [ -n "${out:-}" ]; then
  echo
  echo "== the built package carries what the live gate is given"
  if [ -x "$out/bin/rex-terminal-browser" ]; then
    pass "$out/bin/rex-terminal-browser is executable"
  else
    fail "$out/bin/rex-terminal-browser is missing or not executable"
  fi
  if [ -r "$out/share/rex/browser.lua" ]; then
    pass "$out/share/rex/browser.lua is readable"
  else
    fail "$out/share/rex/browser.lua is missing or unreadable"
  fi
  # The packaged config is the entry point the live test is given. It has to
  # name both the launcher and the ephemeral factory, or a session=ephemeral
  # action would refuse to run for want of a factory.
  if grep -q 'ephemeral_factory' "$out/share/rex/browser.lua" 2>/dev/null; then
    pass "browser.lua wires an ephemeral factory"
  else
    fail "browser.lua does not wire an ephemeral factory"
  fi
  if [ -r "$out/share/rex/rex-ladybird/init.lua" ] && [ -x "$out/share/rex/rex-ladybird/bin/ladyctl" ]; then
    pass "browser.lua's module and ladyctl are in place"
  else
    fail "browser.lua's module or ladyctl is missing from the output"
  fi
  # The launcher is deliberately not started here: this gate runs on hosts with
  # no browser installed. test/ephemeral_live.sh is what starts Electron.
fi

exit $failed
