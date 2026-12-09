#!/usr/bin/env bash
# The adapter's real lifecycle on a provisioned host: Rex, the packaged ephemeral
# factory, the audited browser bundle. Linux only: it opens one anchor pane on
# the connected server and closes only the exact pane IDs it created -- never a
# runtime directory, never the session. Nothing here needs REX_BLOCK, so it runs
# from a plain shell over SSH as well as from inside a Rex pane.
#
#   REX_BROWSER_CONFIG=/nix/store/…-rex-browser/share/rex/browser.lua \
#     bash test/ephemeral_live.sh
#
# Needs Rex, terminal-browser 0.15.9 where the adapter expects it, Python 3, jq,
# iproute2 (ss), timeout and a tmpfs XDG_RUNTIME_DIR on the server. A missing
# prerequisite exits non-zero, since a green run is the only evidence that the
# adapter starts Electron, isolates one tab from another, and leaves an agent a
# client that outlives its own helper.
#
# Opening and resolving are checked apart, in that order. browser_open returns a
# receipt -- pane, client, address, ready=false -- and never lists anything, so
# the run first proves that with a launcher whose `ls` can only stall. It then
# lists each receipt itself, through the one selector in
# extensions/rex-ladybird/select-browser-tab.jq, which is also what the README's
# operator commands use. A listing is retried; an open never is.

set -uo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root" || exit 1

failed=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; failed=1; }
stop() { fail "$1"; exit 1; }
section() { printf '\n== %s\n' "$1"; }

section prerequisites
[ "$(uname -s)" = Linux ] || stop "the adapter is Linux-only; run this on the Rex host it targets"
config=${REX_BROWSER_CONFIG:-}
case $config in /*) ;; *) stop "set REX_BROWSER_CONFIG to the packaged share/rex/browser.lua, absolute" ;; esac
[ -r "$config" ] || stop "REX_BROWSER_CONFIG is not readable: $config"
for tool in rex python3 jq ss timeout; do command -v "$tool" >/dev/null 2>&1 || stop "$tool is not on PATH"; done
# `do` is a shell keyword, so shellcheck reads it as misplaced unless quoted. The
# expression runs on the server, so it answers from a plain shell too.
runtime=$(rex --timeout 20s 'do' -e 'return os.getenv("XDG_RUNTIME_DIR") or ""' --json 2>/dev/null | jq -r '. // ""')
runtime=${runtime%/}
case $runtime in /*) ;; *) stop "no Rex server answered, or it reports no XDG_RUNTIME_DIR" ;; esac
[ "$(stat -f -c %T "$runtime" 2>/dev/null)" = tmpfs ] || stop "the server's XDG_RUNTIME_DIR is not tmpfs: $runtime"
pass "the server's runtime directory is tmpfs: $runtime"

tmp=$(mktemp -d) || stop "mktemp -d failed"
created=()
# Signals exit non-zero on their own: falling through the EXIT trap with the
# status of whatever ran last would report an interrupted run as green.
# shellcheck disable=SC2329  # invoked by the EXIT trap, not by name
cleanup() {
  local status=$? id
  set +e
  [ -n "${server:-}" ] && { kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; }
  for id in "${created[@]}"; do rex --timeout 10s block close "$id" >/dev/null 2>&1; done
  if [ "$status" = 0 ]; then rm -rf -- "$tmp"; else echo "   logs kept in $tmp"; fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

section "a loopback fixture the browser can load"
site=$tmp/site
mkdir -p "$site"
printf '%s\n' \
  '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>rex-ephemeral-fixture</title></head>' \
  '<body><h1 id="heading">ephemeral fixture ready</h1>' \
  "<script>document.getElementById('heading').textContent += ' ' + location.search;</script></body></html>" \
  >"$site/index.html"
# Port 0 lets the OS pick one, --bind keeps it on loopback, -u so the port is in
# the log before the wait reads it.
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$site" >"$tmp/server.log" 2>&1 &
server=$!
port=''
for _ in $(seq 1 100); do
  port=$(sed -n 's/.*port \([0-9][0-9]*\).*/\1/p' "$tmp/server.log" | head -n 1); [ -n "$port" ] && break
  sleep 0.1
