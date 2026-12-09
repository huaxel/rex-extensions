# rex-ladybird

Part of [rex-extensions](../../README.md), a collection of ways to extend Rex.
This one is not only about Rex: the CLI half drives the browser with no Rex at all.

Rex integration for Ladybird's terminal mode (`--headless=terminal`). Rex owns the
pickers and the layout; Ladybird owns the page.

`ctrl+b w` picks an address from your browser history and loads it in the pane. From
there it is an ordinary browser: click links, `alt+←` to go back, scroll with the
wheel. Scripts and agents get the same browser from the command line, without Rex.

## What you need

- **Rex**, the terminal multiplexer (0.1.0-preview or newer). This is a Rex module: it
  uses `rex.ui.pick`, `rex.session.new_split` and the action registry, so without Rex it
  does nothing. Rex is in preview and is not installable from this repository — if you
  do not already run it, read this as a worked example rather than a drop-in. The two
  browser surfaces it drives (the APC command channel and the DevTools subset) are
  documented below and are useful on their own, with any terminal client.
- **A Ladybird build with terminal mode** (`--headless=terminal`). A source build — the
  release app does not have it. Looked for in `~/projects/ladybird`, `~/ladybird`,
  `~/src/ladybird` and `/Applications/Ladybird.app`, then `ladybird` on `PATH`;
  `LADYBIRD_BINARY` overrides all of it.
- **A terminal that draws graphics** with the Kitty graphics protocol — kitty, ghostty,
  wezterm. Terminal mode sends the page as images; elsewhere there is nothing to see.
- **python3** for `bin/ladyctl` and the optional cookie importer.

## Install

From the collection, which links this extension where Rex looks for a module and puts
`ladyctl` on `PATH`:

```sh
git clone https://github.com/huaxel/rex-extensions ~/projects/rex-extensions
cd ~/projects/rex-extensions && ./install.sh rex-ladybird
```

The installer adds one load line to `~/.config/rex/init.lua` and rolls the file back if
Rex rejects it: a config that no longer loads costs you every key you had. See the
[collection README](../../README.md) for `PREFIX`, `REX_CONFIG` and the rest.

Then the keys, in the same `~/.config/rex/init.lua`:

```lua
rex.bind("ctrl+b>w", "ladybird_open")
rex.bind("ctrl+b>l", "ladybird_new")
rex.bind("ctrl+b>u", "ladybird_url")
rex.bind("ctrl+b>k", "ladybird_links")
rex.bind("ctrl+b>c", "ladybird_click")
rex.bind("ctrl+b>n", "ladybird_tab_new")
rex.bind("ctrl+b>b", "ladybird_tabs")
rex.bind("ctrl+b>x", "ladybird_tab_close")
```

Then `rex config reload`. `rex keymap` should list the eight bindings; if they are
missing, the module was not found on Rex's `package.path` — the symlink above is what
puts it there.

The module locates `bin/ladyctl` beside itself, so a checkout works without the second
symlink; it falls back to `~/.local/bin/ladyctl` for a config-directory install.

## One address picker for two browsers

