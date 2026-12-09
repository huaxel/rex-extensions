-- Exercises the parts of init.lua that can be checked without a browser: the
-- command channel, the tab registry, port allocation and the pickers.
--
--   luajit extensions/rex-ladybird/test/module_test.lua

local here = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."
local repo = here .. "/../../.."
package.path = repo .. "/test/?.lua;" .. package.path

local Fake = require("fake_rex")
local t = require("helper")
t.extension_dir = here .. "/.."

local fake = Fake.install()
local terminal = "com.superlogical.terminal"

local function state_dir() return fake.env.XDG_STATE_HOME .. "/rex-ladybird" end
local function tabs_file() return state_dir() .. "/tabs" end

-- A module with a Ladybird pane already in a window, plus the block a split
-- would create.
local function fresh(opts)
  fake:reset()
  os.execute("rm -rf '" .. state_dir() .. "'")
  local merged = {
    binary = "/tmp/Ladybird.app/Contents/MacOS/Ladybird",
    ladyctl = "/tmp/ladyctl",
    chrome_history = fake.tmp .. "/chrome/History",
    profile = fake.tmp .. "/profile",
  }
  for name, value in pairs(opts or {}) do merged[name] = value end
  -- The module checks that the binary is executable before it opens a pane, so
  -- the stand-in path has to pass that probe too.
  fake:on_exec("/bin/test -x " .. merged.binary, { ok = true, stdout = "" })
  local M = t.load_module(merged)
  local session = fake:add_session()
  fake:add_block(session, "block:1", "Ladybird")
  fake:add_block(session, "block:2", "Ladybird")
  fake:set_process("block:1", "/tmp/Ladybird.app/Contents/MacOS/Ladybird")
  fake:set_process("block:2", "/tmp/Ladybird.app/Contents/MacOS/Ladybird")
  fake.split_result = { block_id = "block:2" }
  return M, session
end

local function write_tabs(lines)
  os.execute("mkdir -p '" .. state_dir() .. "'")
  local file = assert(io.open(tabs_file(), "w"))
  file:write(table.concat(lines, "\n"), "\n")
  file:close()
end

local function last_write()
  local call = fake:last_call("block")
  return call.params.data, call.params.block_id
end

--- The command channel ------------------------------------------------------

t.section("navigation uses the browser's own command channel")
do
  local M = fresh()

  M.open({ block_id = "block:1" }, "https://example.com/a?b=1")
  local data, block_id = last_write()
  t.check("open is one APC command", data == "\27_ladybird;open;https://example.com/a?b=1\27\\", data)
  t.check("it goes to the pane it was asked about", block_id == "block:1", block_id)

  local err = t.error_of(M.open, { block_id = "block:1" }, "https://example.com/\27]0;title\7")
  t.check("a URL carrying an escape is refused", err and err:find("escape", 1, true) ~= nil, err)

  M.open({ block_id = "block:1" }, "https://example.com/\r\nnext")
  data = last_write()
  t.check("line breaks are stripped, not sent", data == "\27_ladybird;open;https://example.com/next\27\\", data)
end

t.section("the pane is identified by what it runs, not by its status line")
do
  local M = fresh()
  -- A status line that looks like Ladybird must not make a shell a target.
  fake:set_status("block:1", "● Something — https://example.com/   ctrl-l url · ctrl-r reload")
  fake:set_process("block:1", "/bin/zsh")
  local other = fake:add_session()
  fake:add_block(other, "block:9", "Ladybird")
  fake:set_process("block:9", "/opt/Ladybird/Build/release/bin/Ladybird.app/Contents/MacOS/Ladybird")
  fake:set_process("block:2", "/bin/zsh")

  M.open({ block_id = "block:1" }, "https://example.com/")
  local _, block_id = last_write()
  t.check("a shell labelled like Ladybird is skipped", block_id == "block:9", block_id)
end

--- Launching ------------------------------------------------------------

