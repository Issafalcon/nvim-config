-- =============================================================================
-- vim.pack config-layer helpers
--
-- vim.pack only installs, updates and deletes. It has no notion of a disabled
-- plugin, and pointing one at a working copy means editing its spec and letting
-- it re-clone. Both are config concerns rather than package concerns, so they
-- are handled here instead of across the files in lua/plugins:
--
--   disabled      require("plugins.<name>") becomes a no-op, so the plugin stays
--                 on disk and visible in :PackStatus but never loads.
--   local source  the remote spec is dropped and the working copy goes on the
--                 runtimepath instead, so edits to it are live.
--
-- Both hooks have to be in place before lua/plugins/init.lua runs, which is why
-- this is required from utils. State lives in nvim-pack-extra.json, alongside
-- vim.pack's own lockfile.
-- =============================================================================

fignvim.packs = {}

local state_file = vim.fs.joinpath(vim.fn.stdpath("config"), "nvim-pack-extra.json")

---@class FigNvimPackState
---@field disabled table<string, true> Keyed by lua/plugins/<name>.lua module name
---@field local_sources table<string, string> vim.pack plugin name -> working copy path

---@return FigNvimPackState
local function read_state()
  local fd = io.open(state_file, "r")
  if not fd then
    return { disabled = {}, local_sources = {} }
  end

  local contents = fd:read("a")
  fd:close()

  local ok, decoded = pcall(vim.json.decode, contents)
  if not ok or type(decoded) ~= "table" then
    vim.notify(("Ignoring unreadable %s"):format(state_file), vim.log.levels.WARN)
    decoded = {}
  end

  return {
    disabled = decoded.disabled or {},
    local_sources = decoded.local_sources or {},
  }
end

local state = read_state()

local function write_state()
  local fd = assert(io.open(state_file, "w"))
  fd:write(vim.json.encode({
    -- An empty Lua table encodes as `[]`; keep the file readable as an object.
    disabled = vim.tbl_isempty(state.disabled) and vim.empty_dict() or state.disabled,
    local_sources = vim.tbl_isempty(state.local_sources) and vim.empty_dict() or state.local_sources,
  }))
  fd:close()
end

-- ─── Disabled modules ────────────────────────────────────────────────────────

-- Resolve `plugins.<name>` ahead of every real searcher so a disabled module
-- costs nothing and its file is never read. `require` yields true for these,
-- which is what it would yield for the real file anyway.
table.insert(package.loaders, 1, function(modname)
  local name = modname:match("^plugins%.(.+)$")
  if name and state.disabled[name] then
    return function()
      return true
    end
  end
end)

-- ─── Local sources ───────────────────────────────────────────────────────────

---@param spec string|vim.pack.Spec
---@return string name vim.pack derives this from the repository when unset
local function spec_name(spec)
  if type(spec) == "string" then
    spec = { src = spec }
  end
  return spec.name or (spec.src:gsub("%.git$", ""):match("([^/]+)$"))
end

---@param path string
local function prepend_runtimepath(path)
  vim.opt.rtp:prepend(path)

  local after = vim.fs.joinpath(path, "after")
  if vim.uv.fs_stat(after) then
    vim.opt.rtp:append(after)
  end
end

-- Drop specs that have a working copy so vim.pack neither clones nor loads them.
-- Any clone already on disk is left alone and reported as inactive, so clearing
-- the override is all it takes to go back to the remote.
local pack_add = vim.pack.add
vim.pack.add = function(specs, opts)
  local remote = {}

  for _, spec in ipairs(specs) do
    local path = state.local_sources[spec_name(spec)]
    if path then
      prepend_runtimepath(vim.fn.expand(path))
    else
      table.insert(remote, spec)
    end
  end

  if #remote > 0 then
    return pack_add(remote, opts)
  end
end

-- ─── API ─────────────────────────────────────────────────────────────────────

---@return string[] module names available under lua/plugins
function fignvim.packs.modules()
  local dir = vim.fs.joinpath(vim.fn.stdpath("config"), "lua", "plugins")
  local names = vim.iter(vim.fs.dir(dir))
    :filter(function(entry, entry_type)
      return entry_type == "file" and entry:match("%.lua$") ~= nil and entry ~= "init.lua"
    end)
    :map(function(entry)
      return (entry:gsub("%.lua$", ""))
    end)
    :totable()

  table.sort(names)
  return names
end

---Toggle whether lua/plugins/<name>.lua loads at startup.
---@param name string
function fignvim.packs.toggle(name)
  state.disabled[name] = not state.disabled[name] or nil
  write_state()

  vim.notify(
    ("%s is now %s — :restart to apply"):format(name, state.disabled[name] and "disabled" or "enabled"),
    vim.log.levels.INFO
  )
end

---Load a plugin from a working copy, or restore its remote source.
---@param name string vim.pack plugin name, as shown by :PackStatus
---@param path? string omit to go back to the remote
function fignvim.packs.set_local(name, path)
  path = (path ~= nil and path ~= "") and path or nil
  state.local_sources[name] = path
  write_state()

  vim.notify(
    path and ("%s now loads from %s — :restart to apply"):format(name, path)
      or ("%s is back on its remote source — :restart to apply"):format(name),
    vim.log.levels.INFO
  )
end

---@return string
function fignvim.packs.status()
  local lines = {}

  local function section(label, names, describe)
    table.insert(lines, ("%s (%d)"):format(label, #names))
    for _, name in ipairs(names) do
      table.insert(lines, "  " .. describe(name))
    end
  end

  local disabled = vim.tbl_keys(state.disabled)
  local overridden = vim.tbl_keys(state.local_sources)
  table.sort(disabled)
  table.sort(overridden)

  section("Disabled modules", disabled, function(name)
    return name
  end)
  section("Local sources", overridden, function(name)
    return ("%s -> %s"):format(name, state.local_sources[name])
  end)

  return table.concat(lines, "\n")
end

-- ─── User commands ───────────────────────────────────────────────────────────

---@param candidates string[]
---@param lead string
---@return string[]
local function matching(candidates, lead)
  return vim.tbl_filter(function(candidate)
    return candidate:find(lead, 1, true) == 1
  end, candidates)
end

vim.api.nvim_create_user_command("FigNvimPlugins", function()
  vim.notify(fignvim.packs.status(), vim.log.levels.INFO)
end, { desc = "Show disabled plugin modules and local source overrides" })

vim.api.nvim_create_user_command("FigNvimPluginToggle", function(args)
  fignvim.packs.toggle(args.args)
end, {
  nargs = 1,
  desc = "Enable or disable a lua/plugins module",
  complete = function(lead)
    return matching(fignvim.packs.modules(), lead)
  end,
})

vim.api.nvim_create_user_command("FigNvimPluginLocal", function(args)
  fignvim.packs.set_local(args.fargs[1], args.fargs[2])
end, {
  nargs = "+",
  desc = "Load a plugin from a local working copy, or omit the path to restore the remote",
  complete = function(lead, line)
    if line:match("%s%S+%s") then
      return vim.fn.getcompletion(lead, "dir")
    end

    local names = vim.tbl_map(function(plugin)
      return plugin.spec.name
    end, vim.pack.get())
    table.sort(names)

    return matching(names, lead)
  end,
})