done
[ -n "$port" ] || { sed -n '1,5p' "$tmp/server.log"; stop "the fixture server did not report a port"; }
url="http://127.0.0.1:$port/"
# A GET from outside the browser: the fixture's own answer, so a browser failure
# below is not mistaken for a page failure.
python3 - "$url?control" <<'PY' || { sed -n '1,5p' "$tmp/server.log"; stop "a plain GET of /?control did not return the fixture"; }
import sys, urllib.request
body = urllib.request.urlopen(sys.argv[1], timeout=5).read().decode()
assert '<title>rex-ephemeral-fixture</title>' in body and 'ephemeral fixture ready' in body, body[:200]
PY
pass "serving $url; a plain GET of /?control returns the known title and heading"

section "an anchor pane this run owns"
anchor_json=$(rex --timeout 20s run --focus=false --label ephemeral-live-anchor --json -- sleep 180) ||
  stop "rex run did not create the anchor pane"
anchor=$(jq -r '.block_ids[0] // empty' <<<"$anchor_json") || stop "rex run reported no usable JSON"
[ -n "$anchor" ] || stop "rex run reported no block_ids[0]"
created+=("$anchor")
pass "anchor pane $anchor; it closes itself after the 180s sleep"

section "two ephemeral targets"
declare -A CLIENT BROWSER TAB BLOCK
selector=$root/extensions/rex-ladybird/select-browser-tab.jq
[ -r "$selector" ] || stop "the shared selector is missing: $selector"
# Resolution, as the README describes it to an operator: list with the client the
# receipt named, and let the selector read the listing. Only the listing is
# retried -- a reopen would be a second pane. `match` is the pane to match, empty
# for an ephemeral client, which holds one browser and needs no pane to find it.
# Writes the winning listing to $tmp/listing-$label.json and prints the selection.
resolve() {
  local label=$1 match=$2 client=$3 deadline=$((SECONDS + 60)) listing='' picked=''
  while :; do
    if listing=$(timeout 45 env REX_BLOCK="$match" "$client" ls --all --json 2>"$tmp/ls-$label.log"); then
      picked=$(jq -c -f "$selector" --arg block "$match" <<<"$listing")
      case $picked in
        '{"ok":true,'*)
          printf '%s\n' "$listing" >"$tmp/listing-$label.json"
          printf '%s' "$picked"
          return 0
          ;;
      esac
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      printf '   last listing said: %s; raw listing in %s\n' "${picked:-nothing}" "$tmp/ls-$label.log" >&2
      return 1
    fi
    sleep 1
  done
}
# One target, and no action in it until the receipt names a client and pane this
# run owns, and a listing of that client agrees on one browser and one tab.
open_target() {
  local label=$1 wanted="${url}?${2}" result picked counts client browser tab target block
  result=$(rex --timeout 20s 'do' "$config" -b "$anchor" --action browser_open \
    url="$wanted" session=ephemeral --json 2>"$tmp/open-$label.log") ||
    { sed -n '1,8p' "$tmp/open-$label.log"; stop "$label: browser_open session=ephemeral failed"; }
  # The receipt is all opening promises: the pane and the client, with ready=false
  # because no listing has run. A browser or tab here would be a guess.
  jq -e --arg u "$wanted" '.opened == true and .ready == false and .reason == "discovery_pending"
      and .session == "ephemeral" and .url == $u and ((has("browser") or has("tab")) | not)' <<<"$result" >/dev/null ||
    stop "$label: browser_open did not return an unchecked receipt: $(jq -c . <<<"$result" 2>/dev/null)"
  IFS=$'\t' read -r client block < <(jq -r '[.client, .block_id] | @tsv' <<<"$result")
  # The private client is this run's own runtime, <runtime>/e.XXXXXX/client.
  case $client in "$runtime"/e.??????/client) ;; *) stop "$label: not e.XXXXXX/client under $runtime: ${client:-none}" ;; esac
  [ -x "$client" ] || stop "$label: the ephemeral client is not executable: $client"
  [ -n "$block" ] || stop "$label: the receipt named no pane"
  created+=("$block")
  picked=$(resolve "$label" "" "$client") || stop "$label: no listing in its own client named one ready browser and tab"
  IFS=$'\t' read -r browser tab target < <(jq -r '[.browser, .tab, .target] | @tsv' <<<"$picked")
  [ -n "$browser" ] && [ -n "$tab" ] && [ -n "$target" ] ||
    stop "$label: the selector returned no key, tab or target: $picked"
  # Independent of the selector: the private client holds exactly one browser,
  # with exactly one tab, and it is the one just selected.
  counts=$(jq -r --arg k "$browser" --arg t "$tab" '[(.browsers|length), ([.browsers[]|select(.key==$k)]|length), ([.browsers[]|select(.key==$k)|(.tabs//[])[]|select((.id|tostring)==$t)]|length)] | @csv' \
    <"$tmp/listing-$label.json")
  [ "$counts" = '1,1,1' ] || stop "$label: the listing is not the action's target (browsers,key,tab = $counts)"
  CLIENT[$label]=$client BROWSER[$label]=$browser TAB[$label]=$tab BLOCK[$label]=$block
  pass "$label: one browser in ${client%/client}, key $browser, tab $tab, pane $block, target ${target:0:12}…"
}
open_target A A
open_target B B
[ "${CLIENT[A]}" != "${CLIENT[B]}" ] || stop "both panes got the same client, so they are not isolated"
pass "each pane got its own ephemeral client"