t.section("a new pane is launched headless on the shared profile")
do
  local M = fresh()
  fake.split_result = { block_id = "block:2" }
  M.launch({ block_id = "block:1" }, "https://example.com/")
  local split = fake:last_call("split")
  local command = split.spec.layout.options.command
  local joined = table.concat(command, " ")
  t.check("terminal mode", joined:find("--headless=terminal", 1, true) ~= nil, joined)
  t.check("shared profile", joined:find("--profile-path=" .. fake.tmp .. "/profile", 1, true) ~= nil, joined)
  t.check("devtools port", joined:find("--devtools=9317", 1, true) ~= nil, joined)
  t.check("the address is the last argument", command[#command] == "https://example.com/", command[#command])
  t.check("the pane is labelled for later lookup", split.spec.layout.label == "Ladybird", split.spec.layout.label)

  local data, block_id = last_write()
  t.check("the status line is hidden when configured", data == "\27_ladybird;chrome;off\27\\" and block_id == "block:2",
    tostring(data) .. " to " .. tostring(block_id))
end

t.section("a launched pane is a tab: its own port, its own registry line")
do
  local M = fresh()
  local first = M.launch({ block_id = "block:1" }, "https://example.com/one")
  t.check("the first pane gets the first port", first.port == 9317, first.port)
  t.check("and is recorded as a tab",
    t.read_file(tabs_file()) == "block:2\t9317\thttps://example.com/one\n", t.read_file(tabs_file()))

  -- A second pane must not be handed the same port: its DevTools server would fail
  -- to bind and ladyctl would talk to the wrong browser.
  local session = fake.sessions[1]
  fake:add_block(session, "block:5", "Ladybird")
  fake.split_result = { block_id = "block:5" }
  fake.process["block:5"] = { foreground = { argv0 = "/tmp/Ladybird.app/Contents/MacOS/Ladybird" } }
  local second = M.launch({ block_id = "block:1" }, "https://example.com/two")
  t.check("the second pane gets a different port", second.port == 9318, second.port)
  local lines = t.read_file(tabs_file())
  t.check("both panes are listed", lines:find("block:2\t9317", 1, true) and lines:find("block:5\t9318", 1, true), lines)
  t.check("the recorded port follows the latest pane", t.read_file(state_dir() .. "/port") == "9318\n",
    t.read_file(state_dir() .. "/port"))
end

t.section("hiding the status line is optional")
do
  local M = fresh({ hide_status_line = false })
  M.launch({ block_id = "block:1" }, "https://example.com/")
  local writes = fake:calls_of("block")
  local sent = 0
  for _, call in ipairs(writes) do
    if call.params.data and call.params.data:find("ladybird;chrome", 1, true) then sent = sent + 1 end
  end
  t.check("nothing is sent when the option is off", sent == 0, sent)
end

--- Tabs ----------------------------------------------------------------

t.section("a tab is a block with its own devtools port")
do
  local M = fresh()
  local result = M.tab_new({ block_id = "block:1" }, "https://example.com/one")
  t.check("the tab opened", result.opened == true and result.block_id == "block:2", result.block_id)
  t.check("the first free port is used", result.port == 9317, result.port)
  t.check("the registry records block, port and url",
    t.read_file(tabs_file()) == "block:2\t9317\thttps://example.com/one\n", t.read_file(tabs_file()))

  local zoom = fake:last_call("call")
  t.check("showing a tab zooms its block", zoom.method == "session.zoom_block" and zoom.params.zoom == true,
    zoom.method)

  M.tab_new({ block_id = "block:1" }, "https://example.com/two")
  local second = fake:last_call("call")
  t.check("showing the new tab also zooms", second.method == "session.zoom_block", second.method)
end

t.section("ports already in use are skipped")
do
  local M = fresh()
  -- block:2 is live, so its port is still held; 9318 has something listening.
  write_tabs({ "block:2\t9317\thttps://recorded.example/" })
  fake.busy_ports[9318] = true
  local result = M.tab_new({ block_id = "block:1" }, "https://example.com/")
  t.check("a recorded port is not reused", result.port ~= 9317, result.port)
  t.check("a port something is listening on is not reused", result.port == 9319, result.port)
  local lines = t.read_file(tabs_file())
  t.check("the registry keeps the earlier tab", lines:find("block:2\t9317", 1, true) ~= nil, lines)
  local probe = fake:calls_of("exec")
  local seen
  for _, call in ipairs(probe) do
    if call.argv[1] == "/usr/bin/nc" then seen = table.concat(call.argv, " ") break end
  end
  t.check("the probe uses the nc on PATH with the timeout both netcats take",
    seen == "/usr/bin/nc -z -w 1 127.0.0.1 9318", seen)
end

-- A probe that did not work is not a free port. The old probe read every failure
-- as free, so on a host whose nc rejects macOS's -G every port looked unused.
local function no_pane_opened(before)
  return #fake:calls_of("split") == before
end

t.section("a probe that fails is a refusal, not a free port")
do
  local M = fresh()
  fake:on_exec("/usr/bin/nc", { ok = false, code = 1, stderr = "nc: invalid option -- 'w'\nusage: nc ...\n" })
  local splits = #fake:calls_of("split")
  local ok, err = pcall(M.tab_new, { block_id = "block:1" }, "https://example.com/")
  t.check("it raises", not ok, err)
  t.check("naming the port and what nc said",
    tostring(err):find("cannot check devtools port 9317 with /usr/bin/nc: nc: invalid option", 1, true) ~= nil, err)
  t.check("before any pane is opened", no_pane_opened(splits), #fake:calls_of("split"))
  t.check("and records no tab", t.read_file(tabs_file()) == nil, t.read_file(tabs_file()))
end

t.section("an nc that cannot run is a refusal too")
do
  local M = fresh()
  fake:on_exec("/usr/bin/nc", function() return nil end)
  local ok, err = pcall(M.tab_new, { block_id = "block:1" }, "https://example.com/")
  t.check("it raises, naming the probe", not ok and tostring(err):find("/usr/bin/nc did not run", 1, true) ~= nil, err)

  M = fresh()
  fake:on_exec("/usr/bin/nc", { ok = false, code = 2, stderr = "" })
  ok, err = pcall(M.tab_new, { block_id = "block:1" }, "https://example.com/")
  t.check("a silent exit other than 1 is not read as refused",
    not ok and tostring(err):find("exit 2", 1, true) ~= nil, err)
end

t.section("no nc on PATH is named, not guessed around")
do
  local M = fresh()
  fake:on_exec("/bin/sh -c command -v nc", { ok = false, code = 1, stdout = "" })
  local splits = #fake:calls_of("split")
  local ok, err = pcall(M.tab_new, { block_id = "block:1" }, "https://example.com/")
  t.check("it raises that nc is missing", not ok and tostring(err):find("nc is not on PATH", 1, true) ~= nil, err)
  t.check("before any pane is opened", no_pane_opened(splits), #fake:calls_of("split"))
end

t.section("switching and closing tabs")
do
  local M = fresh()
  write_tabs({ "block:1\t9317\thttps://a.example/", "block:2\t9318\thttps://b.example/" })

  fake.pick_answers = { { value = "block:2" } }
  local switched = M.tabs({ block_id = "block:1" })
  t.check("the picked tab is reported", switched.switched == true and switched.block_id == "block:2", switched.block_id)
  local zoom = fake:last_call("call")
  t.check("and zoomed", zoom.method == "session.zoom_block" and zoom.params.block_id == "block:2", zoom.method)

  fake.pick_answers = { { value = "block:2" } }
  local closed = M.tab_close({ block_id = "block:1" })
  t.check("the tab closed", closed.closed == true and closed.block_id == "block:2", closed.block_id)
  local lines = t.read_file(tabs_file())
  t.check("and left the registry", lines == "block:1\t9317\thttps://a.example/\n", lines)

  fake.pick_answers = { { value = nil, reason = "cancelled" } }
  local none = M.tabs({ block_id = "block:1" })
  t.check("cancelling changes nothing", none.switched == false and none.reason == "cancelled", none.reason)
end

t.section("a tab whose block is gone is dropped from the registry")
do
  local M = fresh()
  -- block:2 is in a window, block:3 is not: only the first is a live tab.
  write_tabs({ "block:2\t9318\thttps://live.example/", "block:3\t9319\thttps://gone.example/" })

  fake.pick_answers = { { value = "block:2" } }
  M.tabs({ block_id = "block:1" })
  local pick = fake:last_call("pick")
  t.check("the picker offers only the live tab", #pick.spec.items == 1, #pick.spec.items)
  t.check("and the registry keeps only it", t.read_file(tabs_file()) == "block:2\t9318\thttps://live.example/\n",
    t.read_file(tabs_file()))

  write_tabs({ "block:3\t9317\thttps://gone.example/" })
  local result = M.tab_new({ block_id = "block:1" }, "https://example.com/")
  t.check("a dead tab's port is free again", result.port == 9317, result.port)
end

t.section("a registry full of dead tabs says so plainly")
do
  local M = fresh()
  write_tabs({ "block:99\t9320\thttps://gone.example/" })
  local err = t.error_of(M.tabs, { block_id = "block:1" })
  t.check("the error says there are none", err and err:find("no Ladybird tabs are recorded", 1, true) ~= nil, err)
  t.check("and the registry is emptied", t.read_file(tabs_file()) == "", t.read_file(tabs_file()))
end

--- History ---------------------------------------------------------------

t.section("the address picker reads history from both browsers")
do
  local M = fresh()
  local chrome = fake.tmp .. "/chrome/History"
  local ladybird = fake.tmp .. "/profile/data/History.db"
  fake:on_exec("/bin/test -r " .. chrome, { ok = true, stdout = "" })
  fake:on_exec("/bin/test -r " .. ladybird, { ok = true, stdout = "" })
  fake:on_exec("/usr/bin/sqlite3", function(argv)
    if argv[#argv]:find(" from urls", 1, true) then
      return { ok = true, stdout = table.concat({
        "https://a.example/\tA",
        "https://a.example/\tA repeated",
        "https://b.example/\tB",
        "about:blank\tBlank",
        "",
      }, "\n") }
    end
    return { ok = true, stdout = "https://c.example/\tC\nhttps://a.example/\tA again\n" }
  end)

  fake.pick_answers = { { value = "https://b.example/" } }
  local result = M.open({ block_id = "block:1" })
  local pick = fake:last_call("pick")
  local ids = {}
  for _, item in ipairs(pick.spec.items) do ids[#ids + 1] = item.id end
  t.check("history keeps a title for every row", pick.spec.items[1].title == "A", pick.spec.items[1].title)
  t.check("duplicates are dropped", #ids == 3, table.concat(ids, ", "))
  t.check("both databases are read, Chrome first",
    table.concat(ids, " ") == "https://a.example/ https://b.example/ https://c.example/", table.concat(ids, " "))
  t.check("typed addresses are allowed", pick.spec.allow_other == true, tostring(pick.spec.allow_other))
  t.check("the choice is opened", result.opened == true and result.url == "https://b.example/", result.url)

  fake.pick_answers = { { value = "how tall is everest" } }
  M.open({ block_id = "block:1" })
  local data = last_write()
  t.check("free text is passed through to the search handler",
    data == "\27_ladybird;open;how tall is everest\27\\", data)
end

t.section("the current page is offered first")
do
  local M = fresh()
  fake:set_status("block:1", "Example Domain — https://example.com/current   ctrl-l url · ctrl-r reload")
  fake.pick_answers = { { value = nil, reason = "cancelled" } }
  t.error_of(M.open, { block_id = "block:1" })
  local pick = fake:last_call("pick")
  t.check("the picker is titled for this pane", pick.spec.title ~= nil, pick.spec.title)
  t.check("and the current address is in the list", pick.spec.items[1] and pick.spec.items[1].id == "https://example.com/current",
    pick.spec.items[1] and pick.spec.items[1].id)
end

--- Reading the address ---------------------------------------------------

t.section("the address comes from devtools, then the status line")
do
  local M = fresh()
  fake:on_exec("/tmp/ladyctl -b block:1 tabs", { ok = true, stdout = "Older — file:///older.html\n" })
  local result = M.url({ block_id = "block:1" })
  t.check("devtools is preferred", result.url == "file:///older.html" and result.source == "devtools", result.source)

  local M2 = fresh()
  fake:set_status("block:1", "Example Domain — https://example.com/deep/path   ctrl-l url · ctrl-r reload")
  local fallback = M2.url({ block_id = "block:1" })
  t.check("the status line is the fallback",
    fallback.url == "https://example.com/deep/path" and fallback.source == "status-line",
    tostring(fallback.url) .. " via " .. tostring(fallback.source))
end

--- Registration ----------------------------------------------------------

t.section("the controls on the page are picked from a snapshot")
do
  local M = fresh()
  fake:on_exec("/tmp/ladyctl -b block:1 snapshot --list", { ok = true, stdout =
    "e1\tlink\tDocs\n" ..
    "e2\tbutton\t\n" ..
    "e3\tcheckbox\tRemember me\tchecked\n" })
  fake:on_exec("/tmp/ladyctl -b block:1 click", { ok = true, stdout = "clicked\n" })
  fake.pick_answers = { { value = { id = "e3" } } }

  local result = M.click_control({ block_id = "block:1" })
  local pick = fake:last_call("pick")
  t.check("every control is offered", #pick.spec.items == 3, #pick.spec.items)
  t.check("a labelled control shows its label", pick.spec.items[1].title == "Docs", pick.spec.items[1].title)
  t.check("an unlabelled one shows its kind", pick.spec.items[2].title == "(button)", pick.spec.items[2].title)
  t.check("flags are shown beside the kind", pick.spec.items[3].subtitle == "checkbox [checked]",
    pick.spec.items[3].subtitle)
  t.check("the pick is clicked by ref", result.clicked == true and result.ref == "e3", result.ref)
  local click = fake:last_call("exec")
  t.check("through ladyctl, so the click is a real one",
    table.concat(click.argv, " ") == "/tmp/ladyctl -b block:1 click e3", table.concat(click.argv, " "))

  -- Cancelling is not an error, and nothing is clicked.
  fake.pick_answers = { { reason = "cancelled" } }
  local none = M.click_control({ block_id = "block:1" })
  t.check("cancelling changes nothing", none.clicked == false and none.reason == "cancelled", none.reason)

  -- A page with no controls is reported, not raised: tabs and error pages are real.
  fake:on_exec("/tmp/ladyctl -b block:1 snapshot --list", { ok = true, stdout = "" })
  local empty = M.click_control({ block_id = "block:1" })
  t.check("a page with no controls says so", empty.clicked == false and empty.reason == "no_controls",
    tostring(empty.reason))

  -- A click that fails is a failure: the page did not do what was asked.
  fake:on_exec("/tmp/ladyctl -b block:1 snapshot --list", { ok = true, stdout = "e1\tlink\tDocs\n" })
  fake.pick_answers = { { value = "e1" } }
  fake:on_exec("/tmp/ladyctl -b block:1 click", { ok = false, stderr = "no element e1" })
  local err = t.error_of(M.click_control, { block_id = "block:1" })
  t.check("a failed click is raised with ladyctl's reason",
    err ~= nil and err:find("no element e1", 1, true) ~= nil, tostring(err))
end

-- Every argv the module handed to rex.exec, joined by space, so a test can say
-- what the open path did *not* run.
local function exec_log()
  local out = {}
  for _, call in ipairs(fake:calls_of("exec")) do out[#out + 1] = table.concat(call.argv, " ") end
  return out
end

local function ran_discovery()
  local found = {}
  for _, joined in ipairs(exec_log()) do
    if joined:find(" ls ", 1, true) or joined:find("--all", 1, true)
      or joined:find("sleep", 1, true) or joined:sub(1, 4) == "env " then
      found[#found + 1] = joined
    end
  end
  return found
end

t.section("browser_open hands back a receipt, and resolves nothing itself")
do
  local M = fresh()
  local ctx = { block_id = "block:1" }

  fake.pick_answers = { { reason = "cancelled" } }
  local cancelled = M.browser_open(ctx, {})
  t.check("cancelling opens nothing", cancelled.opened == false and cancelled.reason == "cancelled",
    tostring(cancelled.reason))
  t.check("and splits nothing", #fake:calls_of("split") == 0, #fake:calls_of("split"))

  fake:on_exec("/bin/sh -c command -v terminal-browser", { ok = true, stdout = "/opt/tb/bin/terminal-browser\n" })
  local result = M.browser_open(ctx, { url = "https://example.org/a?b=1" })

  local split = fake:last_call("split")
  local command = split and split.spec.layout.options.command or {}
  t.check("the split is anchored on the caller", split ~= nil and split.spec.anchor_id == "block:1",
    split and split.spec.anchor_id)
  -- One address, its own namespace: a launch that merges would drive a page this
  -- receipt does not own.
  t.check("and runs the client on the address alone",
    table.concat(command, " ") == "/opt/tb/bin/terminal-browser open --no-merge https://example.org/a?b=1",
    table.concat(command, " "))

  t.check("the receipt names the pane the split returned", result.block_id == "block:2", tostring(result.block_id))
  t.check("with its backend and session",
    result.backend == "terminal-browser" and result.session == "persistent",
    tostring(result.backend) .. "/" .. tostring(result.session))
  t.check("and the address it was given", result.url == "https://example.org/a?b=1", tostring(result.url))
  t.check("the client that owns the pane travels with it", result.client == "/opt/tb/bin/terminal-browser",
    tostring(result.client))
  t.check("nothing is claimed ready",
    result.ready == false and result.reason == "discovery_pending",
    tostring(result.ready) .. "/" .. tostring(result.reason))
  t.check("and no browser or tab is invented",
    result.browser == nil and result.tab == nil, tostring(result.browser) .. "/" .. tostring(result.tab))

  -- The reason this contract exists: a listing here would have to be bounded, and
  -- a timeout would describe a pane that already exists.
  local discovery = ran_discovery()
  t.check("the open path runs no listing and waits on nothing", #discovery == 0, table.concat(discovery, " | "))
end

t.section("an ephemeral receipt names its private client")
do
  local M = fresh({ ephemeral_factory = "/bin/factory" })
  local ctx = { block_id = "block:1" }
  fake:on_exec("/bin/factory", { ok = true, stdout = "/run/e.ABC123/client\n" })
  local result = M.browser_open(ctx, { session = "ephemeral", url = "https://example.org/b" })

  t.check("the client is the one the factory printed", result.client == "/run/e.ABC123/client",
    tostring(result.client))
  t.check("the receipt says ephemeral", result.session == "ephemeral" and result.block_id == "block:2",
    tostring(result.session) .. "/" .. tostring(result.block_id))
  t.check("the pane runs that same client",
    table.concat(fake:last_call("split").spec.layout.options.command, " ")
      == "/run/e.ABC123/client open --no-merge https://example.org/b",
    table.concat(fake:last_call("split").spec.layout.options.command, " "))
  t.check("and it is no readier than a persistent one",
    result.ready == false and result.browser == nil and result.tab == nil,
    tostring(result.ready) .. "/" .. tostring(result.browser) .. "/" .. tostring(result.tab))
  local discovery = ran_discovery()
  t.check("one private client is not listed on open either", #discovery == 0, table.concat(discovery, " | "))
end

t.section("a launch that cannot be made is refused before a pane exists")
do
  local M = fresh()
  local ctx = { block_id = "block:1" }

  local err = t.error_of(M.browser_open, ctx, { url = "https://example.org/" })
  t.check("with no client on PATH the error names terminal-browser",
    err ~= nil and err:find("terminal%-browser is not on PATH") ~= nil, tostring(err))

  err = t.error_of(M.browser_open, ctx, { backend = "lynx", url = "https://example.org/" })
  t.check("an unknown backend is refused",
    err ~= nil and err:find("unknown browser backend", 1, true) ~= nil, tostring(err))
  err = t.error_of(M.browser_open, ctx, { backend = "ladybird", session = "ephemeral", url = "https://example.org/" })
  t.check("Ladybird has no ephemeral session",
    err ~= nil and err:find("ephemeral sessions need", 1, true) ~= nil, tostring(err))
  err = t.error_of(M.browser_open, ctx, { session = "shared", url = "https://example.org/" })
  t.check("an unknown session is refused",
    err ~= nil and err:find("unknown browser session", 1, true) ~= nil, tostring(err))
  err = t.error_of(M.browser_open, ctx, { url = "-rf" })
  t.check("an address that is really a flag is refused",
    err ~= nil and err:find("invalid browser address", 1, true) ~= nil, tostring(err))
  err = t.error_of(M.browser_open, {}, { url = "https://example.org/" })
  t.check("with no anchor there is nowhere to open beside",
    err ~= nil and err:find("anchor block", 1, true) ~= nil, tostring(err))

  M.options.ephemeral_factory = "/bin/factory"
  fake:on_exec("/bin/factory", { ok = false, stderr = "no tmpfs runtime directory" })
  err = t.error_of(M.browser_open, ctx, { session = "ephemeral", url = "https://example.org/" })
  t.check("a factory that fails is reported with its reason",
    err ~= nil and err:find("no tmpfs runtime directory", 1, true) ~= nil, tostring(err))
  fake:on_exec("/bin/factory", { ok = true, stdout = "/run/e.ABC123/other\n" })
  err = t.error_of(M.browser_open, ctx, { session = "ephemeral", url = "https://example.org/" })
  t.check("and a client that is not a private client is refused",
    err ~= nil and err:find("invalid ephemeral client path", 1, true) ~= nil, tostring(err))

  fake:on_exec("/bin/sh -c command -v terminal-browser", { ok = true, stdout = "/opt/tb/bin/terminal-browser\n" })
  fake.split_result = nil
  err = t.error_of(M.browser_open, ctx, { url = "https://example.org/" })
  t.check("a split that fails is raised, not reported opened",
    err ~= nil and err:find("could not open terminal%-browser") ~= nil, tostring(err))
  fake.split_result = {}
  err = t.error_of(M.browser_open, ctx, { url = "https://example.org/" })
  t.check("a split that names no pane is raised too",
    err ~= nil and err:find("the new pane has no block", 1, true) ~= nil, tostring(err))

  t.check("none of those tried to resolve a pane that was never opened",
    #ran_discovery() == 0, table.concat(ran_discovery(), " | "))
end

t.section("the Ladybird backend keeps its own contract")
do
  local M = fresh()
  local result = M.browser_open({ block_id = "block:1" }, { backend = "ladybird", url = "https://example.org/l" })
  t.check("it opens a pane and says so", result.opened == true and result.block_id == "block:2", tostring(result.block_id))
  t.check("with its devtools port, not a discovery pending",
    result.port == 9317 and result.ready == nil and result.reason == nil,
    tostring(result.port) .. "/" .. tostring(result.ready))
  local command = fake:last_call("split").spec.layout.options.command
  t.check("and starts its own pane on the address",
    command[#command] == "https://example.org/l" and command[2] == "--headless=terminal",
    table.concat(command, " "))
  t.check("no listing is run for it either", #ran_discovery() == 0, table.concat(ran_discovery(), " | "))
end

t.section("every action is registered and callable")
do
  local M = fresh()
  local names = {}
  for name in pairs(fake.actions) do names[#names + 1] = name end
  table.sort(names)
  t.check("nine actions", #names == 9, table.concat(names, ", "))

  -- Regression: the tab action reaches its helpers. A local defined after the
  -- action that calls it is nil, and only a real call shows that.
  fake.pick_answers = { { value = "https://example.com/picked" } }
  local ok, result = pcall(fake.actions.ladybird_tab_new.run, { block_id = "block:1" }, nil)
  t.check("the tab action runs end to end", ok and result.opened == true, tostring(result))

  -- No panes left: every block is gone and the remembered one is forgotten.
  fake.process, fake.status = {}, {}
  os.execute("rm -rf '" .. state_dir() .. "'")
  for _, session in ipairs(fake.sessions) do
    for _, window in ipairs(session.windows) do
      for _, layer in ipairs(window.layers) do layer.blocks = {} end
    end
  end
  local ok2, err2 = pcall(fake.actions.ladybird_url.run, { block_id = "block:1" }, nil)
  t.check("the copy action reports a missing pane", ok2 == false and tostring(err2):find("no Ladybird", 1, true) ~= nil,
    tostring(err2))
end

t.section("on a machine that is not this one: defaults are discovered, not hardcoded")
do
  -- The defaults are computed when the module is loaded, from the environment
  -- and the filesystem, so this reads a second copy of init.lua with a HOME
  -- that has never seen this checkout.
  local function load_defaults()
    fake:reset()
    return dofile(t.extension_dir .. "/init.lua")
  end

  os.execute("mkdir -p '" .. fake.tmp .. "/home/.config/google-chrome/Default'")
  os.execute(": > '" .. fake.tmp .. "/home/.config/google-chrome/Default/History'")
  -- `false` makes the getenv shim answer nil rather than falling through to the
  -- real environment, which on this machine does define XDG_DATA_HOME.
  fake.env.LADYBIRD_BINARY = false
  fake.env.XDG_DATA_HOME = false
  local M = load_defaults()
  t.check("the Chrome history that exists is the one used",
    M.options.chrome_history == fake.tmp .. "/home/.config/google-chrome/Default/History", M.options.chrome_history)
  t.check("the profile follows XDG_DATA_HOME's fallback",
    M.options.profile == fake.tmp .. "/home/.local/share/ladybird-terminal-profile", M.options.profile)

  fake.env.XDG_DATA_HOME = fake.tmp .. "/xdg-data"
  M = load_defaults()
  t.check("the profile moves with XDG_DATA_HOME",
    M.options.profile == fake.tmp .. "/xdg-data/ladybird-terminal-profile", M.options.profile)

  fake.env.LADYBIRD_BINARY = "/opt/ladybird/Ladybird"
  M = load_defaults()
  t.check("LADYBIRD_BINARY overrides every guess", M.options.binary == "/opt/ladybird/Ladybird", M.options.binary)
  fake.env.LADYBIRD_BINARY = false
  fake.env.XDG_DATA_HOME = false
end

t.section("a binary that is not there is reported, not launched")
do
  local M = fresh()
  M.options.binary = "/nowhere/Ladybird"
  -- A launch is the only path that builds a command line, so it is the one that
  -- has to refuse.
  local err = t.error_of(M.launch, { block_id = "block:1" }, "https://example.com/")
  t.check("the error names the option to set", err ~= nil and err:find("LADYBIRD_BINARY", 1, true) ~= nil, err)
  t.check("and no pane was split", #fake:calls_of("split") == 0, "split calls")
end

t.section("the clipboard is whichever tool this machine has")
do
  local M = fresh()
  M.url = function() return { url = "https://example.com/", title = "Example", source = "devtools" } end

  local err = t.error_of(M.copy_url, { block_id = "block:1" })
  t.check("with no clipboard tool the error lists the options",
    err ~= nil and err:find("wl-copy", 1, true) ~= nil and err:find("xclip", 1, true) ~= nil, err)

  fake:on_exec("/bin/sh -c command -v wl-copy", { ok = true, stdout = "/usr/bin/wl-copy\n" })
  local copied = {}
  fake:on_exec("/bin/sh -c /usr/bin/wl-copy", function(argv)
    copied[#copied + 1] = argv[3]
    return { ok = true, stdout = "" }
  end)
  local result = M.copy_url({ block_id = "block:1" })
  t.check("the address comes back", result.url == "https://example.com/", result.url)
  t.check("and went to wl-copy rather than pbcopy",
    #copied == 1 and copied[1]:find("wl%-copy") ~= nil and copied[1]:find("pbcopy") == nil, copied[1])
end

t.done()
