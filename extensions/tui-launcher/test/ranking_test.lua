-- Checks the launcher's ranking decisions without a server: canned answers to the
-- three history queries stand in for sqlite3, and the shared fake Rex records what
-- the module asks the client for. This proves what the Lua does with query rows.
-- Whether the SQL returns those rows is the live fixture's job (launcher_test.lua),
-- so canned data is never the authority for SQL semantics.
--
--   luajit extensions/tui-launcher/test/ranking_test.lua

local here = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."
local repo = here .. "/../../.."
package.path = repo .. "/test/?.lua;" .. package.path

local Fake = require("fake_rex")
local t = require("helper")

local fake = Fake.install()

local DAY = 86400
local NS = 1000000000
-- The module reads os.time() itself, so the fixture is written relative to now
-- and every threshold keeps days, not seconds, of margin.
local NOW = os.time()

local function at(days_ago) return (NOW - days_ago * DAY) * NS end

-- --- The canned answers --------------------------------------------------------
--
-- The eligibility query: how often a program ran, how many of those runs lasted
-- LONG_RUN_SECONDS, and when it last ran. Deliberately not in ranked order, and
-- with a pair whose scores tie, so sorting has to happen in the module.
--
-- jq's share is 1/7, not 1/8: a share that lands exactly on a hundredth formats
-- by round-half-even or round-half-up depending on the C library, so the reason
-- text would not be the same everywhere. 1/7 has no such tie.
local AGGREGATES = {
  { bin = "nvim", n = 4, long = 3, last = at(6) },        -- ties with lazygit
  { bin = "sysctl", n = 6, long = 6, last = at(220) },    -- long ago
  { bin = "ghosttool", n = 5, long = 4, last = at(1) },   -- qualifies, not installed
  { bin = "jq", n = 7, long = 1, last = at(1) },          -- one long run of seven
  { bin = "lazygit", n = 4, long = 3, last = at(5) },     -- ties with nvim
  { bin = "tput", n = 2, long = 2, last = at(1) },        -- under MIN_RUNS
  { bin = "htop", n = 6, long = 6, last = at(1) },        -- recent, fewer runs
  { bin = "make", n = 6, long = 6, last = at(0) },        -- on the never list
  { bin = "ssh", n = 8, long = 7, last = at(0) },         -- target per row
  { bin = "btop", n = 12, long = 10, last = at(2) },      -- most runs of all
}

-- The recent-count query: runs inside RECENT_DAYS.
local RECENT = {
  { bin = "htop", n = 5 },
  { bin = "ssh", n = 2 },
  { bin = "btop", n = 1 },
}

-- The usual-line query: up to five commands per program, most repeated first.
local USUAL = {
  { bin = "btop", command = "btop", n = 12, last = at(2) },
  { bin = "htop", command = "htop", n = 6, last = at(1) },
  { bin = "lazygit", command = "lazygit --all", n = 3, last = at(5) },
  { bin = "nvim", command = "nvim", n = 4, last = at(6) },
  { bin = "ssh", command = "ssh alpha", n = 5, last = at(0) },
  { bin = "ssh", command = "ssh beta", n = 2, last = at(1) },
  { bin = "ssh", command = "ssh gamma", n = 1, last = at(3) },
}

-- The markers name an answer instead of carrying it, so a test that reads the
-- wrong projection is told which one it read.
local CANNED = { AGGREGATES = AGGREGATES, RECENT = RECENT, USUAL = USUAL }

rex.json = {
  decode = function(text)
    local decoded = CANNED[text]
    if not decoded then
      error("the launcher decoded text this test does not serve: " .. tostring(text))
    end
    return decoded
  end,
}

-- --- The fake's answers --------------------------------------------------------

