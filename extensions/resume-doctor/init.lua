-- Resume doctor: which panes come back after a server restart, and why the
-- others will not.
--
--   require("resume-doctor").setup{}
--   rex.bind("ctrl+b>R", "resume_doctor")
--   rex do resume_doctor --json        -- the same report, for a script
--
-- Rex restores every session, tab and pane on its own. Whether the *program* in
-- a pane comes back depends on two things nobody sees until after a restart:
-- that the program reported a resume command (OSC 7577, or a `detect` rule), and
-- that a trust rule in init.lua accepts it. When either is missing the pane
-- comes back as a bare shell, and the only trace is a line in the server log.
--
-- This reads the same records a restart would use (the terminal's
-- program_resume_records method) and the program each pane runs (`process`), and
-- says for every pane: comes back, comes back as a shell, or is lost, with the
-- reason Rex gives and -- where one can be written safely -- the `rex.set` line
-- that would fix it.
--
-- It cannot change what resumes. Trust rules live in init.lua, which only the
-- person who owns it should edit; the fix is text to paste, not an action.

local TERMINAL_CREATOR = "com.superlogical.terminal"

-- The shells Rex restarts a pane in. A pane whose foreground is one of these is
-- not losing anything: it comes back as the same shell in the same folder.
local SHELLS = {
  bash = true, zsh = true, fish = true, nu = true, sh = true, ash = true, dash = true,
  ksh = true, mksh = true, oksh = true, pdksh = true, yash = true, login = true,
  pwsh = true, ["pwsh.exe"] = true, ["powershell.exe"] = true, ["cmd.exe"] = true,
}

-- What each untrusted_reason means, from the Resume Rules documentation, phrased
-- as what to do about it. Reasons Rex adds later fall back to the raw word.
local REASONS = {
  no_rule = "no trust rule names this command",
  dir_not_allowed = "the rule does not allow this folder",
  flag_not_listed = "started with a flag the rule does not list",
  flag_value = "a flag's value does not fit the rule",
  word_excepted = "started with a subcommand the rule excludes",
  extra_argument = "the command line has an argument the rule does not name",
  flags_differ = "the command has more than a rule without flags allows",
  program_differs = "the process is not the program the command starts",
  program_not_found = "the program is not on the PATH it was started with",
  program_in_dir = "the only program on PATH is inside the folder it runs in",
  wrapped = "it runs under a program that is not a shell, such as a sandbox",
  launch_unreadable = "Rex could not read how the program was started",
  config_incomplete = "init.lua stops with an error, so no rule trusts anything",
}

local M = {
  options = {
    -- "all" checks every session on the server, since a restart affects them
    -- all; "session" checks only the one the action was run from.
    scope = "all",
  },
}

local function raise(message)
  error(message, 0)
end

local function basename(path)
  return (tostring(path or ""):match("([^/\\]+)$")) or ""
end

local function is_uuid(word)
  return type(word) == "string"
    and word:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

-- A rule name may not hold a dot (it would address a member), so anything but
-- letters, digits, `_` and `-` becomes `_`. The suffix keeps a generated rule
-- from replacing the built-in rule of the same name, which a full `rex.set`
-- would do: the built-in `pi` rule must survive a `pi_local` beside it.
function M.rule_name(program)
  local name = basename(program):gsub("[^%w_-]", "_")
  if name == "" then name = "program" end
  return name .. "_local"
end

-- A trust rule for exactly the command a program reported, and the name it sets.
-- Every word is kept literally except a UUID, which becomes rex.match.uuid: that
-- is the part that changes from one session to the next, and the only part safe
-- to widen. A path stays a literal path, so the rule trusts that one agent
-- directory, not any. The name travels with the text so the report can tell when
-- two generated lines would fight over it, instead of re-reading the Lua.
function M.rule_for(command)
  if type(command) ~= "table" or #command == 0 then return nil end
  local words = {}
  for index, word in ipairs(command) do
    if is_uuid(word) then
      words[index] = "rex.match.uuid"
    else
      -- The first word must be a name or an absolute path; a reported command
      -- is already one of the two.
      words[index] = string.format("%q", tostring(word))
    end
  end
  local name = M.rule_name(command[1])
  return string.format('rex.set("resume.trust.%s", {\n  command = { %s },\n})',
    name, table.concat(words, ", ")), name
end