# Every agent command names the client, browser and tab this run returned.
act() { local label=$1; shift; timeout 45 "${CLIENT[$label]}" action --browser "${BROWSER[$label]}" --tab "${TAB[$label]}" -- "$@"; }
read_page() { local label=$1; shift; act "$label" eval "$1" 2>/dev/null | jq -r 'tostring' 2>/dev/null | tail -n 1; }
probe() { read_page "$1" 'localStorage.getItem("rex-ephemeral-probe")'; }
# Polls one pane until its DOM, address and page text are what that pane's own
# URL asks for, and stops the run at the first pane that is not the fixture.
page() {
  local deadline=$((SECONDS + 20)) got='' claim=${3:-"$1: the DOM, the address and the page agree"}
  while [ "$SECONDS" -lt "$deadline" ]; do
    got=$(read_page "$1" 'document.readyState + "|" + document.getElementById("heading").textContent + "|" + location.href')
    [ "$got" = "$2" ] && { pass "$claim"; return 0; }
    sleep 1
  done
  stop "$1: expected $2 (last: ${got:-no answer})"
}
# Closes one pane by the ID this run was given and proves it left the listing.
# The listing is parsed and matched on the ID itself, in a loop that only
# believes a successful listing: a substring search over the output would call
# the close done whenever the listing command failed instead.
close_pane() {
  local id=$1 what=$2 deadline listing
  rex --timeout 20s block close "$id" >/dev/null 2>&1 || { fail "rex block close $id failed"; return 1; }
  deadline=$((SECONDS + 10))
  while :; do
    if listing=$(rex --timeout 10s block ls -s "$anchor" --json 2>"$tmp/block-ls.log") &&
      jq -e --arg id "$id" 'all(.blocks[]; .block_id != $id)' <<<"$listing" >/dev/null; then
      pass "$what"; return 0
    fi
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.2
  done
  fail "pane $id is still listed after the close succeeded; last listing in $tmp/block-ls.log"
  return 1
}

# The pane IDs under the anchor, sorted, so a section can prove it created none.
pane_ids() { rex --timeout 10s block ls -s "$anchor" --json | jq -r '[.blocks[].block_id] | sort | join(" ")'; }
monotonic_ms() { python3 -c 'import time; print(int(time.monotonic() * 1000))'; }

section "an open returns its receipt before any listing"
# A launcher this run owns, standing in for terminal-browser. Every verb records
# itself and then sleeps inside its pane: `open` leaves a pane that stays up
# without a browser, and `ls` would stall a listing rather than answer it, so an
# open path that listed anything would run past the receipt budget below instead
# of passing quietly.
shim=$tmp/shim
mkdir -p "$shim"
cat >"$shim/terminal-browser" <<'SHIM'
#!/usr/bin/env bash
# Owned by test/ephemeral_live.sh. Not the browser: it records the verb it was
# given and becomes a sleep, so the pane it was started in is alive and idle.
# The marker says the pane's own process has run, which the receipt does not
# wait for. Both sleeps are bounded: `ls` stalls a listing for 12s, inside the
# action's 20s client deadline, rather than holding a pane for minutes, and an
# `open` pane outlives the checks below it without outliving the run.
set -uo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
printf '%s\n' "$*" >>"$here/invocations"
case ${1:-} in
  ls) exec sleep 12 ;;
esac
printf 'OPEN\n' >>"$here/open"
exec sleep 90
SHIM
chmod +x "$shim/terminal-browser"
: >"$shim/invocations"
rm -f "$shim/open"
# The packaged config names the launcher it was built with; this one names the
# shim instead, and nothing else about the module changes.
module=$(dirname -- "$config")/rex-ladybird/init.lua
[ -r "$module" ] || stop "the packaged config's module is not beside it: $module"
cat >"$tmp/shim-browser.lua" <<LUA
dofile("$module").setup{ terminal_browser = "$shim/terminal-browser" }
LUA

