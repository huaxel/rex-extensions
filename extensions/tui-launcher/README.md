# tui-launcher

One key, a list of the tools you actually run, launched in the focused pane's
folder. The index comes from shell history (atuin), so it is made of the programs
you run, not of a list someone maintains.

```lua
require("rex-extensions").setup{}          -- or require("tui-launcher")
rex.bind("ctrl+b>a", "tui_launcher")
```

Needs `atuin` (for its `history.db`) and `sqlite3`. The action is also in the
command palette under "Launch", and it can be driven without a picker:

```sh
rex do tui_launcher pick=btop          # run a tool by name
rex do tui_launcher command=lazygit    # run any line
rex do tui_launcher dry=true --json    # print the index instead of asking
```

## What it offers

- **Tools you use**, one row each, with run count and age.
- **A row per target** for tools whose argument names one: `ssh alpha` and
  `ssh beta` are different things.
- **The focused pane's folder**, read from the terminal's `process` and `pwd`
  methods, so the tool opens where you were working. A shell tab is opened and the
  command typed at its prompt, so quitting the tool leaves a shell there.
- **Sessions, applications and Rex actions** in the same list, so it doubles as a
  launcher for everything else. Typed text is routed by shape: a URL goes to
  `ladybird_open` when that action exists, a folder opens a tab there, anything
  else is run as a command.

What counts as a TUI is in the file: at least `MIN_RUNS` runs, used within
`MAX_AGE_DAYS`, and mostly staying longer than `LONG_RUN_SECONDS`, which is what
separates `btop` from `ls`. A blocklist keeps the long runners that are still not
tools to launch out of the list.

| variable | meaning |
| --- | --- |
| `TUI_LAUNCHER_DB` | the atuin history database to read (default: the XDG one) |
| `TUI_LAUNCHER_DRY` | print the index instead of opening the picker |

## Tests

```sh
bash extensions/tui-launcher/test/run.sh              # the ranking suite, then the live one
bash extensions/tui-launcher/test/run.sh --offline    # the ranking suite alone, no live probe
```

Two suites, because they can check different things.

`test/ranking_test.lua` answers the three history queries from canned rows and
installs a fake `rex`, so it runs anywhere and never skips. It covers what the Lua
decides: which programs qualify and why the rest do not (`on the never list`,
`only 2 run(s)`, `0.14 of runs lasted 2s`, `last ran 220 days ago`, `not installed`),
the `recent * 3 + runs` order with ties broken by name, the subtitle and run count
each row shows, one batched availability check, each of the three history queries
issued once and read-only, and one row per named target for
`ssh` without repeating the usual line. It cannot tell you whether the SQL returns
those rows, or whether a real `sqlite3` accepts the query at all: canned data is not the
authority for SQL semantics.

`test/launcher_test.lua` is that authority. It builds a fixture history shaped like
real use — a TUI that sits for minutes, a one-shot that returns at once, a build that
is long but never a tool — with a real `sqlite3`, and reads the live server's
sessions, the client's own actions and the macOS Applications folders. So it needs a
running Rex on macOS: it skips loudly when there is no server, and CI has none.
`--offline` is for deterministic repo-local runs, and skips that half explicitly
rather than probing for a server.
