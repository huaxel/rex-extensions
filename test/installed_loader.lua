-- Executes a config the way Rex does, in a fresh interpreter, and reports the
-- actions that registered. Two modes, with deliberately separate provenance:
--
--   lua test/installed_loader.lua CONFIG_DIR [ACTION...]      assert a set
--   lua test/installed_loader.lua --checkout-actions CHECKOUT measure a set
--
-- Installed mode puts package.path at the account's config directory and
-- nothing else, and executes the config file as it was written, with a fake Rex
-- in place of the server. No ACTION after CONFIG_DIR means "nothing
-- registered". The exit code says whether the set matched, so
-- `test/install_test.sh` can ask after every install and removal without a
-- long-lived Lua state remembering a module that has since been unlinked. The
-- checkout's extensions/ is deliberately absent from package.path here: an
-- installed load must find only what the installer linked into the config
-- directory. That is the difference this harness exists to measure.
--
-- Checkout mode is that measurement's baseline: the same fake, the checkout's
-- own init.lua executed with `setup{ checkout = true }`, and the sorted action
-- names printed on one line for the caller to compare against. No config
-- directory reaches package.path in this mode, so neither run can be the
-- other's source: an installed load cannot answer for the checkout, and a
-- checkout load cannot answer for an install. A caller runs each in its own
-- process, so neither set is measured in a Lua state the other touched.

local checkout = false
local subject = arg and arg[1]
if subject == "--checkout-actions" then
  checkout = true
  subject = arg[2]
end

if not subject or (checkout and arg[3]) then
  io.stderr:write("usage: installed_loader.lua CONFIG_DIR [ACTION...]\n"
    .. "       installed_loader.lua --checkout-actions CHECKOUT\n")
  os.exit(2)
end

local here = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."

if checkout then
  -- The test directory alone, for the fake: the checkout's extensions/ goes on
  -- package.path inside `setup{ checkout = true }` and comes off again with it.
  package.path = here .. "/?.lua;" .. package.path
else
  -- The account's directory first, exactly as Rex sets it beside the config
  -- file; the test directory after it, for the fake. Nothing else.
  package.path = subject .. "/?.lua;" .. subject .. "/?/init.lua;" .. here .. "/?.lua"
end

local Fake = require("fake_rex")
local fake = Fake.install()

local config = subject .. "/init.lua"
local handle = io.open(config, "r")
if not handle then
  io.stderr:write("no config at " .. config .. "\n")
  os.exit(1)
end
handle:close()

local function registered()
  local names = {}
  for name in pairs(fake.actions) do names[#names + 1] = name end
  table.sort(names)
  return names
end

if checkout then
  -- Measured, not asserted: whoever compares this against an installed load
  -- decides what the baseline has to equal.
  local ok, collection = pcall(dofile, config)
  if not ok then
    io.stderr:write("the checkout raised: " .. tostring(collection) .. "\n")
    os.exit(1)
  end
  local loaded, err = pcall(collection.setup, { checkout = true })
  if not loaded then
    io.stderr:write("the checkout's setup raised: " .. tostring(err) .. "\n")
    os.exit(1)
  end
  print(table.concat(registered(), " "))
  os.exit(0)
end

local ok, err = pcall(dofile, config)
if not ok then
  io.stderr:write("the config raised: " .. tostring(err) .. "\n")
  os.exit(1)
end

local actual = registered()

local expected = {}
for index = 2, #arg do expected[#expected + 1] = arg[index] end
table.sort(expected)

for index = 1, math.max(#actual, #expected) do
  if actual[index] ~= expected[index] then
    io.stderr:write("expected: " .. (#expected == 0 and "no actions" or table.concat(expected, " ")) .. "\n")
    io.stderr:write("registered: " .. (#actual == 0 and "no actions" or table.concat(actual, " ")) .. "\n")
    os.exit(1)
  end
end

print("actions: " .. (#actual == 0 and "none" or table.concat(actual, " ")))
