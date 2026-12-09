-- rex-extensions: the collection, loaded in one line.
--
--   require("rex-extensions").setup{}              -- installed: whatever is linked
--   require("rex-extensions").setup{ checkout = true }   -- a checkout, nothing linked
--
-- Every extension it loads is a plain Rex module in extensions/<name>/init.lua,
-- so each one also works on its own with require("<name>"): this file is a
-- convenience, not a framework. What it adds is one place to list what the
-- collection contains, and an explicit way to load a checkout the installer has
-- not linked. Installing links a module per extension; this file does not look
-- beside itself for them, because a checkout that keeps every source would then
-- load an extension the account removed.

local HOME = os.getenv("HOME")
local MODULE_DIR = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$")
  or (HOME .. "/.config/rex/rex-extensions")

-- Extensions that provide a module. A directory in extensions/ with an
-- init.lua belongs here; test/manifest_check.py fails when the two drift.
-- Order matters only when one extension calls another's action at load time.
-- This is what may be loaded, not what is installed.
local MODULES = { "appearance", "resume-doctor", "rex-ladybird", "tui-launcher" }

local M = {
  options = {
    -- nil loads every installed extension in MODULES; a list loads only those.
    extensions = nil,
    -- Per-extension tables, passed to that extension's setup as its options:
    --   options = { ["rex-ladybird"] = { hide_status_line = false } }
    options = {},
    -- nil resolves the installed links. `true` adds this file's own checkout to
    -- package.path for the length of the load; a directory does the same for
    -- that checkout. Only this option looks beside a checkout.
    checkout = nil,
  },
  loaded = {},
}

local function raise(message)
  error(message, 0)
end

local function known(name)
  for _, candidate in ipairs(MODULES) do
    if candidate == name then return true end
  end
  return false
end

-- Whether `require(name)` has a file to read. Asking `require` and reading its
-- error instead would mean matching message text, and Rex does not say the same
-- thing plain Lua does: Rex reports "module x not found", Lua 5.1 reports
-- "module 'x' not found". Worse, a present module whose own dependency is
-- missing fails with a message of the same shape, so a text match can take a
-- broken install for an absent extension. Reading the package.path that
-- `require` reads tells the two apart without parsing anything: no file here is
-- absence; a file that fails to load is that file's error, raised below.
local function present(name)
  if package.loaded[name] then return true end
  for template in package.path:gmatch("[^;]+") do
    local path = template:gsub("%?", function() return name end)
    local file = io.open(path, "r")
    if file then
      file:close()
      return true
    end
  end
  return false
end

local function load(name, settings)
  local ok, module = pcall(require, name)
  if not ok then return nil, module end
  if type(module) == "table" and type(module.setup) == "function" then
    local configured, err = pcall(module.setup, settings or {})
    if not configured then return nil, err end
  end
  return module
end

local function load_all(wanted, explicit)
  local loaded, skipped = {}, {}
  for _, name in ipairs(wanted) do
    if M.loaded[name] then
      loaded[#loaded + 1] = name   -- loaded by an earlier setup call
    elseif not present(name) then
      -- An extension the installer did not link is not installed. Asking for it
      -- by name is a mistake worth stopping on; letting MODULES skip it is what
      -- makes a partial install work.
      if explicit then
        raise("rex extension not installed: " .. name
          .. " (link it with ./install.sh " .. name .. ")")
      end
      skipped[#skipped + 1] = name
    else
      local module, err = load(name, M.options.options[name])
      if module == nil then raise(err) end
      M.loaded[name] = module
      loaded[#loaded + 1] = name
    end
  end
  -- `loaded` is what actually loaded: a name that was asked for and skipped is
  -- in `skipped`, not here, or a partial install looks complete.
  return { loaded = loaded, skipped = skipped }
end

function M.setup(opts)
  opts = opts or {}
  for name in pairs(opts) do
    if name ~= "extensions" and name ~= "options" and name ~= "checkout" then
      raise("unknown rex-extensions option: " .. tostring(name))
    end
  end
  if opts.extensions ~= nil then M.options.extensions = opts.extensions end
  if opts.options ~= nil then M.options.options = opts.options end
  if opts.checkout ~= nil then M.options.checkout = opts.checkout end

  local wanted = M.options.extensions or MODULES
  local explicit = M.options.extensions ~= nil
  for _, name in ipairs(wanted) do
    if not known(name) then
      raise("no such rex extension: " .. tostring(name) .. " (this collection has "
        .. table.concat(MODULES, ", ") .. ")")
    end
  end

  -- The checkout roots go on for the load and come off again, whether it
  -- succeeds or raises: a path left behind would outlive the call and quietly
  -- change every later require in this Lua state.
  local root = M.options.checkout
  local saved = nil
  if root then
    if root == true then root = MODULE_DIR end
    if type(root) ~= "string" then
      raise("rex-extensions checkout must be true or a directory: " .. tostring(root))
    end
    saved = package.path
    package.path = root .. "/extensions/?.lua;"
      .. root .. "/extensions/?/init.lua;"
      .. package.path
  end
  local ok, result = pcall(load_all, wanted, explicit)
  if saved then package.path = saved end
  if not ok then error(result, 0) end
  return result
end

return M
