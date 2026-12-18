local M = {}

local config = require("devcontainer.config")
local workspace = require("devcontainer.workspace")
local state = require("devcontainer.state")
local container = require("devcontainer.container")
local ops = require("devcontainer.ops")
local terminal = require("devcontainer.terminal")
local log = require("devcontainer.log")

local commands_registered = false
local poll_timer
local window_workspace = {}

local function status_lines(snap)
  if not snap then
    return { "devcontainer.nvim status: unavailable" }
  end
  local lines = {
    "devcontainer.nvim status",
    "workspace: " .. tostring(snap.workspace),
    "config: " .. (snap.config_path or "(none)"),
    "has_config: " .. tostring(snap.has_config),
  }
  local c = snap.container or { state = "unknown" }
  local container_line = "container: " .. tostring(c.state or "unknown")
  if c.id then
    container_line = container_line .. " (" .. c.id .. ")"
  end
  lines[#lines + 1] = container_line
  lines[#lines + 1] = "activity: " .. tostring(snap.activity)
  if snap.result then
    lines[#lines + 1] = "remote user: " .. tostring(snap.result.remoteUser or "(unknown)")
    lines[#lines + 1] = "remote workspace: " .. tostring(snap.result.remoteWorkspaceFolder or "(unknown)")
  end
  if snap.error then
    lines[#lines + 1] = "error: " .. tostring(snap.error.op) .. ": " .. tostring(snap.error.message)
  else
    lines[#lines + 1] = "error: none"
  end
  return lines
end

local function refresh_res(res, cb)
  local ws = res.root
  state.get(ws, res)
  state.update(ws, {
    config_path = res.config_path,
    has_config = res.has_config,
  })
  if not res.has_config then
    if cb then
      cb(state.get(ws))
    end
    return
  end
  container.discover(ws, config.get(), function()
    if cb then
      cb(state.get(ws))
    end
  end)
end

local function refresh_ctx(ctx, cb)
  local ok, res = pcall(workspace.resolve, ctx)
  if not ok then
    if cb then
      cb(nil)
    end
    return
  end
  refresh_res(res, cb)
end

local function poll_known()
  local known = state.all()
  if #known == 0 then
    M.refresh()
    return
  end
  for _, snap in ipairs(known) do
    M.refresh(snap.workspace)
  end
end

local function setup_autocmds()
  local group = vim.api.nvim_create_augroup("devcontainer", { clear = true })
  window_workspace = {}

  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    pattern = "*",
    callback = function()
      M.refresh()
    end,
  })

  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      M.refresh()
    end,
  })

  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      local ok, res = pcall(workspace.resolve)
      if not ok then
        return
      end
      if window_workspace[win] ~= res.root then
        window_workspace[win] = res.root
        refresh_res(res)
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      window_workspace[tonumber(ev.match)] = nil
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "DevcontainerShellExit",
    callback = function(ev)
      local ws = ev.data and ev.data.workspace
      if ws then
        M.refresh(ws)
      end
    end,
  })

  local interval = (config.get().refresh and config.get().refresh.poll_interval) or 0
  if poll_timer then
    pcall(poll_timer.stop, poll_timer)
    pcall(poll_timer.close, poll_timer)
    poll_timer = nil
  end
  if interval > 0 then
    poll_timer = vim.uv.new_timer()
    poll_timer:start(interval * 1000, interval * 1000, function()
      vim.schedule(poll_known)
    end)
  end
end

function M.setup(opts)
  config.setup(opts)
  M.register_commands()
  setup_autocmds()
  M.refresh()
  return nil
end

function M.register_commands()
  if commands_registered then
    return
  end
  commands_registered = true

  local function create(name, fn, opts)
    pcall(vim.api.nvim_del_user_command, name)
    vim.api.nvim_create_user_command(name, fn, opts or { nargs = 0 })
  end

  create("DevcontainerUp", function()
    ops.up()
  end, { nargs = 0, desc = "Start the dev container for the current workspace" })

  create("DevcontainerBuild", function(cmd_opts)
    ops.build({ no_cache = cmd_opts.bang == true })
  end, { nargs = 0, bang = true, desc = "Build the dev container image (! for --no-cache)" })

  create("DevcontainerRebuild", function(cmd_opts)
    ops.rebuild({ no_cache = cmd_opts.bang == true })
  end, { nargs = 0, bang = true, desc = "Recreate the dev container (! for --build-no-cache)" })

  create("DevcontainerStop", function()
    ops.stop()
  end, { nargs = 0, desc = "Stop the dev container for the current workspace" })

  create("DevcontainerShell", function()
    M.shell()
  end, { nargs = 0, desc = "Toggle the dev container shell terminal" })

  create("DevcontainerStatus", function()
    refresh_ctx(nil, function(snap)
      config.notify(table.concat(status_lines(snap), "\n"), vim.log.levels.INFO)
    end)
  end, { nargs = 0, desc = "Refresh and show dev container status" })

  create("DevcontainerLogs", function()
    local ok, res = pcall(workspace.resolve)
    local ws = ok and res.root or vim.fn.getcwd()
    log.open(ws)
  end, { nargs = 0, desc = "Show recent devcontainer CLI and docker logs" })

  create("DevcontainerRefresh", function()
    M.refresh()
  end, { nargs = 0, desc = "Refresh dev container state" })
end

function M._load()
  config.get()
  M.register_commands()
end

function M.up(opts, on_done)
  return ops.up(opts, on_done)
end

function M.build(opts, on_done)
  return ops.build(opts, on_done)
end

function M.rebuild(opts, on_done)
  return ops.rebuild(opts, on_done)
end

function M.stop(opts, on_done)
  return ops.stop(opts, on_done)
end

function M.shell()
  local res = workspace.resolve()
  local ws = res.root
  state.get(ws, res)
  state.update(ws, {
    config_path = res.config_path,
    has_config = res.has_config,
  })
  return terminal.toggle(ws)
end

function M.status(ws)
  if type(ws) == "string" then
    return state.get(ws)
  end
  local res = workspace.resolve()
  return state.get(res.root, res)
end

function M.refresh(ws, cb)
  if type(ws) == "string" then
    refresh_ctx({ cwd = ws }, cb)
  elseif ws == nil then
    refresh_ctx(nil, cb)
  else
    refresh_ctx(ws, cb)
  end
end

function M._reset_poll()
  if poll_timer then
    pcall(poll_timer.stop, poll_timer)
    pcall(poll_timer.close, poll_timer)
    poll_timer = nil
  end
end

return M