-- Distinguish the three projections by their SQL, not by call order: they share
-- argv[1..4]. An unrecognised projection is a failure, not an empty history.
local function history_query(argv)
  local sql = argv[#argv]
  if sql:find("group by bin having", 1, true) then return { ok = true, stdout = "AGGREGATES" } end
  if sql:find("row_number() over", 1, true) then return { ok = true, stdout = "USUAL" } end
  if sql:find("where timestamp >", 1, true) then return { ok = true, stdout = "RECENT" } end
  error("the launcher ran a history query this test does not answer: " .. sql)
end

-- The batched availability check answers from the names the module asked about,
-- so the batch itself is what gets exercised. ghosttool is on PATH nowhere.
local function available(argv)
  local asked = ((argv[3] or ""):match("for b in (.-); do") or ""):gmatch("%S+")
  local found = {}
  for name in asked do
    if name ~= "ghosttool" then found[#found + 1] = name end
  end
  return { ok = true, stdout = table.concat(found, "\n") .. "\n" }
end

local function reload()
  dofile(here .. "/../init.lua")
  return fake.actions.tui_launcher
end

-- A fresh module over a fixture-only environment: no live shell, no sqlite3 and
-- no user database.
local function fixture(database)
  fake:reset()
  fake.env.SHELL = "/bin/sh"
  fake.env.TUI_LAUNCHER_DB = database or (fake.tmp .. "/home/data/atuin.db")
  fake:on_exec("test -x /usr/bin/sqlite3", { ok = true, stdout = "" })
  fake:on_exec("test -f " .. fake.env.TUI_LAUNCHER_DB, { ok = true, stdout = "" })
  fake:on_exec("/usr/bin/sqlite3 -readonly -json", history_query)
  fake:on_exec("/bin/sh -lc PATH=", available)
  fake:on_exec("/bin/sh -c ls -1d", { ok = true, stdout = "" })   -- no Applications here
  return reload()
end

local function reason_for(rejected, bin)
  for _, entry in ipairs(rejected or {}) do
    if entry.bin == bin then return entry.reason end
  end
end

--- The index -------------------------------------------------------------------

t.section("canned history rows become a ranked index")
do
  local action = fixture()
  t.check("the module registers the action when it loads", action ~= nil,
    "the launcher defines tui_launcher at load, not from a setup call")
  local index = action.run({}, { dry = true })

  local order, position, by_id = {}, {}, {}
  for place, item in ipairs(index.items) do
    order[#order + 1] = item.id
    position[item.id] = place
    by_id[item.id] = item
  end

  t.check("the dry run reports the whole index",
    index.dry_run == true and index.count == #index.items and #index.items == 7,
    tostring(index.count) .. " of " .. tostring(#index.items))
  t.check("the order is the module's, not the query's",
    table.concat(order, ",") == "htop,btop,ssh,line:ssh beta,line:ssh gamma,lazygit,nvim",
    table.concat(order, ","))
  t.check("recent use beats a bigger total",
    position.htop < position.btop,
    "htop 5 recent + 6 runs outranks btop's 12 runs with 1 recent")
  t.check("a tie on score is broken by name",
    position.lazygit + 1 == position.nvim,
    tostring(position.lazygit) .. " then " .. tostring(position.nvim))

  -- A tool's own row: its name, its most repeated line, its runs and its age.
  t.check("a tool with no usual line is titled by name",
    by_id.htop and by_id.htop.title == "htop" and by_id.htop.subtitle == "htop",
    by_id.htop and by_id.htop.subtitle)
  t.check("run counts and ages land in the detail",
    by_id.htop and by_id.htop.detail == "6×  1d", by_id.htop and by_id.htop.detail)
  t.check("a program used today reads as today",
    by_id.ssh and by_id.ssh.detail == "8×  today", by_id.ssh and by_id.ssh.detail)
  t.check("the most repeated line becomes the usual one",
    by_id.ssh and by_id.ssh.subtitle == "usual: ssh alpha", by_id.ssh and by_id.ssh.subtitle)
  t.check("a usual line that differs from the name is shown",
    by_id.lazygit and by_id.lazygit.subtitle == "usual: lazygit --all",
    by_id.lazygit and by_id.lazygit.subtitle)
  t.check("ages are written the way the picker shows them",
    by_id.nvim and by_id.nvim.detail == "4×  6d" and by_id.btop and by_id.btop.detail == "12×  2d",
    by_id.nvim and by_id.nvim.detail)

  -- Variants: one row per named target, right after the tool, and never a repeat
  -- of the line the tool's own row already runs.
  t.check("a named target gets its own row", by_id["line:ssh beta"] ~= nil)
  t.check("the variant is titled by its argument",
    by_id["line:ssh beta"] and by_id["line:ssh beta"].title == "beta",
    by_id["line:ssh beta"] and by_id["line:ssh beta"].title)
  t.check("and subtitled as the program's usual",
    by_id["line:ssh beta"] and by_id["line:ssh beta"].subtitle == "ssh · usual",
    by_id["line:ssh beta"] and by_id["line:ssh beta"].subtitle)
  t.check("the variant counts its own runs",
    by_id["line:ssh beta"] and by_id["line:ssh beta"].detail == "2×  1d",
    by_id["line:ssh beta"] and by_id["line:ssh beta"].detail)
  t.check("a third target follows the second",
    by_id["line:ssh gamma"] and by_id["line:ssh gamma"].detail == "1×  3d"
      and position["line:ssh beta"] < position["line:ssh gamma"],
    by_id["line:ssh gamma"] and by_id["line:ssh gamma"].detail)
  t.check("the usual line is not repeated as a variant", by_id["line:ssh alpha"] == nil)
end

t.section("rows that do not qualify are rejected with a reason")
do
  local index = fixture().run({}, { dry = true })
  local rejected = index.rejected or {}
  local order = {}
  for _, entry in ipairs(rejected) do order[#order + 1] = entry.bin end
  t.check("every rejected row is named, in name order",
    table.concat(order, ",") == "ghosttool,jq,make,sysctl,tput", table.concat(order, ","))
  -- Compare the wording, not its presence: the detail names what the module
  -- said, so a changed reason fails here instead of reading as a truthy pass.
  local function says(name, bin, expected)
    local actual = reason_for(rejected, bin)
    t.check(name, actual == expected,
      "expected " .. string.format("%q", expected) .. ", got "
        .. (actual ~= nil and string.format("%q", actual) or "no rejection"))
  end
  says("a program on the never list says so", "make", "on the never list")
  says("a program under MIN_RUNS says how few runs", "tput", "only 2 run(s)")
  says("a program whose runs are too short says what share", "jq", "0.14 of runs lasted 2s")
  says("a program that is not installed says so", "ghosttool", "not installed")
  local age = reason_for(rejected, "sysctl") or ""
  local days = tonumber(age:match("^last ran (%d+) days ago$") or "")
  t.check("a tool that fell out of use is rejected with its age",
    days ~= nil and days >= 200 and days <= 260, age)
  t.check("no qualified tool is rejected by mistake",
    reason_for(rejected, "htop") == nil and reason_for(rejected, "ssh") == nil
      and #rejected == 5, #rejected)
end

t.section("one availability check, and no UI")
do
  local index = fixture().run({}, { dry = true })
  local checks, scripts = {}, {}
  for _, call in ipairs(fake:calls_of("exec")) do
    if call.argv[2] == "-lc" then
      checks[#checks + 1] = call
      scripts[#scripts + 1] = call.argv[3] or ""
    end
  end
  t.check("every candidate is resolved in one shell", #checks == 1, #checks)
  local asked = {}
  for name in ((scripts[1] or ""):match("for b in (.-); do") or ""):gmatch("%S+") do
    asked[#asked + 1] = name
  end
  table.sort(asked)
  t.check("the one batch names every qualifying program",
    table.concat(asked, " ") == "btop ghosttool htop lazygit nvim ssh", table.concat(asked, " "))
  -- The three history queries, named by the SQL each one carries. Counting them
  -- is the point: a check that only inspects the calls it finds passes when the
  -- module made none.
  local queries, observed, seen, read_only = {}, {}, {}, true
  for _, call in ipairs(fake:calls_of("exec")) do
    if call.argv[1] == "/usr/bin/sqlite3" then
      queries[#queries + 1] = call
      if call.argv[2] ~= "-readonly" or call.argv[4] ~= fake.env.TUI_LAUNCHER_DB then
        read_only = false
      end
      local sql = call.argv[#call.argv] or ""
      local projection = "unrecognised"
      if sql:find("group by bin having", 1, true) then projection = "AGGREGATES"
      elseif sql:find("row_number() over", 1, true) then projection = "USUAL"
      elseif sql:find("where timestamp >", 1, true) then projection = "RECENT"
      end
      seen[projection] = (seen[projection] or 0) + 1
      observed[#observed + 1] = projection
    end
  end
  t.check("the three history queries run once each, read-only, on the fixture database",
    #queries == 3 and read_only and not seen.unrecognised
      and seen.AGGREGATES == 1 and seen.USUAL == 1 and seen.RECENT == 1,
    #queries .. " sqlite3 call(s): "
      .. (#observed > 0 and table.concat(observed, ", ") or "none")
      .. (read_only and "" or ", not read-only on " .. fake.env.TUI_LAUNCHER_DB))
  t.check("the fixture database is the one probed", (function()
    for _, call in ipairs(fake:calls_of("exec")) do
      if call.argv[1] == "test" and call.argv[2] == "-f" then
        return call.argv[3] == fake.env.TUI_LAUNCHER_DB
      end
    end
    return false
  end)())
  t.check("a dry run opens no picker", #fake:calls_of("pick") == 0 and #fake:calls_of("input") == 0)
  t.check("a dry run creates no pane", #fake:calls_of("split") == 0 and #fake:calls_of("layout") == 0)
  t.check("a dry run types nothing and opens nothing", (function()
    for _, call in ipairs(fake:calls_of("block")) do
      if call.method == "write" then return false end
    end
    for _, call in ipairs(fake:calls_of("exec")) do
      if call.argv[1] == "/usr/bin/open" then return false end
    end
    return true
  end)())
  t.check("the index says it was a dry run", index.dry_run == true and index.count == 7, index.count)
end

t.section("no history database is an error that names the path")
do
  local missing = fake.tmp .. "/home/data/missing.db"
  fake:reset()
  fake.env.TUI_LAUNCHER_DB = missing
  fake:on_exec("test -x /usr/bin/sqlite3", { ok = true, stdout = "" })
  local err = t.error_of(reload().run, {}, { dry = true })
  t.check("the error names the database it could not read",
    err ~= nil and err:find("no history database at " .. missing, 1, true) ~= nil, err)
end

t.done()