before=$(pane_ids) || stop "the anchor's panes could not be listed before the shim open"
receipt_budget_ms=10000   # the client deadline for the action is 20s
started=$(monotonic_ms)
receipt=$(rex --timeout 20s 'do' "$tmp/shim-browser.lua" -b "$anchor" --action browser_open \
  url="$url?receipt" session=persistent --json 2>"$tmp/shim-open.log") ||
  { sed -n '1,8p' "$tmp/shim-open.log"; stop "the shim open did not return"; }
elapsed_ms=$(( $(monotonic_ms) - started ))
shim_block=$(jq -r '.block_id // empty' <<<"$receipt")
jq -e --arg u "$url?receipt" --arg c "$shim/terminal-browser" '.opened == true
    and .ready == false and .reason == "discovery_pending" and .session == "persistent"
    and .url == $u and .client == $c and ((has("browser") or has("tab")) | not)' <<<"$receipt" >/dev/null ||
  stop "the shim open did not return an unchecked receipt: $(jq -c . <<<"$receipt" 2>/dev/null)"
[ -n "$shim_block" ] || stop "the shim open's receipt named no pane"
created+=("$shim_block")
pass "the receipt names pane $shim_block, the client it launched, and ready=false"
if [ "$elapsed_ms" -lt "$receipt_budget_ms" ]; then
  pass "it came back in ${elapsed_ms}ms, inside the ${receipt_budget_ms}ms budget and the 20s client deadline"
else
  fail "the open took ${elapsed_ms}ms, so it waited on something the receipt should not need"
fi

# The receipt returns before the pane it named has started its process, so the
# shim's marker is read on a bounded wait: a launch that never ran is still the
# failure below, and anything counted here is counted after the pane spoke.
marker_deadline=$((SECONDS + 5))
while [ ! -s "$shim/open" ] && [ "$SECONDS" -lt "$marker_deadline" ]; do sleep 0.1; done

# Never invoked, by name: the shim records every verb it is given.
if [ "$(grep -c '^ls' "$shim/invocations" 2>/dev/null)" = 0 ] &&
  ! grep -q ' ls ' "$shim/invocations" 2>/dev/null; then
  pass "the open ran no listing"
else
  fail "the open listed: $(sed -n '1,5p' "$shim/invocations")"
fi
# One invocation, and it is the open: grep -c rather than wc -l, whose output
# width differs between the two userlands this file gets read on.
invocations=$(grep -c '^' "$shim/invocations" 2>/dev/null)
if [ "$invocations" = 1 ] && grep -qxF -- "open --no-merge $url?receipt" "$shim/invocations"; then
  pass "and launched one client, once, on that address"
else
  fail "the shim was asked for $invocations time(s): $(sed -n '1,5p' "$shim/invocations")"
fi
after=$(pane_ids) || stop "the anchor's panes could not be listed after the shim open"
added=$(comm -13 <(tr ' ' '\n' <<<"$before" | sort) <(tr ' ' '\n' <<<"$after" | sort) | tr '\n' ' ')
[ "$added" = "$shim_block " ] || fail "the open added '$added', not just the pane its receipt named ($shim_block)"
[ "$added" = "$shim_block " ] && pass "the open created exactly one pane, the one it named"
close_pane "$shim_block" "the shim pane is gone from the session"

section "the listing cases, decided by one selector"
# Controlled listings, no browser and no Rex action: each shape a client can
# answer with has exactly one honest reading, and the selector is the only place
# that reading is written. The harness and the README's operator commands run
# this same file, so they cannot drift apart.
pick() { jq -c -f "$selector" --arg block "$1" <<<"$2"; }
expect_pick() {
  local what=$1 block=$2 listing=$3 want=$4 got
  got=$(pick "$block" "$listing")
  if [ "$got" = "$want" ]; then pass "$what"; else fail "$what: wanted $want, got $got"; fi
}
pane_browser() { printf '{"pane":{"pane":"%s"},"key":"%s","tabs":[%s]}' "$1" "$2" "$3"; }

before=$(pane_ids) || stop "the anchor's panes could not be listed before the listing cases"
expect_pick "a listing with no browser is a wrong pane" "block:2" \
  '{"browsers":[]}' '{"ok":false,"reason":"wrong_pane"}'
