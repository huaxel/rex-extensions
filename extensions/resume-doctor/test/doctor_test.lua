-- Checks the resume doctor without a server: how each pane is classified from
-- its resume records and foreground process, which fixes are generated (and
-- which deliberately are not), and that twenty panes needing one rule get one.
--
--   luajit extensions/resume-doctor/test/doctor_test.lua

local here = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."
local repo = here .. "/../../.."
package.path = repo .. "/test/?.lua;" .. package.path

local Fake = require("fake_rex")
local t = require("helper")
t.extension_dir = here .. "/.."

local fake = Fake.install()
local UUID = "01a25674-60dd-7325-b5ce-af4f33d495bc"
local PI = { "pi", "--agent-dir", "/home/u/dotfiles/pi/agent", "--session", UUID }

local function fresh(opts)
  fake:reset()
  return t.load_module(opts)
end

-- A terminal block running `argv0`, with the resume record it would report.
local function pane(session, id, argv0, record, cwd)
  fake:add_block(session, id, "shell")
  fake.process[id] = { foreground = { name = argv0, argv0 = argv0, cwd = cwd or "/home/u/app" } }
  fake:on_block("program_resume_records", id, { records = record and { record } or {} })
end

local function by_id(report, id)
  for _, p in ipairs(report.panes) do
    if p.block_id == id then return p end
  end
end

--- Registering ----------------------------------------------------------------

