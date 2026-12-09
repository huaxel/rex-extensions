# resume-doctor

Which panes come back after a server restart, which will not, and why.

Rex restores every session, tab and pane by itself. Whether the *program* in a pane
comes back is decided by two things you cannot see until after the restart: the
program reported how to start it again (OSC 7577, or a `detect` rule), and a trust
rule in `init.lua` accepts that report. If either is missing, the pane comes back as
a bare shell, and the only trace is a line in `rex server logs`.

This reads the records a restart would use (the terminal's `program_resume_records`
method) and what each pane runs (`process`), and reports every pane in every
session:

| mark | status | after a restart |
| --- | --- | --- |
| ✓ | `resumes` | the program comes back in the same session |
| · | `shell` | only a shell was running; it comes back as that shell, same folder |
| ✗ | `blocked` | the program reported, and no rule trusts it: comes back as a shell |
| ✗ | `unreported` | a program runs and never reported: comes back as a shell |
| ? | `unknown` | the terminal did not answer |

```lua
require("rex-extensions").setup{}          -- or require("resume-doctor").setup{}
rex.bind("ctrl+b>R", "resume_doctor")
```

In the palette, "Resume doctor: which panes survive a restart…" lists the panes worst
first. Picking a lost one opens its fix in an input field so you can copy it; nothing
is written to your config or typed into a terminal. Trust rules decide what Rex runs
by itself after a restart, so adding one is your call.

For scripts and CI, the same report without a picker:

```sh
rex do resume_doctor quiet=true --json | jq '.counts, .fixes[]'
rex do resume_doctor quiet=true scope=session --json   # only this session
```

| option | default | meaning |
| --- | --- | --- |
| `scope` | `"all"` | `"all"` checks every session (a restart affects all of them), `"session"` only the one it runs from |

## The fixes it writes, and the ones it does not

- **`no_rule`** gets a rule for exactly the command the program reported. Every word
  is literal except a UUID, which becomes `rex.match.uuid`: that is the part that
  changes per session, and the only part safe to widen. The rule is named
  `<program>_local`, so it sits beside a built-in rule of the same name instead of
  replacing it. Twenty panes needing one rule produce one line.
- **One rule name, one rule.** Because the name comes from the program, two commands
  from the same program that differ in their words ask for two different lines under
  one name, and only the last one written would stay. When the report sees that
  conflict it offers neither line: those panes get advice naming the rule instead, and
  you decide which commands it should trust. Only lines this report generates are
  compared — a rule you wrote by hand, or a pane outside the report's scope, is not.
- **`dir_not_allowed`** gets the folder to add to that rule's `dir`.
- **`wrapped`, flag reasons, `config_incomplete`** get advice, not a line: whether a
  flag should come back, or whether to drop a sandbox, is a decision.
- **`unreported`** gets a `detect` hint for the bare program name, and says so:
  `process` reports a program's name, not its full command line, so the doctor
  will not guess arguments. A detect rule makes Rex re-run a command without asking;
  write out what you mean.

The example that motivated it: Pi launched with a non-default agent directory reports
`pi --agent-dir … --session-dir … --session <uuid>`, and the built-in rule only
trusts `pi --session <uuid>`. Every Pi pane came back as a shell. The doctor reports
it as one `no_rule` fix:

```lua
rex.set("resume.trust.pi_local", {
  command = { "pi", "--agent-dir", "/Users/you/dotfiles/pi/agent", "--session-dir", "/Users/you/dotfiles/pi/agent/sessions", "--session", rex.match.uuid },
})
```

## What it cannot do

- Change what resumes: there is no API to add a record or a rule at run time.
- Restore scrollback: Rex does not save it yet, and neither does this.
- Hide secrets: a generated rule repeats the reported command word for word, flags
  included, and so does the JSON. If a token was passed as a flag it is in the fix;
  treat the report like the snapshot it describes. The picker rows show only the
  program and folder.

## Tests

```sh
bash extensions/resume-doctor/test/run.sh
```
