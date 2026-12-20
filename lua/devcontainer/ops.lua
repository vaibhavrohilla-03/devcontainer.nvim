local M = {}

local config = require("devcontainer.config")
local workspace = require("devcontainer.workspace")
local state = require("devcontainer.state")
local cli = require("devcontainer.cli")
local container = require("devcontainer.container")

local function first_line(s)
  if s == nil then
    return ""
  end
  local line = tostring(s):match("^%s*([^\r\n]*)")
  return line and vim.trim(line) or ""
end

local function notify_failure(op, message)
  if message == "" then
    message = "unknown error"
  end
  config.notify(
    "devcontainer.nvim: " .. op .. " failed: " .. message .. " (see :DevcontainerLogs)",
    vim.log.levels.ERROR
  )
end

local function preflight(op, opts, activity, on_done)
  opts = opts or {}
  local cfg = config.get()
  local ctx = opts.bufnr
  if not ctx and opts.cwd then
    ctx = { cwd = opts.cwd }
  end
  local res = workspace.resolve(ctx)
  local ws = res.root
  state.get(ws, res)

  if not res.has_config then
    local err = { kind = "config", message = "no devcontainer config found for " .. ws }
    config.notify("devcontainer.nvim: " .. err.message, vim.log.levels.ERROR)
    vim.schedule(function()
      if on_done then
        on_done(err, { raw = "" })
      end
    end)
    return nil
  end

  local snap = state.get(ws)
  if snap.activity ~= "idle" then
    local err = { kind = "busy", message = "already " .. snap.activity .. " for " .. ws }
    config.notify("devcontainer.nvim: " .. err.message, vim.log.levels.WARN)
    vim.schedule(function()
      if on_done then
        on_done(err, { raw = "" })
      end
    end)
    return nil
  end

  state.update(ws, {
    activity = activity,
    error = state.NIL,
    config_path = res.config_path,
    has_config = true,
  })
  return { cfg = cfg, res = res, ws = ws }
end

local function finish_cli(op, pre, err, result, on_done, success_patch)
  local ws = pre.ws
  if err then
    local msg = first_line(err.message)
    state.update(ws, {
      activity = "idle",
      error = { op = op, message = msg ~= "" and msg or "unknown error" },
    })
    container.discover(ws, pre.cfg, function()
      notify_failure(op, msg)
      if on_done then
        on_done(err, result)
      end
    end)
    return
  end

  local patch = { activity = "idle", error = state.NIL }
  if success_patch then
    for k, v in pairs(success_patch) do
      patch[k] = v
    end
  end
  state.update(ws, patch)
  container.discover(ws, pre.cfg, function()
    config.notify("devcontainer.nvim: " .. op .. " succeeded", vim.log.levels.INFO)
    if on_done then
      on_done(nil, result)
    end
  end)
end

local function state_result(result)
  return {
    containerId = result and result.containerId or nil,
    remoteUser = result and result.remoteUser or nil,
    remoteWorkspaceFolder = result and result.remoteWorkspaceFolder or nil,
  }
end

local function run_up(op, opts, on_done)
  opts = opts or {}
  local pre = preflight(op, opts, "starting", on_done)
  if not pre then
    return nil
  end

  local ok, built = pcall(cli.up_argv, pre.ws, pre.cfg, {
    config = pre.cfg.config_file and pre.res.config_path or nil,
    remove_existing = op == "rebuild",
    no_cache = op == "rebuild" and opts.no_cache == true or false,
    extra_args = opts.extra_args,
    terminal = { columns = vim.o.columns, rows = vim.o.lines },
  })
  if not ok then
    vim.schedule(function()
      finish_cli(op, pre, { kind = "spawn", message = tostring(built) }, { raw = "" }, on_done)
    end)
    return nil
  end

  local run_opts = { cwd = pre.ws, workspace = pre.ws }
  if op == "rebuild" then
    run_opts.terminal = true
    run_opts.title = "devcontainer rebuild: " .. vim.fn.fnamemodify(pre.ws, ":t")
  end
  return cli.run(built, run_opts, function(err, result)
    if err then
      finish_cli(op, pre, err, result, on_done)
    else
      finish_cli(op, pre, nil, result, on_done, { result = state_result(result) })
    end
  end)
end

function M.up(opts, on_done)
  return run_up("up", opts, on_done)
end

function M.rebuild(opts, on_done)
  return run_up("rebuild", opts, on_done)
end

function M.build(opts, on_done)
  opts = opts or {}
  local pre = preflight("build", opts, "building", on_done)
  if not pre then
    return nil
  end

  local ok, built = pcall(cli.build_argv, pre.ws, pre.cfg, {
    config = pre.cfg.config_file and pre.res.config_path or nil,
    no_cache = opts.no_cache == true,
    extra_args = opts.extra_args,
  })
  if not ok then
    vim.schedule(function()
      finish_cli("build", pre, { kind = "spawn", message = tostring(built) }, { raw = "" }, on_done)
    end)
    return nil
  end

  return cli.run(built, {
    cwd = pre.ws,
    workspace = pre.ws,
    terminal = true,
    title = "devcontainer build: " .. vim.fn.fnamemodify(pre.ws, ":t"),
  }, function(err, result)
    if err then
      finish_cli("build", pre, err, result, on_done)
    else
      finish_cli("build", pre, nil, result, on_done)
    end
  end)
end

function M.stop(opts, on_done)
  local pre = preflight("stop", opts, "stopping", on_done)
  if not pre then
    return nil
  end
  local ws = pre.ws

  container.stop(ws, pre.cfg, function(err, info)
    if err then
      local msg = first_line(err.message)
      state.update(ws, {
        activity = "idle",
        error = { op = "stop", message = msg ~= "" and msg or "unknown error" },
      })
      notify_failure("stop", msg)
      if on_done then
        on_done(err, info)
      end
      return
    end

    if info and info.noop then
      state.update(ws, { activity = "idle", error = state.NIL })
      config.notify("devcontainer.nvim: no container for this workspace", vim.log.levels.INFO)
      if on_done then
        on_done(nil, info)
      end
      return
    end

    container.discover(ws, pre.cfg, function()
      state.update(ws, { activity = "idle", error = state.NIL })
      config.notify("devcontainer.nvim: container stopped", vim.log.levels.INFO)
      if on_done then
        on_done(nil, info)
      end
    end)
  end)
  return nil
end

return M