`browser_open` always opens a **new pane** beside the caller. With no `url` it
shows the history picker; with `url` it never prompts. The default backend is
`terminal-browser` (its CLI must be on the Rex host's PATH). Ladybird is not
required for that backend. To bind the picker, use `rex.bind("ctrl+b>w", "browser_open")`
instead of the Ladybird-only binding above.

```sh
rex do browser_open url=https://example.org --json
rex do browser_open backend=ladybird url=https://example.org --json
```

Both return `backend` and `block_id`. For Ladybird, use
`ladyctl -b BLOCK_ID snapshot`, and the address is delivered over the browser's
own command channel, so the call is the navigation. Existing `ladybird_open`
still reuses a pane.

### Resolving a terminal-browser receipt

For terminal-browser the call is a **launch**, not a launch plus a lookup. It
returns as soon as the pane exists, and says so:

```json
{"opened":true,"ready":false,"reason":"discovery_pending","backend":"terminal-browser",
 "session":"persistent","block_id":"block:2","url":"https://example.org",
 "client":"/home/me/.local/bin/terminal-browser"}
```

`ready:false` means **not checked**, not "not ready": there is no `browser` and
no `tab`, because neither was looked up. That is deliberate. A browser's startup
is asynchronous, so a lookup on this path would either be unbounded or report a
timeout for a pane that already exists — and a caller that retries an open gets
a second pane. Nothing here lists, sleeps, retries, or falls back to the active
browser or a URL match.

Resolving is a read-only listing you run yourself, against the pane and client
the receipt named. It is not a second Rex action, and it never opens a pane.
Save the receipt, list with its `client`, and let
[`select-browser-tab.jq`](select-browser-tab.jq) read the listing — the same
file the live gate uses, so the two cannot drift. These are **Bash** commands,
and every path in them, like every other path in this README, is relative to the
repository root. The Nushell form of the same `env` prefix is `with-env`, below.

```bash
# On the Rex host. ANCHOR_BLOCK is the pane to open beside, which `-b` names
# when the caller is not inside one. $block and $client are the receipt's own.
rex do -b ANCHOR_BLOCK browser_open url=https://example.org --json >receipt.json
block=$(jq -r .block_id receipt.json)
client=$(jq -r .client receipt.json)
env REX_BLOCK="$block" "$client" ls --all --json >listing.json
jq -f extensions/rex-ladybird/select-browser-tab.jq --arg block "$block" listing.json
```

That prints one of:

```json
{"ok":true,"browser":"chromium-1","tab":1,"target":"5C3F…"}
{"ok":false,"reason":"no_ready_tab"}
```

The reasons are `wrong_pane` (no browser reports that pane), `ambiguous_browser`
(more than one does), `no_key`, `no_ready_tab` (the browser's one tab is still
starting: no id or no `targetId` yet) and `ambiguous_tab` (more than one tab,
ready or not). On a failure **list again** — never open again, and
never feed a tab from somewhere else back in. Pass the `ok` result's `browser`
and `tab` to `"$client" action --browser KEY --tab ID -- snapshot`; `target` is
evidence that the tab is the one driving the page, and that command does not
take it. For an ephemeral session leave `--arg block ""` empty, because its
private client holds one browser and needs no pane to find it. A listing that
fails or is empty is not evidence the page is gone: it is evidence only about the
listing.

For an ephemeral session the same three steps apply, with `session=ephemeral`
in the open and an empty block:

```bash
rex do -b ANCHOR_BLOCK browser_open session=ephemeral url=https://example.org --json >receipt.json
client=$(jq -r .client receipt.json)
env REX_BLOCK= "$client" ls --all --json >listing.json
jq -f extensions/rex-ladybird/select-browser-tab.jq --arg block "" listing.json
```

In **Nushell**, the environment prefix is `with-env`, and `jq` is the same
program:

```nu
with-env { REX_BLOCK: $block } { ^$client ls --all --json } | save -f listing.json
^jq -f extensions/rex-ladybird/select-browser-tab.jq --arg block $block listing.json
```

From SSH, pass `-b BLOCK_ID` to `rex do browser_open` to select the anchor.
The caller does not need to be inside a Rex pane. On NixOS, first check
`terminal-browser --version` on the Rex host: the upstream Electron binary
may need a Nix-wrapped launcher with its shared libraries on the search path.
Version 0.15.9 can start Chromium headlessly when neither `DISPLAY` nor
`WAYLAND_DISPLAY` is set; an X server is not always necessary.

On NixOS the [browser package](../../nix/browser.nix) supplies the runtime
libraries for the existing upstream install, without replacing its launcher.
From the repository root:

```sh
nix-build -E 'with import <nixpkgs> {}; callPackage ./nix/browser.nix {}' -o rex-browser-result
./rex-browser-result/bin/rex-terminal-browser --version
rex do ./rex-browser-result/share/rex/browser.lua --action browser_open url=https://example.org --json
```

Keep the result symlink as a Nix GC root. Use its `bin/rex-terminal-browser`
for agent commands too. To expose `browser_open` by name, load the packaged
`share/rex/browser.lua` with `dofile` in your managed Rex config **instead** of
also loading `rex-ladybird`. The script invocation does not require that change.

### Disposable sessions on NixOS

`rex do browser_open session=ephemeral url=https://example.org --json` uses a
fresh terminal-browser process with an in-memory page partition and isolated
runtime files on user tmpfs. For `action` commands use the **`client` path in the
receipt** and the `browser` and `tab` a listing of that client resolved to, not
the normal launcher; `target` is evidence that the tab drives the page, not an
argument. Omit `session` for the usual persistent browser. Closing the
pane ends its browsing session. Its detached agent helper expires after 30
seconds of inactivity; the next action reconnects if the pane is still open.
Scratch files can remain in the user runtime directory until logout; this is not
an anonymity or secure-erasure feature.

This adapter uses Xvfb with authentication and no TCP listener. It targets the
verified Linux 0.15.9 browser bundle by digest: upstream exposes a memory
partition internally but not on its CLI. A different bundle requires review;
the adapter does not edit the installed browser or change keyring settings.

### Verifying the adapter

Three gates, cheapest first. Only the first runs with the ordinary suite; the
other two are explicit, because they need a Linux host and things CI does not
carry. Every command below is run from the repository root, and every path in it
is relative to that root.

| gate | command | needs |
| --- | --- | --- |
| syntax, lint, digest refusal | `bash test/run.sh` | Bash, Node, shellcheck |
| the pinned Linux package | `bash test/ephemeral_contract.sh --nix-build` | Linux, Nix, jq, network |
| the real lifecycle | `REX_BROWSER_CONFIG=… bash test/ephemeral_live.sh` | Linux, Rex, terminal-browser 0.15.9, Python 3, jq, iproute2 (`ss`), tmpfs `XDG_RUNTIME_DIR`; no `REX_BLOCK` |

`test/run.sh` runs the first gate as `ephemeral adapter contract`. It parses
`nix/ephemeral.sh` and `nix/ephemeral.cjs`, lints the shell fragment, and runs
the Node entry against a synthetic bundle to prove it still refuses a digest it
does not know: the check wants the unsupported-bundle message, not a missing
module. It also fails, rather than skipping, when Node or shellcheck is absent,
since a skipped digest gate looks exactly like a passing one.

The build gate fetches nixpkgs revision
`c555305170f8bdcc9d420912c04cdf3d6d61d08c` with NAR hash
`sha256-P2MPChVGraSc3Lt8RCUpTwu07reSinLxqmVV/rzq2io=`, then builds
`nix/browser.nix` with that store path named in the build itself, so no `NIX_PATH`
or host channel can stand in for it. Verifying the hash is the point: a retagged
tarball cannot pass for the input this was checked against. The gate does not
start the built launcher, because the host that builds it has no browser; only
the live gate starts Electron. CI runs it in its own `package` job on Ubuntu
24.04, with the distribution's `nix-bin`, its daemon started through `systemctl`
and `NIX_REMOTE=daemon`, and the sandbox left on. Debian's `nix-bin` serves the
daemon socket to the `nix-users` group only, so the install step adds the runner
to that group with `sudo usermod`, and the steps after it enter the group with
`sg`, since a running job keeps the groups it started with. Nothing after the
install runs as root: a separate probe pings the daemon as the runner user and
stops there if it does not answer, so a socket the runner may not reach is
reported as that and not as a failed build. The [hosted package
run](https://github.com/huaxel/rex-extensions/actions/runs/48265742771) passed
the probe and the build. It builds the package and starts no browser; the live
gate below is the one that runs Electron.

The live gate is the only check that starts Electron. It needs no `REX_BLOCK`, so
it runs from a plain shell over SSH as readily as from inside a Rex pane. It opens
one anchor pane on the connected server, two `session=ephemeral` targets on a
loopback fixture (port 0 on `127.0.0.1`), and one plain `?control` GET from
outside the browser. Each target is opened for its receipt and resolved by a
listing of the client that receipt named, and the gate then checks the DOM, the
address and the fixture's own log agree with the per-pane query. It proves
same-origin `localStorage` stays separate, then confirms the second pane keeps
its page and its value after the first closes.

Opening is checked before any of that, with a launcher the run owns: a script
whose `open` records itself and sleeps in the pane, and whose `ls` would stall
rather than answer. The gate asserts the receipt comes back inside its budget
(this is the one place the elapsed time is measured), that it names that client
and one pane, that exactly that pane appeared, that no listing was invoked, and
that the client was asked to open once. The counts are read after a bounded wait
for the new pane's own marker, since the receipt returns before that pane's
process runs. It then runs the listing shapes a client can answer with — wrong
pane, empty, a tab with no target ID, an empty tab ID, an empty target ID, a
ready tab beside a starting one, two browsers, two ready tabs, and eventually
ready — through the same `select-browser-tab.jq` an operator uses, and asserts
that resolving them opened no pane. Those cases need no browser, so they cost
nothing on a host that has already done the rest.

The helper socket is a path, not a search: terminal-browser names it after its
own bundle directory and the browser key, so the second pane's socket is derived
from the client the receipt returned and the tab the listing resolved. Watching
that path passively through `ss`, the gate asserts it is listening, gone within
55 seconds (the adapter sets a 30 second idle bound), and listening again on the
same path after the next action, with the pane's stored value intact. An `ss`
that fails is reported as a failed check, never read as the socket having
expired. Every wait is bounded; the panes and the anchor are closed by the exact
IDs the run was given, through a JSON listing read back after each close, and no
session is killed and no runtime directory removed. A missing prerequisite, and
an interrupted run, exit non-zero instead of reporting a skip or a green.

## Why

Ladybird's terminal mode already renders a real page in a Rex pane and exposes a
command channel on its own stdin:

```
ESC _ ladybird;open;<url> ESC \
```

That is the whole interface this module needs. Navigation is written into the
pane's pty, so the address bar can be a native Rex picker instead of the
in-terminal prompt, and no keystrokes are faked.

## Actions

| Binding | Action | What it does |
|---|---|---|
| `ctrl+b>w` | `ladybird_open` | Pick from Chrome + Ladybird history, or type an address/search, and load it |
| `ctrl+b>l` | `ladybird_new` | Open a Ladybird pane beside the focused one at the picked address |
| `ctrl+b>k` | `ladybird_links` | Pick a link from the page's current DOM and load it |
| `ctrl+b>c` | `ladybird_click` | Pick any control the page offers — a button, a field, a menu item — and click it |
| `ctrl+b>n` | `ladybird_tab_new` | Open a new tab (block) beside the active one at the picked address |
| `ctrl+b>b` | `ladybird_tabs` | Pick an open tab and bring it to the front |
| `ctrl+b>x` | `ladybird_tab_close` | Close the picked tab |
| `ctrl+b>u` | `ladybird_url` | Read the address (DevTools when available, status line otherwise) and copy it |

Every action is also in Rex's command palette under "Browser", and the ones that open
something take `url=` so they can be driven from scripts:

```sh
rex do ladybird_open url=https://example.com
rex do ladybird_url --json
```

## How it finds the right pane

1. the focused block, when it is running Ladybird;
2. the block an earlier action drove (`~/.local/state/rex-ladybird/current`);
3. a pane with the exact configured label, then any pane whose label starts with it.

Detection asks the terminal what the block is running
(`com.superlogical.terminal.process`, matching `Ladybird`/`Ladybird.app`) rather
than scraping the status line, which is truncated to the pane width.

## Options

| option | default | meaning |
| --- | --- | --- |
| `binary` | `LADYBIRD_BINARY`, then the build paths above | the terminal-mode executable |
| `profile` | `${XDG_DATA_HOME:-~/.local/share}/ladybird-terminal-profile` | `--profile-path`, a persistent profile |
| `device_pixel_ratio` | `2` | passed through to the renderer |
| `label` | `"Ladybird"` | the pane label used for detection |
| `chrome_history` | the first Chrome-family `History` that exists | picker source; a missing file is an empty history |
| `history_items` | `400` | how many visits the picker offers |
| `devtools_port` | `9317` | first port of the range panes allocate from |
| `ladyctl` | `bin/ladyctl` beside the module | the CLI |
| `hide_status_line` | `true` | needs the patch below; harmless otherwise |

State lives in `${XDG_STATE_HOME:-~/.local/state}/rex-ladybird`. Passing
`--temporary-profile` is deliberately not an option: it throws cookies away on exit.

Launching a pane uses `--profile-path`, never `--profile NAME` — named profiles are
not created in headless mode (it makes an empty directory and no database).

## Platform

macOS is where the Ladybird half was built and measured: the pickers, the pane registry
and the fallback from DevTools to the status line, against a real Rex server. Linux has
evidence for two narrower tiers, and neither of them is a Ladybird pane: CI runs this
extension's `test/run.sh` on Linux and macOS against the collection's fake Rex, and the
terminal-browser ephemeral flow has been run on NixOS, where its live gate started
Electron and isolated one tab from another. Its pinned package is built on Linux, but
on Ubuntu in CI, and that job never starts the browser. Stock Ladybird on Linux is
unmeasured: the module reads XDG directories, finds `wl-copy`, `xclip` or `xsel` for the
clipboard, and looks for Chrome, Chromium, Brave and Edge histories under `~/.config`,
but nobody has driven a Ladybird pane there and reported it.
A new tab picks its DevTools port with `nc -z -w 1` from `PATH`, which the macOS and
OpenBSD netcats both accept. Only a refused connection counts as free; a missing `nc`
or one that errors stops the open before a pane exists, instead of guessing a port.
`bin/ladybird-import-chrome-cookies` decrypts with the macOS Keychain, so importing
cookies is macOS-only. Windows is untested.

## Known limits

- Chrome's History file is read with `?immutable=1` because Chrome holds a lock on it;
  a very recent visit may be missing from a picker until Chrome flushes.
- Ladybird writes `History.db` lazily, so until it exists the picker is Chrome-only.
- The status line cuts a long URL at the pane width; with the patch applied the address
  should be read from DevTools (`ladyctl`), which is what this module does first.
- Picker answers come from `rex.ui.pick`; `rex do ladybird_open` will wait for one.

## `ladyctl` — the CLI half

`bin/ladyctl` reaches the same browser without Rex's help, so scripts,
agents and other tools use the same two surfaces:

```sh
ladyctl ls              # the panes this module launched: block, port, address, title
ladyctl tabs            # the tabs inside one pane, with their real titles and URLs
ladyctl url | title     # current page
ladyctl links --limit 50
ladyctl snapshot        # number the controls (e1, e2, …) and read the page text
ladyctl eval 'document.querySelectorAll("a").length'
ladyctl eval 'const ids = [...document.images].map(i => i.src); return ids.length'
ladyctl eval 'await new Promise(r => setTimeout(r, 500)); return document.title'
ladyctl click e2        # a ref from the last snapshot, or any CSS selector
ladyctl type e1 'ladybird browser' --clear --submit
ladyctl press tab enter
echo 'document.title' | ladyctl eval -
ladyctl wait --text Saved --timeout 10
ladyctl open https://example.com     # via DevTools, or the APC channel as a fallback
ladyctl back | forward | reload | quit
ladyctl focus | close   # hand a pane the keyboard, or close it
```

It reads the port and the pane from the same state directory as this module.

**Several panes are open?** `-b` picks which one, by block id, id suffix, or part
of the address it was opened at, and every command takes it:

```sh
ladyctl ls                             # block:7  9317  https://example.com/  Example Domain
ladyctl -b block:7 url                 # the full id
ladyctl url -b 7                       # the suffix
ladyctl snapshot -b example.com        # part of the address
```

Without `-b` a command drives the pane the module last opened, exactly as before.
A target that names two panes is refused rather than guessed, and `ls` marks the
panes whose port no longer answers (`live` in `--json`) instead of hiding them.

`snapshot` is what makes the page drivable rather than readable: it marks every
control it lists with `data-lb-ref`, so `click e3` is that control even after the
page has moved around, and it fails by name when the page no longer has it. The
text is capped at 20000 characters (`--max 0` for all of it), `--json` returns
the whole page as one object, and `--list` prints one control per line —
`ref<TAB>kind<TAB>label[<TAB>flags]` — for the Rex picker behind `ctrl+b>c`.

`type` writes real keystrokes into the pane with `rex send`, after focusing the
field through the page, so autocomplete, validation and framework models see the
same events a person's typing produces.

`eval` takes an expression or a function body, so `const n = 2; return n * 21` works,
and it awaits: `await new Promise(r => setTimeout(r, 50)); return 'done'` comes back
as `done`. A script that throws exits 1 with the error's own message; a script with a
syntax error exits 1 with `no evaluation result`, because Ladybird sends nothing at all
for a script it cannot compile, and a missing answer and a dead console look alike from
the client.

Exit status is meant for scripts: an unreachable DevTools server exits 1 with
`cannot reach the devtools server on PORT`, `click` exits 1 with
`no element matches SELECTOR` instead of reporting a silent no-op, `click e3`
exits 1 with `no element e3` when the snapshot is older than the page, and `-b`
exits 1 when the target names no pane or two. `type` refuses to type when the field
did not take focus rather than sending the text to whatever has it, and `wait` names
what it waited for and how long: `waited 10s for the page to mention "Saved"`.

## The two surfaces, and what each is good for

**APC command channel** — `ESC _ ladybird;<command>;<argument> ESC \` written into the
pane's pty. Terminal mode implements exactly `open`, `back`, `forward`, `reload`,
`quit`, `frames`. No port, no extra process, works over ssh; write-only.

**Firefox Remote Debugging Protocol** — `--devtools=PORT` (also accepted in headless
mode). Length-prefixed JSON over TCP, and the parts worth knowing:

```text
root     listTabs                          -> tabs[].{actor,title,url,browserId}
tab      getWatcher                        -> watcher actor
tab      navigateTo {url} | goBack | goForward
tab      reloadDescriptor {bypassCache?}   | getFavicon
watcher  watchTargets {targetType:"frame"} -> target-available-form
target   {actor, consoleActor, inspectorActor, threadActor, styleSheetsActor}
frame    reload | goBack | goForward | listFrames | listWorkers | detach
console  evaluateJSAsync {text}            -> resultID, then evaluationResult
```

There is no `attach` on the tab or frame actor — the child actors arrive in the
`target-available-form` payload, and `evaluateJSRequest` does not exist; the console
accepts `evaluateJSAsync` only.

**Files** — `data/Ladybird.db` (cookies, storage), `History.db`, `Sessions.db` for
anything that is not live.

## Where a new surface would go

If a query is not covered, the cheapest addition is another command in terminal
mode's `handle_command` (one `if` in `LibWebView/TerminalWebView.cpp`) which replies
over the same APC channel: `ladybird;url` → `ESC _ ladybird;state;<url>;<title> ESC \`.
That is upstreamable and small, whereas scraping the status line is bounded by pane
width and the DevTools server requires a port and a second connection.

## Tabs

A tab is a Ladybird block: `ladybird_tab_new` splits beside the active tab, gives the
new block its own DevTools port, and records `block_id<TAB>port<TAB>url` in
`${XDG_STATE_HOME:-~/.local/state}/rex-ladybird/tabs`. A pane opened with
`ladybird_new` is the same thing without the zoom, so both appear in the picker and
neither reuses a port. Entries whose block has left its window are dropped when the
registry is read, so closing a pane by hand needs no cleanup. Every tab is its own process but they all share
one `--profile-path`, and therefore one cookie jar: headless instances skip the
profile coordination the GUI does, so nothing refuses the second one. Measured on
this machine: three tabs, three processes, one profile, all live at once.

Showing a tab is `session.zoom_block`, so the active page fills the window while the
other tabs stay laid out behind it with their programs still running. Switching is
therefore free (no reload) and does not touch the pty.

**Layers do not work for this.** `session.new_layer` does create a full-window
floating layer, and `set_layer_state` does minimize and raise it, but the layers did
not survive: the blocks ended up detached from every window (still running, no longer
reachable through `session.view`), which is why tabs are blocks plus zoom instead.

Each tab is a full browser, so memory scales with tab count (the UI process plus its
WebContent children). Closing tabs matters more here than in a normal browser.

## Hiding terminal mode's own status line

The bottom row is drawn by Ladybird and cannot be disabled from outside: it is
positional (`CUP` to the last row), so giving the pty a fake extra row does not help —
the terminal clamps the cursor and the line still lands on the last visible row
(verified against Rex/Ghostty). `patch/ladybird-status-line.patch` adds the small change
that makes it optional:

- `ESC _ ladybird;chrome;off ESC \` (and `on`) toggles it at runtime;
- with it off the page fills the whole pane, and `ctrl-l` is swallowed instead of
  opening a prompt that would be typed blind.

Ladybird does not accept pull requests from non-maintainers
([`CONTRIBUTING.md`](https://github.com/LadybirdBrowser/ladybird/blob/master/CONTRIBUTING.md)),
so this stays a local patch: `docs/PR-status-line.md` is the proposal, and a branch with
the same commit sits in [the fork](https://github.com/huaxel/ladybird/tree/terminal-status-line-toggle)
as a reference. Apply it to a checkout and rebuild:

```sh
cd path/to/ladybird
git apply path/to/rex-extensions/extensions/rex-ladybird/patch/ladybird-status-line.patch
./Meta/ladybird.py build
```

Built and measured here: the page area grows by exactly one text row
(`window.innerHeight` 184 → 192 CSS px in a 48-row pane), the line stops being drawn,
and `ctrl-l` is swallowed while hidden. `ladyctl chrome off` sends the command, and an
unpatched browser answers with an `unknown command: chrome` notice.

The module sends `chrome off` to each new pane while `hide_status_line` is true, so an
unpatched browser loses nothing but five seconds of notice.

Build prerequisites that were missing on the machine this was developed on (macOS,
arm64): the autotools
vcpkg wants for `gperf`/`skia` (`brew install autoconf autoconf-archive automake
libtool make`), a `libtoolize` shim so Apple's `libtool` stays first on `PATH` (skia
links with `libtool -static`), and the pinned Rust toolchain from `rust-toolchain.toml`
(1.98.0 plus `rust-src`) wired in with `-DRUST_CARGO=` / `-DRUST_RUSTC=` — a newer
toolchain fails the build because `Atomic::fetch_update` is deprecated under `-Dwarnings`.

## Tests

This extension's checks are its own:

```sh
bash extensions/rex-ladybird/test/run.sh
```

The Lua suite runs `init.lua` against the collection's fake Rex, so the command
channel, the tab registry, port allocation, the pickers and the fallback from
DevTools to the status line are checked without a browser; `test/ladyctl_test.py`
pins the CLI's exit codes against a fake DevTools server. `HOME` and
`XDG_STATE_HOME` point into a temporary directory, so the registry files are real
files the tests read back.

Not covered: the patch itself (needs a compiled browser — see the build recipe
above), and anything that requires Rex to actually lay out panes.

## License

MIT, see [`LICENSE`](../../LICENSE). `patch/ladybird-status-line.patch` is a diff against
[Ladybird](https://github.com/LadybirdBrowser/ladybird), which is BSD-2-Clause: the
patched files stay Ladybird's, and the patch is offered under their terms.