t.section("setup registers one action and reads nothing")
do
  fresh()
  local action = fake.actions.resume_doctor
  t.check("the action exists", action ~= nil)
  t.check("it takes scope and quiet", action and action.args.scope == "string?" and action.args.quiet == "boolean?")
  t.check("setup calls no block method", #fake:calls_of("block") == 0, #fake:calls_of("block"))
  local err = t.error_of(fresh, { colour = "red" })
  t.check("an unknown option is refused by name", err and err:find("unknown resume%-doctor option: colour"), err)
  err = t.error_of(fresh, { scope = "everything" })
  t.check("a scope it does not have is refused at load", err and err:find("all or session", 1, true), err)
end

--- Classifying ----------------------------------------------------------------

t.section("each pane gets the outcome a restart would give it")
do
  local M = fresh()
  local s = fake:add_session()
  s.label = "work"
  pane(s, "block:ok", "claude", { chosen = true, trusted = true, rule = "claude", program = "claude",
    command = { "claude", "--resume", UUID } })
  pane(s, "block:pi", "pi", { chosen = true, untrusted_reason = "no_rule", program = "pi", command = PI })
  pane(s, "block:sh", "nu", nil)
  pane(s, "block:login", "-zsh", nil)
  pane(s, "block:htop", "htop", nil)
  fake:add_block(s, "block:gone", "shell")   -- answers nothing: closed mid-read

  local report = M.report({}, "all")
  t.check("a trusted record resumes", by_id(report, "block:ok").status == "resumes")
  t.check("an untrusted record is blocked", by_id(report, "block:pi").status == "blocked")
  t.check("the reason is Rex's word", by_id(report, "block:pi").reason == "no_rule")
  t.check("a bare shell comes back as a shell", by_id(report, "block:sh").status == "shell")
  t.check("a login shell's leading dash is still a shell", by_id(report, "block:login").status == "shell",
    by_id(report, "block:login").status)
  t.check("a program that never reported is lost", by_id(report, "block:htop").status == "unreported")
  t.check("a terminal that does not answer is unknown, not fine", by_id(report, "block:gone").status == "unknown")
  t.check("the session label travels with the pane", by_id(report, "block:pi").session == "work")
  t.check("the worst panes come first", report.panes[1].status == "blocked", report.panes[1].status)
  t.check("counts add up", report.counts.blocked == 1 and report.counts.resumes == 1
    and report.counts.shell == 2 and report.counts.unreported == 1 and report.counts.unknown == 1)
end

t.section("only terminal blocks are asked")
do
  local M = fresh()
  local s = fake:add_session()
  fake:add_block(s, "block:tunnel", "dial", "com.superlogical.tunnel")
  local report = M.report({}, "all")
  t.check("a tunnel block is not a pane to resume", #report.panes == 0, #report.panes)
end

t.section("scope=session reads one session")
do
  local M = fresh()
  local a, b = fake:add_session(), fake:add_session()
  pane(a, "block:a", "nu")
  pane(b, "block:b", "nu")
  local report = M.report({ session_id = a.session_id }, "session")
  t.check("only the caller's session", #report.panes == 1 and report.panes[1].block_id == "block:a")
  local err = t.error_of(M.report, {}, "session")
  t.check("scope=session without a session is refused", err and err:find("needs to run from a session", 1, true), err)
end

--- Fixes ----------------------------------------------------------------------

t.section("no_rule gets a rule for exactly the reported command")
do
  local M = fresh()
  local rule = M.rule_for(PI)
  t.check("named <program>_local, so the built-in rule survives", rule:find('resume.trust.pi_local', 1, true), rule)
  t.check("the UUID becomes rex.match.uuid", rule:find("rex.match.uuid", 1, true) and not rule:find(UUID, 1, true), rule)
  t.check("paths stay literal", rule:find('"/home/u/dotfiles/pi/agent"', 1, true), rule)
  t.check("words are quoted Lua strings", M.rule_for({ 'we"ird' }):find('"we\\"ird"', 1, true))
  t.check("a dotted program name cannot address a member", M.rule_name("/opt/x/my.tool") == "my_tool_local",
    M.rule_name("/opt/x/my.tool"))
  t.check("no command, no rule", M.rule_for({}) == nil)
end

t.section("twenty panes that need one rule get one fix")
do
  local M = fresh()
  local s = fake:add_session()
  for i = 1, 20 do
    local cmd = { "pi", "--agent-dir", "/home/u/dotfiles/pi/agent", "--session",
      string.format("01a25674-60dd-7325-b5ce-%012d", i) }
    pane(s, "block:" .. i, "pi", { chosen = true, untrusted_reason = "no_rule", program = "pi", command = cmd })
  end
  local report = M.report({}, "all")
  t.check("one fix", #report.fixes == 1, #report.fixes)
end

t.section("two commands that need one rule name are both refused a line")
do
  -- A generated rule is named for the program, so two commands from the same
  -- program with different words ask for two different lines under one name.
  -- Only the last rex.set of a name stays, so neither line is safe to paste.
  local function setup(order)
    local M = fresh()
    local s = fake:add_session()
    local commands = {
      a = { "pi", "--agent-dir", "/home/u/a", "--session", UUID },
      b = { "pi", "--agent-dir", "/home/u/b", "--session", UUID },
    }
    for _, id in ipairs(order) do
      pane(s, "block:" .. id, "pi", { chosen = true, untrusted_reason = "no_rule", program = "pi",
        command = commands[id] })
    end
    -- A third program with its own name is not part of the clash.
    pane(s, "block:claude", "claude", { chosen = true, untrusted_reason = "no_rule", program = "claude",
      command = { "claude", "--resume", UUID } })
    return M.report({}, "all")
  end

  for _, order in ipairs({ { "a", "b" }, { "b", "a" } }) do
    local label = table.concat(order, ",")
    local report = setup(order)
    local a, b = by_id(report, "block:a"), by_id(report, "block:b")
    t.check("both are still blocked (" .. label .. ")",
      a.status == "blocked" and b.status == "blocked", a.status .. "/" .. b.status)
    t.check("the reason is still Rex's word (" .. label .. ")",
      a.reason == "no_rule" and b.reason == "no_rule", tostring(a.reason))
    t.check("neither offers a line to paste (" .. label .. ")",
      a.fix == nil and b.fix == nil, tostring(a.fix))
    t.check("each names the rule that clashes (" .. label .. ")",
      a.advice and a.advice:find("pi_local", 1, true) and b.advice and b.advice:find("pi_local", 1, true),
      tostring(a.advice))
    t.check("the advice is not itself a rule to paste (" .. label .. ")",
      a.advice and not a.advice:find("rex.set(", 1, true), tostring(a.advice))
    t.check("the independent program keeps its line (" .. label .. ")",
      by_id(report, "block:claude").fix ~= nil, tostring(by_id(report, "block:claude").fix))
    t.check("only that one line is left (" .. label .. ")",
      #report.fixes == 1 and report.fixes[1]:find("claude_local", 1, true), #report.fixes)
    t.check("counts still add up (" .. label .. ")",
      report.counts.blocked == 3 and report.counts.resumes == nil, report.counts.blocked)
  end
end

t.section("two basenames that normalize to one rule name clash as well")
do
  local M = fresh()
  local s = fake:add_session()
  t.check("different basenames, one rule name",
    M.rule_name("my.tool") == "my_tool_local" and M.rule_name("my_tool") == "my_tool_local",
    M.rule_name("my.tool") .. "/" .. M.rule_name("my_tool"))
  pane(s, "block:dot", "my.tool", { chosen = true, untrusted_reason = "no_rule", program = "my.tool",
    command = { "my.tool", "--one" } })
  pane(s, "block:plain", "my_tool", { chosen = true, untrusted_reason = "no_rule", program = "my_tool",
    command = { "my_tool", "--two" } })
  local report = M.report({}, "all")
  t.check("both are blocked", by_id(report, "block:dot").status == "blocked"
    and by_id(report, "block:plain").status == "blocked")
  t.check("neither offers a line", by_id(report, "block:dot").fix == nil
    and by_id(report, "block:plain").fix == nil)
  t.check("both name the normalized rule",
    by_id(report, "block:dot").advice and by_id(report, "block:dot").advice:find("my_tool_local", 1, true)
      and by_id(report, "block:plain").advice and by_id(report, "block:plain").advice:find("my_tool_local", 1, true),
    tostring(by_id(report, "block:dot").advice))
  t.check("no fix survives the clash", #report.fixes == 0, #report.fixes)
end

t.section("reasons that need a person get advice, not a line")
do
  local M = fresh()
  for _, reason in ipairs({ "wrapped", "config_incomplete", "flag_not_listed", "program_differs" }) do
    local fix, advice = M.fix_for({ untrusted_reason = reason, program = "x", rule = "x", command = { "x" } })
    t.check(reason .. " has no generated line", fix == nil, fix)
    t.check(reason .. " says what to do", type(advice) == "string" and #advice > 0, advice)
  end
  local fix = M.fix_for({ untrusted_reason = "dir_not_allowed", rule = "claude", cwd = "/srv/app" })
  t.check("dir_not_allowed adds the folder to that rule", fix and fix:find('resume.trust.claude.dir', 1, true)
    and fix:find('"/srv/app"', 1, true), fix)
end

t.section("an unreported program gets a detect hint that admits its limits")
do
  local M = fresh()
  local s = fake:add_session()
  pane(s, "block:h", "htop")
  local p = M.report({}, "all").panes[1]
  t.check("no fix line", p.fix == nil)
  t.check("the hint is a detect rule", p.advice and p.advice:find("detect = true", 1, true), p.advice)
  t.check("it says it matches no arguments", p.advice and p.advice:find("no arguments", 1, true), p.advice)
end

--- The action -----------------------------------------------------------------

t.section("the palette shows the report and offers the picked pane's fix")
do
  local M = fresh()
  local s = fake:add_session()
  pane(s, "block:pi", "pi", { chosen = true, untrusted_reason = "no_rule", program = "pi", command = PI })
  fake.pick_answers = { { value = "block:pi" } }
  local report = M.run({}, {})
  local pick = fake:last_call("pick")
  t.check("one picker", pick ~= nil)
  t.check("the title counts what is lost", pick and pick.spec.title:find("1 lost", 1, true), pick and pick.spec.title)
  local input = fake:last_call("input")
  t.check("the fix is offered to copy", input and input.spec.value == report.panes[1].fix, input and input.spec.value)
  t.check("the picked pane is in the result", report.picked and report.picked.block_id == "block:pi")
  t.check("nothing is written to a terminal", #(function()
    local w = {}
    for _, c in ipairs(fake:calls_of("block")) do if c.method == "write" then w[#w + 1] = c end end
    return w
  end)() == 0)
end

t.section("a clashing pane is picked and gets advice, not a rule")
do
  local M = fresh()
  local s = fake:add_session()
  pane(s, "block:a", "pi", { chosen = true, untrusted_reason = "no_rule", program = "pi",
    command = { "pi", "--agent-dir", "/home/u/a", "--session", UUID } })
  pane(s, "block:b", "pi", { chosen = true, untrusted_reason = "no_rule", program = "pi",
    command = { "pi", "--agent-dir", "/home/u/b", "--session", UUID } })
  fake.pick_answers = { { value = "block:a" } }
  local report = M.run({}, {})
  local input = fake:last_call("input")
  t.check("an input still opens", input ~= nil)
  t.check("it holds the advice, not the cleared line",
    input and input.spec.value == by_id(report, "block:a").advice
      and by_id(report, "block:a").fix == nil, input and input.spec.value)
  t.check("it is titled as a reason, not a line to add",
    input and input.spec.title == "Why it will not resume", input and input.spec.title)
  t.check("nothing pasteable is in it", input and not input.spec.value:find("rex.set(", 1, true),
    input and input.spec.value)
end

t.section("quiet=true is the report alone, for rex do --json")
do
  local M = fresh()
  local s = fake:add_session()
  pane(s, "block:sh", "nu")
  local report = M.run({}, { quiet = true })
  t.check("no picker", fake:last_call("pick") == nil)
  t.check("the report is returned", report.counts.shell == 1)
end

t.section("a cancelled or impossible picker still returns the report")
do
  local M = fresh()
  local s = fake:add_session()
  pane(s, "block:sh", "nu")
  fake.pick_answers = { { value = nil, reason = "no_client" } }
  local report = M.run({}, {})
  t.check("the reason is kept", report.picker == "no_client", report.picker)
  t.check("no input opened", fake:last_call("input") == nil)
end

t.done()