-- The line that fixes a record, a sentence saying why there is none, and the
-- rule name a generated line sets (nil when there is no line). Only reasons whose
-- fix follows from the record alone get a line; the others need a person to
-- decide (a dropped flag, a sandbox) and get advice instead.
function M.fix_for(record)
  local reason = record.untrusted_reason
  if reason == "no_rule" then
    local line, name = M.rule_for(record.reported_command or record.command)
    if line then return line, nil, name end
    return nil, "the record has no command to build a rule from"
  elseif reason == "dir_not_allowed" and record.rule and record.cwd then
    return string.format('rex.set("resume.trust.%s.dir", { %q })  -- add to any folders the rule already lists',
      record.rule, record.cwd)
  elseif reason == "config_incomplete" then
    return nil, "run `rex config check` and fix the error it reports; nothing resumes until init.lua loads in full"
  elseif reason == "wrapped" then
    return nil, "start the program directly from the shell; Rex will not resume it without its wrapper"
  elseif reason == "flag_not_listed" or reason == "flag_value" or reason == "flags_differ" then
    return nil, string.format('decide per flag: rex.set("resume.trust.%s.flags.<flag>", "keep" or "drop")',
      tostring(record.rule or M.rule_name(record.program)))
  end
  return nil, "see `rex block call -b <pane> program_resume_records` and the Resume Rules docs"
end

local function chosen_record(records)
  if type(records) ~= "table" then return nil end
  for _, record in ipairs(records) do
    if record.chosen then return record end
  end
  return nil
end

-- Every terminal block, with the label of the session it is in. Blocks are read
-- from session.view, which lists them per window and layer; a block that closed
-- since is simply not there.
function M.terminals(session_id)
  local sessions = {}
  if session_id then
    sessions[1] = { session_id = session_id }
  else
    local listing, err = rex.call("session.list")
    if listing == nil then raise("could not list sessions: " .. tostring(err)) end
    sessions = listing.sessions or {}
  end

  local out = {}
  for _, session in ipairs(sessions) do
    local view = rex.call("session.view", { session_id = session.session_id }) or {}
    for _, window in ipairs(view.windows or {}) do
      for _, layer in ipairs(window.layers or {}) do
        for _, block in ipairs(layer.blocks or {}) do
          if block.creator_name == TERMINAL_CREATOR then
            out[#out + 1] = {
              block_id = block.block_id,
              label = block.label,
              session_id = session.session_id,
              session_label = session.label,
            }
          end
        end
      end
    end
  end
  return out
end

-- What a restart would do with one pane:
--   resumes   a trusted record: the program comes back, in its session
--   shell     nothing but a shell runs: it comes back as that shell
--   blocked   the program reported, and no rule trusts it: it comes back as a shell
--   unreported a program runs and never reported: it comes back as a shell
--   unknown   the terminal would not say
-- Returns that pane and the rule name its fix would set, when it has a fix.
function M.diagnose(terminal)
  local result = {
    block_id = terminal.block_id,
    session_id = terminal.session_id,
    session = terminal.session_label,
    label = terminal.label,
  }
  local fix_name
  local records, err = rex.block.call(TERMINAL_CREATOR, "program_resume_records",
    { block_id = terminal.block_id })
  local process = rex.block.call(TERMINAL_CREATOR, "process", { block_id = terminal.block_id }) or {}
  local foreground = process.foreground or {}
  result.cwd = foreground.cwd
  result.program = foreground.argv0 and basename(foreground.argv0) or foreground.name

  if records == nil then
    result.status, result.detail = "unknown", tostring(err or "the terminal did not answer")
    return result
  end

  local record = chosen_record(records.records)
  if record ~= nil then
    result.program = record.program or result.program
    result.cwd = record.cwd or result.cwd
    result.rule = record.rule
    if record.trusted then
      result.status = "resumes"
      result.detail = "resumes with rule " .. tostring(record.rule)
    else
      result.status = "blocked"
      result.reason = record.untrusted_reason
      result.detail = REASONS[record.untrusted_reason] or tostring(record.untrusted_reason)
      result.fix, result.advice, fix_name = M.fix_for(record)
    end
    return result, fix_name
  end

  local name = basename(foreground.name or foreground.argv0 or "")
  local argv0 = basename(foreground.argv0 or "")
  if name == "" or SHELLS[name] or SHELLS[argv0] or SHELLS[(argv0:gsub("^%-", ""))] then
    result.status, result.detail = "shell", "comes back as a shell in the same folder"
  else
    result.status = "unreported"
    result.detail = (argv0 ~= "" and argv0 or name) .. " never reported a resume command"
    -- Only the program name is known here (process reports argv0, not the full
    -- command line), so the hint is a detect rule for the bare command and says
    -- so, rather than guessing arguments.
    result.advice = string.format(
      'a detect rule can bring it back, e.g. rex.set("resume.trust.%s", { command = { %q }, detect = true }) -- matches only `%s` with no arguments; list flags and words to allow more',
      M.rule_name(argv0 ~= "" and argv0 or name), argv0 ~= "" and argv0 or name, argv0 ~= "" and argv0 or name)
  end
  return result
end

local ORDER = { blocked = 1, unreported = 2, unknown = 3, resumes = 4, shell = 5 }

