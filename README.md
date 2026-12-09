# rex-extensions

Ways to extend and customize [Rex](https://www.superlogical.com/rex), the terminal
multiplexer: small modules that add actions, pickers, panes and palettes to it, plus
the notes on Rex's extension surfaces that make writing your own one cheap.

Each extension is a plain Rex module — a directory on Rex's `package.path` with an
`init.lua` — so nothing here is a plugin API. The repository is a collection, an
installer, and a shared test rig; you can take one extension and ignore the rest.

| extension | what it gives you | needs |
| --- | --- | --- |
| [`rex-ladybird`](extensions/rex-ladybird/) | A real browser in a Rex pane: pick an address from Chrome's history, follow a page's links, click its controls, switch tabs. Plus `ladyctl`, which drives the same browser from a script or an agent with no Rex at all | a Ladybird build with terminal mode |
| [`tui-launcher`](extensions/tui-launcher/) | One key, a list of the tools you actually run (from atuin history), launched in the focused pane's folder | `atuin`, `sqlite3` |
| [`appearance`](extensions/appearance/) | Terminal palettes applied through the terminal's own `set_theme`, Tokyo Night included, no restart | nothing |
| [`resume-doctor`](extensions/resume-doctor/) | Which panes come back after a server restart, why the others will not, and the trust rule that would fix them | nothing |
| [`rexchat`](extensions/rexchat/) | A read-only local web view of sessions as conversations, sorted by which one is waiting on you | `python3` |

[`docs/extending-rex.md`](docs/extending-rex.md) is the guide: every surface Rex
exposes to Lua, what each one is good for, and which extension here demonstrates it.

### Elsewhere

Some Rex extensions are big enough to want their own repository, their own CI and
their own release notes. They are not vendored here; these are the ones this
collection is built alongside:

| project | what it gives you |
| --- | --- |
| [`rex-worktrunk`](https://github.com/haxybaxy/rex-worktrunk) | Project and Git worktree pickers driven by [worktrunk](https://github.com/max-sixty/worktrunk): pick a repo, pick a worktree, one Rex session per worktree, remove one safely |
| [`rex-sessionizer`](https://github.com/haxybaxy/rex-sessionizer) | One key, a fuzzy list of your project directories, a session for whichever you pick — the `tmux-sessionizer` loop |
| [`awesome-rex`](https://github.com/haxybaxy/awesome-rex) | A curated list of tools, plugins and integrations for Rex — the place to look before writing one of these yourself |

The rule of thumb: a self-contained program wrapped for Rex (worktrunk, atuin,
`fzf`) earns its own repo; a few hundred lines that register actions, pickers and
panes belongs in the collection.

## Install

```sh
git clone https://github.com/huaxel/rex-extensions ~/projects/rex-extensions
cd ~/projects/rex-extensions && ./install.sh
```

`./install.sh` with no arguments installs every extension: it symlinks each extension
where Rex looks for modules, links the helpers into `~/.local/bin`, and adds one line to
`~/.config/rex/init.lua`:

```lua
require("rex-extensions").setup{}
```

That line loads whatever is linked, so installing another extension later does not touch
the file again. Before keeping it the installer runs `rex config check`; if Rex rejects
the result, the file is restored byte for byte. A config that no longer loads costs you
every key you had, which is worse than not being installed.

A destination the installer did not make is a refusal, not something to replace. It works
out every link it is about to make — the collection, each extension, each helper — before
it makes any of them, and stops if one is taken by a file, a directory, or a symlink into
another checkout, naming the destination:

```
rex-extensions: /home/you/.local/bin/rexchat exists and is not a symlink this installer made. Move it aside yourself, then run this again
```

Nothing is linked and `init.lua` is untouched when that happens, so a conflict at the end
of the list cannot leave half an install behind. A link the installer already made is left
as it is, which is why running it twice changes nothing. There is no force flag: look at
the file, decide whether you still need it, and move it yourself.

That list is arguments, handed to the same function twice — once to check, once to link —
so the checks and the linking cannot disagree about what a destination is. It is not a
line-per-link file, so a destination containing a space, a tab or a newline is linked whole
instead of being split into two paths. Two links on one destination — the same extension
named twice, two extensions shipping the same helper name, an extension called
`rex-extensions` — are refused in that same pass, before the first link is made.

A config that already loads the collection is left exactly as it is, in whatever words it
says so: a managed file's `pcall(require, "rex-extensions")` counts, and the installer never
puts a second `setup` call beside it. If it cannot add the line at all — a read-only file in
a store, say — it names the file and stops before the first link, so a refusal to write
costs nothing either.

Name extensions to install only those, and use the same variables as before for a
different prefix or another account's config:

```sh
./install.sh appearance rex-ladybird
PREFIX=/usr/local ./install.sh
REX_CONFIG=/path/to/init.lua ./install.sh
```

A name is one directory in `extensions/`, not a path to resolve: `./install.sh ..` and
`./install.sh rex-ladybird/bin` are refused as names, before either can become a
destination. In both directions, so removal refuses them too.

Bindings are yours to choose, in the same `init.lua` — every action also appears in Rex's
command palette, grouped by category. This is the set the extensions were built with:

```lua
require("rex-extensions").setup{}
rex.bind("ctrl+b>a", "tui_launcher")
rex.bind("ctrl+b>y", "terminal_theme")
rex.bind("ctrl+b>w", "ladybird_open")
rex.bind("ctrl+b>l", "ladybird_new")
rex.bind("ctrl+b>u", "ladybird_url")
rex.bind("ctrl+b>k", "ladybird_links")
rex.bind("ctrl+b>c", "ladybird_click")
rex.bind("ctrl+b>n", "ladybird_tab_new")
rex.bind("ctrl+b>b", "ladybird_tabs")
rex.bind("ctrl+b>x", "ladybird_tab_close")
rex.bind("ctrl+b>R", "resume_doctor")
```

Then `rex config reload`, and `rex keymap` to check they were picked up.

Removing one is the same command in reverse. It unlinks only what the installer could
have made — the same rule as installing: a directory, or a symlink into somewhere else,
is somebody's work and is refused — and it leaves the load line alone, because that line
loads whatever is linked:

```sh
./install.sh --remove tui-launcher
```

## How Rex finds these

Rex resolves `require("name")` off `package.path`, with `~/.config/rex` on it, so the
directory name under `~/.config/rex` *is* the module name. The installer therefore makes
one symlink per extension (`~/.config/rex/rex-ladybird` → `extensions/rex-ladybird`), and
each extension also works on its own:

```lua
require("rex-ladybird").setup{}
```

`init.lua` at the root is the collection's own module. Installed, it loads whatever the
installer linked into `~/.config/rex`: a module whose link is there loads, and one you
removed does not — even though its source is still in the checkout. From a checkout that
is not installed there is no link for `require` to follow, so load the file by path and
ask for its own checkout in the same call:

```lua
dofile("/path/to/checkout/init.lua").setup{ checkout = true }   -- nothing linked
```

Either way it takes the same options, and `checkout` also accepts a directory, for a
checkout that is not the one this file came from:

```lua
require("rex-extensions").setup{
  extensions = { "appearance", "rex-ladybird" },        -- nil loads every installed one
  options = { ["rex-ladybird"] = { hide_status_line = false } },
}
```

Naming an extension that is not linked is an error that says how to link it. Leaving the
list out means "whatever is installed", which is why removing one takes effect on the next
reload and why nothing has to record the set twice. A name or option that does not exist is
refused where it is written, rather than failing later inside an extension.

## Adding an extension here

An extension is a directory with an `init.lua`; the rest is convention, and the suite
checks it.

```
extensions/<name>/
├── init.lua       the module: options, setup(), actions, and what is checkable
├── README.md      what it is for, what it needs, its keys
├── bin/           optional helpers, linked onto PATH by the installer
└── test/run.sh    optional; the repository runner calls it if it exists
```

- **Add the name to `local MODULES` in the root `init.lua`.** Nothing else loads it, and
  `test/manifest_check.py` fails when the list and the directories disagree.
- **`setup(opts)` validates and registers, and returns the module.** An unknown option is
  an error naming the option, not a silent no-op. Keep defaults in `M.options` so the
  error can be precise.
- **Name actions `snake_case`, give them a `title`, a `description`, a `category` for the
  palette, `keywords` for search, and an `args` schema** (`{ url = "string?" }`) when
  they can be driven from the command line: `rex do ladybird_open url=https://example.com`.
- **Errors say what to do.** `no Ladybird pane to drive; open one with ctrl+b l` beats
  `attempt to index a nil value`, especially from a picker that cannot show a stack trace.
- **State goes in its own directory** under `${XDG_STATE_HOME:-~/.local/state}/<name>`,
  so two extensions never share a file.
- **Do not type into a terminal when the program has a channel.** `rex-ladybird` writes
  APC commands into the pty; `tui-launcher` types only because a shell has no channel.
- **Test against the fake.** `test/fake_rex.lua` is an in-memory Rex that records every
  call, and `test/helper.lua` gives a test `section`, `check`, `error_of` and a fresh copy
  of the module. Neither needs a server, a browser or a terminal. See
  `extensions/appearance/test/theme_test.lua` for the smallest example.
- **Say what you cannot check.** Only the launcher's live fixture needs a running Rex,
  and it skips loudly when there is none; CI has no Rex, so that skip is the honest
  state. What can be checked anywhere — the ranking over query rows — is a separate
  suite that never skips.

## Tests

```sh
bash test/run.sh
```

The runner checks the scope trap (`test/scope_check.py` rejects a name read above the
`local` that declares it), the module list (`test/manifest_check.py`), the relative links
between the READMEs (`test/links_check.py`), programs run by a path a host may lack —
`/bin/test` is not on NixOS, so run tools by name (`test/tool_paths_check.py`) — the
collection module itself, then each
extension's `test/run.sh`, shellcheck, the Python helpers, and the installer against a
temporary account — including a fresh load of the installed config after every install and
removal (`test/installed_loader.lua`), which is what catches an extension loading from the
checkout after its link was removed. Installed whole, that load is compared against the
checkout's own action set, measured the same way in its own interpreter
(`test/installed_loader.lua --checkout-actions`), so an extension that adds an action does
not need a test edited. `LUA_BIN` points it at a Lua 5.1 interpreter if `luajit`, `lua5.1`
or `lua` is not on your `PATH`; it also looks in the nix store, because a skipped suite
that reads as green is worse than a slow lookup.

Almost all of that runs against `test/fake_rex.lua`, which has no sandbox and is not Rex.
`test/live_check.sh` loads the collection in a real server and has `rex config check`
accept a config that uses it; it skips loudly when no server answers, so CI runs the fake
alone and a machine with Rex on it checks the whole thing:

```sh
bash test/live_check.sh     # loads the collection in the running Rex, read-only
bash test/run.sh            # the same script CI runs
```

CI runs `test/run.sh` on Linux and macOS. A suite that cannot run there skips rather than
pretends: only the launcher's live fixture needs a real server, and it says so. The rest of
that extension's suite answers the history queries itself, so the ranking is checked on
every run.

## Platform

macOS is where these were built and measured by hand, against a real Rex server. Linux
has three narrower kinds of evidence, and none of them is that end-to-end result:

- CI runs `test/run.sh` on Linux and macOS. That checks the collection against the fake
  Rex; the live check skips loudly there, since no server answers.
- One Ubuntu 24.04 job builds rex-ladybird's pinned terminal-browser package. It probes
  the Nix daemon and then builds; it never starts the browser.
- On NixOS the terminal-browser ephemeral live gate has been run: it starts Electron,
  isolates one tab from another, and leaves an agent a usable client.

What remains unmeasured is stock Ladybird on Linux. The modules read XDG directories and
find `wl-copy`, `xclip` or `xsel`, but no Ladybird pane has been driven there by hand.
`bin/ladybird-import-chrome-cookies` decrypts with the macOS Keychain, so cookie
importing is macOS-only. Windows is untested.

## License

MIT, see [`LICENSE`](LICENSE). `extensions/rex-ladybird/patch/ladybird-status-line.patch`
is a diff against [Ladybird](https://github.com/LadybirdBrowser/ladybird), which is
BSD-2-Clause: the patched files stay Ladybird's, and the patch is offered under their
terms.