expect_pick "a browser on another pane is not this receipt's" "block:2" \
  "{\"browsers\":[$(pane_browser block:9 neighbor '{"id":1,"targetId":"t"}')]}" \
  '{"ok":false,"reason":"wrong_pane"}'
expect_pick "two browsers on the pane are ambiguous, not a pick" "block:2" \
  "{\"browsers\":[$(pane_browser block:2 a '{"id":1,"targetId":"t"}'),$(pane_browser block:2 b '{"id":2,"targetId":"u"}')]}" \
  '{"ok":false,"reason":"ambiguous_browser"}'
expect_pick "a tab without a target ID is not ready" "block:2" \
  "{\"browsers\":[$(pane_browser block:2 k '{"id":1}')]}" \
  '{"ok":false,"reason":"no_ready_tab"}'
expect_pick "two ready tabs are ambiguous, not the newest" "block:2" \
  "{\"browsers\":[$(pane_browser block:2 k '{"id":1,"targetId":"t"},{"id":2,"targetId":"u"}')]}" \
  '{"ok":false,"reason":"ambiguous_tab"}'
# The count decides before the readiness does: one ready tab beside one still
# starting is a browser doing two things, and picking the ready one would be a
# guess about which page the open made.
expect_pick "a ready tab beside a starting one is still ambiguous" "block:2" \
  "{\"browsers\":[$(pane_browser block:2 k '{"id":1,"targetId":"t"},{"id":2}')]}" \
  '{"ok":false,"reason":"ambiguous_tab"}'
# An id of "" is a tab that has not been named: the CLI cannot address it, so a
# target beside it does not make the tab ready.
expect_pick "an empty tab id is not an id" "block:2" \
  "{\"browsers\":[$(pane_browser block:2 k '{"id":"","targetId":"t"}')]}" \
  '{"ok":false,"reason":"no_ready_tab"}'
expect_pick "an empty target ID is not a target" "block:2" \
  "{\"browsers\":[$(pane_browser block:2 k '{"id":1,"targetId":""}')]}" \
  '{"ok":false,"reason":"no_ready_tab"}'
# The regression this selector exists for: a neighbor pane's browser is a
# perfectly good browser, and picking it would drive the wrong page.
expect_pick "a ready neighbor is not this receipt's tab" "block:2" \
  "{\"browsers\":[$(pane_browser block:1 neighbor '{"id":9,"targetId":"target-9"}'),$(pane_browser block:2 new '{"id":7,"targetId":"target-7"}')]}" \
  '{"ok":true,"browser":"new","tab":7,"target":"target-7"}'
# Eventually ready: the first listing is a tab still starting, the second is the
# same pane with the target it now drives. The caller lists again; it does not
# open again.
started_listing="{\"browsers\":[$(pane_browser block:2 k '{"id":4}')]}"
ready_listing="{\"browsers\":[$(pane_browser block:2 k '{"id":4,"targetId":"target-4"}')]}"
expect_pick "a starting tab reads as no ready tab yet" "block:2" "$started_listing" \
  '{"ok":false,"reason":"no_ready_tab"}'
expect_pick "listing again finds the tab its target, once, by id" "block:2" "$ready_listing" \
  '{"ok":true,"browser":"k","tab":4,"target":"target-4"}'
# An ephemeral client holds one browser, so no pane is matched -- and two of them
# is still a refusal, not a pick of the larger.
expect_pick "an ephemeral client with one browser resolves without a pane" "" \
  '{"browsers":[{"key":"iso","tabs":[{"id":3,"targetId":"x"}]}]}' \
  '{"ok":true,"browser":"iso","tab":3,"target":"x"}'
expect_pick "two browsers in a private client are ambiguous" "" \
  '{"browsers":[{"key":"a","tabs":[{"id":1,"targetId":"t"}]},{"key":"b","tabs":[{"id":2,"targetId":"u"}]}]}' \
  '{"ok":false,"reason":"ambiguous_browser"}'
expect_pick "and an empty private client says there is no browser" "" \
  '{"browsers":[]}' '{"ok":false,"reason":"no_browser"}'
after=$(pane_ids) || stop "the anchor's panes could not be listed after the listing cases"
[ "$after" = "$before" ] || fail "the listing cases changed the panes: '$before' -> '$after'"
[ "$after" = "$before" ] && pass "resolving a listing opened no pane"