function M.report(ctx, scope)
  scope = scope or M.options.scope
  if scope ~= "all" and scope ~= "session" then
    raise("scope must be all or session, not " .. tostring(scope))
  end
  local session_id = nil
  if scope == "session" then
    session_id = ctx and ctx.session_id
    if session_id == nil then raise("scope=session needs to run from a session") end
  end

  local panes, counts, names, destinations = {}, {}, {}, {}
  for _, terminal in ipairs(M.terminals(session_id)) do
    local pane, fix_name = M.diagnose(terminal)
    panes[#panes + 1] = pane
    names[#panes] = fix_name
    counts[pane.status] = (counts[pane.status] or 0) + 1
    -- A rule name holds one rule: the last `rex.set` of a name replaces the
    -- ones before it. Remember the first generated line per name, and note when
    -- another pane needs a different one, so neither is offered for pasting.
    if pane.fix ~= nil and fix_name ~= nil then
      local entry = destinations[fix_name]
      if entry == nil then
        destinations[fix_name] = { text = pane.fix }
      elseif entry.text ~= pane.fix then
        entry.clash = true
      end
    end
  end

  local fixes, seen = {}, {}
  for index, pane in ipairs(panes) do
    local name = names[index]
    if name ~= nil and destinations[name].clash then
      pane.fix = nil
      pane.advice = string.format(
        "no line is offered: another pane needs a different rule under the same name (resume.trust.%s), and only the last rule written for a name stays; review which commands the %s rule should trust, then write one rule that covers them",
        name, name)
    end
    -- Twenty agents in twenty worktrees need one rule, not twenty copies of it.
    if pane.fix and not seen[pane.fix] then
      seen[pane.fix] = true
      fixes[#fixes + 1] = pane.fix
    end
  end
  table.sort(panes, function(a, b)
    local oa, ob = ORDER[a.status] or 9, ORDER[b.status] or 9
    if oa ~= ob then return oa < ob end
    return tostring(a.block_id) < tostring(b.block_id)
  end)
  return { panes = panes, counts = counts, fixes = fixes }
end

local MARKS = { resumes = "✓", shell = "·", blocked = "✗", unreported = "✗", unknown = "?" }

local function summary(counts)
  local lost = (counts.blocked or 0) + (counts.unreported or 0)
  return string.format("%d resume, %d lost, %d shells", counts.resumes or 0, lost, counts.shell or 0)
end

-- The palette form: one row per pane, worst first. Picking a lost pane offers
-- its fix in an input field, which is the one place the app lets a person
-- select and copy text; nothing is written anywhere.
function M.run(ctx, args)
  local report = M.report(ctx, args and args.scope)
  if args and args.quiet then return report end

  local items = {}
  for _, pane in ipairs(report.panes) do
    local where = pane.cwd and basename(pane.cwd) or ""
    items[#items + 1] = {
      id = pane.block_id,
      title = string.format("%s %s%s", MARKS[pane.status] or "?", pane.program or pane.label or "pane",
        where ~= "" and (" · " .. where) or ""),
      subtitle = pane.detail,
      detail = pane.session or pane.status,
      icon = "terminal",
    }
  end
  if #items == 0 then return report end

  local choice, why = rex.ui.pick{
    title = "Resume doctor: " .. summary(report.counts),
    placeholder = "Pick a pane to see how to make it resume",
    items = items,
  }
  if choice == nil then
    -- Cancelled, or no app to draw the picker ("unsupported", "no_client"):
    -- either way the report is the answer, and `rex do` prints it.
    report.picker = why
    return report
  end

  for _, pane in ipairs(report.panes) do
    if pane.block_id == choice then
      local text = pane.fix or pane.advice
      if text then
        rex.ui.input{
          title = pane.fix and "Add to init.lua, then run rex config reload" or "Why it will not resume",
          value = text,
          confirm = "Done",
        }
      end
      report.picked = pane
      break
    end
  end
  return report
end

function M.setup(opts)
  for name, value in pairs(opts or {}) do
    if M.options[name] == nil then raise("unknown resume-doctor option: " .. tostring(name)) end
    M.options[name] = value
  end
  if M.options.scope ~= "all" and M.options.scope ~= "session" then
    raise("resume-doctor scope must be all or session, not " .. tostring(M.options.scope))
  end

  rex.action{
    name = "resume_doctor",
    title = "Resume doctor: which panes survive a restart…",
    description = "List every pane with whether its program comes back after a server restart, why not, and the trust rule that would fix it.",
    category = "Session",
    keywords = "resume restore restart reboot trust rule session doctor osc 7577",
    args = { scope = "string?", quiet = "boolean?" },
    run = function(ctx, args) return M.run(ctx, args) end,
  }
  return M
end

return M
