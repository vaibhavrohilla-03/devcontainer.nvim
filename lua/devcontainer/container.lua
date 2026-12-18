local M = {}

local state = require("devcontainer.state")
local log = require("devcontainer.log")

local generations = {}

local function docker_bin(cfg)
  return (cfg and cfg.docker_path) or "docker"
end

function M.discover_argv(ws, cfg)
  return {
    docker_bin(cfg),
    "ps",
    "-a",
    "--filter",
    "label=devcontainer.local_folder=" .. ws,
    "--format",
    '{{.ID}}\\t{{.State}}\\t{{.Label "devcontainer.config_file"}}',
  }
end

function M.stop_argv(id, cfg)
  local timeout = (cfg and cfg.stop and cfg.stop.timeout) or 10
  return {
    docker_bin(cfg),
    "stop",
    "-t",
    tostring(timeout),
    id,
  }
end

function M.parse_rows(output)
  local rows = {}
  for line in (output or ""):gmatch("[^\r\n]+") do
    local id, st, cfgpath = line:match("^(%S+)\t([^\t]+)\t?(.*)$")
    if not id then
      id, st, cfgpath = line:match("^(%S+)%s+(%S+)%s*(.*)$")
    end
    if id then
      rows[#rows + 1] = {
        id = id,
        state = vim.trim(st),
        config_file = (cfgpath and cfgpath ~= "" and vim.trim(cfgpath) ~= "") and vim.trim(cfgpath) or nil,
      }
    end
  end
  return rows
end

function M.select_row(rows, config_path)
  local candidates = {}
  for _, row in ipairs(rows) do
    if not config_path or row.config_file == config_path then
      candidates[#candidates + 1] = row
    end
  end
  local chosen
  for _, row in ipairs(candidates) do
    if row.state == "running" then
      chosen = row
      break
    end
  end
  chosen = chosen or candidates[1]
  if not chosen then
    return nil
  end
  return {
    id = chosen.id,
    state = chosen.state == "running" and "running" or "stopped",
    config_file = chosen.config_file,
    raw_state = chosen.state,
  }
end

function M.parse(output, config_path)
  local rows = M.parse_rows(output)
  return M.select_row(rows, config_path), rows
end

local function run_docker(argv, ws, cb)
  local function report(err, stdout, stderr, obj)
    vim.schedule(function()
      cb(err, stdout, stderr, obj)
    end)
  end

  local ok, handle = pcall(vim.system, argv, { text = true }, function(obj)
    if obj.code ~= 0 then
      local errout = obj.stderr or ""
      local msg = vim.trim(errout)
      if msg == "" then
        msg = "docker exited with code " .. tostring(obj.code)
      end
      if errout ~= "" then
        log.push(ws, errout)
      end
      report({ kind = "exit", message = msg }, obj.stdout or "", errout, obj)
    else
      report(nil, obj.stdout or "", obj.stderr or "", obj)
    end
  end)
  if not ok then
    local msg = tostring(handle)
    log.push(ws, msg)
    report({ kind = "spawn", message = msg }, "", "", nil)
    return nil
  end
  return handle
end

function M.discover(ws, cfg, cb)
  local generation = (generations[ws] or 0) + 1
  generations[ws] = generation
  local function apply(patch)
    if generations[ws] == generation then
      state.update(ws, patch)
    end
  end

  run_docker(M.discover_argv(ws, cfg), ws, function(err, stdout)
    if err then
      apply({ container = { state = "unknown", id = nil } })
      if cb then
        cb(err, nil)
      end
      return
    end
    local snap = state.get(ws)
    local row = M.select_row(M.parse_rows(stdout), snap.config_path)
    if row then
      apply({ container = { state = row.state, id = row.id } })
    else
      apply({ container = { state = "stopped", id = nil } })
    end
    if cb then
      cb(nil, row)
    end
  end)
end

local function stop_id(ws, cfg, id, cb)
  run_docker(M.stop_argv(id, cfg), ws, function(err)
    if err then
      cb(err)
      return
    end
    cb(nil, { id = id })
  end)
end

function M.stop(ws, cfg, cb)
  cb = cb or function() end
  local snap = state.get(ws)
  if snap.container and snap.container.id then
    stop_id(ws, cfg, snap.container.id, cb)
    return
  end
  M.discover(ws, cfg, function(err, row)
    if err then
      cb(err)
      return
    end
    if not row then
      cb(nil, { noop = true })
      return
    end
    stop_id(ws, cfg, row.id, cb)
  end)
end

return M