section "each pane shows the page its own address asked for"
page A "complete|ephemeral fixture ready ?A|$url?A"
page B "complete|ephemeral fixture ready ?B|$url?B"
for query in A B control; do
  grep -qF -- "\"GET /?$query HTTP/1.1\"" "$tmp/server.log" ||
    stop "the fixture log shows no GET /?$query, so no browser fetched that page"
done
pass "the fixture served GET /?A, /?B and /?control, so both pages came over loopback"

section "same origin, separate storage"
act A eval 'localStorage.setItem("rex-ephemeral-probe", "A")' >/dev/null 2>&1
value=$(probe A)
[ "$value" = A ] || stop "A could not store a value (got ${value:-nothing}), so isolation cannot be read"
value=$(probe B)
if [ "$value" = null ]; then pass "B cannot read A's value, so the two runtimes share no storage"; else fail "B read A's value ($value), so the two runtimes share storage"; fi
act B eval 'localStorage.setItem("rex-ephemeral-probe", "B")' >/dev/null 2>&1

section "B's agent helper expires, and the next action starts it again"
# terminal-browser names its runtime directory after the bundle it came from and
# its helper socket after the browser key, so B's socket is a known path rather
# than the one listener that happens to be left over in B's runtime.
ephemeral_b=${CLIENT[B]%/client}
socket_b="$ephemeral_b/terminal-browser-ebf21da0/agent-browser/terminal-browser-${BROWSER[B]}.sock"
# Passive only: ss reads the kernel's socket table, and connecting would count as
# activity and postpone the idle expiry this section waits out. It answers 0 for
# listening, 1 for gone, and 2 for "ss itself failed" -- the last is not evidence
# of expiry, so no caller reads it as one. The table is read to the end before
# awk decides, so its size cannot cut the check short.
ss_listening() {
  local table
  table=$(ss -xlH 2>"$tmp/ss.log") || return 2
  awk -v p="$socket_b" '$5 == p && $2 == "LISTEN" { found = 1 } END { exit !found }' <<<"$table"
}
ss_failed() { stop "ss -xlH failed, so nothing can be said about $socket_b: $(sed -n '1,3p' "$tmp/ss.log" 2>/dev/null)"; }
# The listener has to be there before it can expire, or the wait below proves
# nothing about the expiry it claims to observe.
ss_listening
case $? in
  0) pass "B's helper listens on $(basename -- "$socket_b")" ;;
  1) stop "B's last action left no listener at $socket_b; a bundle other than the audited one installs it elsewhere, so this path would need updating" ;;
  *) ss_failed ;;
esac
wait_absent() {
  local deadline=$((SECONDS + $1))
  while :; do
    ss_listening
    case $? in
      0) ;;
      1) return 0 ;;
      *) ss_failed ;;
    esac
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 2
  done
}
# The adapter exports AGENT_BROWSER_IDLE_TIMEOUT_MS=30000. 55s leaves room for
# the timer's own granularity, and a helper that outlives it is the failure.
if wait_absent 55; then pass "B's helper stopped listening inside the 30s idle bound"
else fail "B's helper was still listening 55s after its last action"; fi
page B "complete|ephemeral fixture ready ?B|$url?B" "the next action reconnected to the same page and state"
ss_listening
case $? in
  0) pass "that action listens again at the same socket" ;;
  1) fail "the action answered with no listener at $socket_b" ;;
  *) ss_failed ;;
esac
value=$(probe B)
if [ "$value" = B ]; then pass "B's stored value survived the expiry and the reconnect"
else fail "B lost its stored value across the expiry (got ${value:-nothing})"; fi

section "closing A's pane leaves B alone"
close_pane "${BLOCK[A]}" "A's pane is gone from the session"
page B "complete|ephemeral fixture ready ?B|$url?B" "B still shows its own page"
value=$(probe B)
if [ "$value" = B ]; then pass "B kept its own value after A closed"
else fail "B lost its own value after A closed (got ${value:-nothing})"; fi

section "closing B's pane, by the ID this run was given"
close_pane "${BLOCK[B]}" "B's pane is gone from the session"
# Same 30s expiry as above: a helper that outlives its pane is a leak.
if wait_absent 55; then pass "B's helper listener went with its pane"
else fail "B's helper still listens on $socket_b 55s after its pane closed"; fi

echo
if [ "$failed" != 0 ]; then echo "FAIL: see the named failures above"; exit 1; fi
echo "PASS: the adapter returned its receipts, resolved them without opening again, and isolated and reconnected its targets"
