local M = {}

local config = require("devcontainer.config")
local log = require("devcontainer.log")

local function cli_prefix(cfg)
  if type(cfg.cli_path) == "function" then
    local argv = cfg.cli_path()
    if type(argv) ~= "table" or #argv == 0 then
      error("devcontainer.nvim: cli_path function must return a non-empty argv list")
    end
    local out = {}
    for i, v in ipairs(argv) do
      out[i] = tostring(v)
    end
    return out
  end
  return { tostring(cfg.cli_path) }
end

M.cli_prefix = cli_prefix

local function add_docker_path(argv, cfg)
  if cfg.docker_path and cfg.docker_path ~= "docker" then
    argv[#argv + 1] = "--docker-path"
    argv[#argv + 1] = cfg.docker_path
  end
end

local function add_terminal(argv, terminal)
  if terminal and terminal.columns and terminal.rows then
    argv[#argv + 1] = "--terminal-columns"
    argv[#argv + 1] = tostring(terminal.columns)
    argv[#argv + 1] = "--terminal-rows"
    argv[#argv + 1] = tostring(terminal.rows)
  end
end

local function append_args(argv, args)
  for _, arg in ipairs(args or {}) do
    argv[#argv + 1] = tostring(arg)
  end
end

function M.up_argv(ws, cfg, opts)
  opts = opts or {}
  local argv = cli_prefix(cfg)
  argv[#argv + 1] = "up"
  add_docker_path(argv, cfg)
  argv[#argv + 1] = "--workspace-folder"
  argv[#argv + 1] = ws
  if opts.config then
    argv[#argv + 1] = "--config"
    argv[#argv + 1] = opts.config
  end
  add_terminal(argv, opts.terminal)
  if opts.remove_existing then
    argv[#argv + 1] = "--remove-existing-container"
  end
  if opts.no_cache then
    argv[#argv + 1] = "--build-no-cache"
  end
  append_args(argv, opts.extra_args or (cfg.up and cfg.up.extra_args))
  return argv
end

function M.build_argv(ws, cfg, opts)
  opts = opts or {}
  local argv = cli_prefix(cfg)
  argv[#argv + 1] = "build"
  add_docker_path(argv, cfg)
  argv[#argv + 1] = "--workspace-folder"
  argv[#argv + 1] = ws
  if opts.config then
    argv[#argv + 1] = "--config"
    argv[#argv + 1] = opts.config
  end
  if opts.no_cache then
    argv[#argv + 1] = "--no-cache"
  end
  append_args(argv, opts.extra_args or (cfg.build and cfg.build.extra_args))
  return argv
end

function M.exec_argv(ws, cfg, cmd, opts)
  opts = opts or {}
  local argv = cli_prefix(cfg)
  argv[#argv + 1] = "exec"
  add_docker_path(argv, cfg)
  argv[#argv + 1] = "--workspace-folder"
  argv[#argv + 1] = ws
  if opts.config then
    argv[#argv + 1] = "--config"
    argv[#argv + 1] = opts.config
  end
  add_terminal(argv, opts.terminal)
  append_args(argv, opts.extra_args)
  if type(cmd) == "string" then
    argv[#argv + 1] = cmd
  else
    for _, arg in ipairs(cmd or {}) do
      argv[#argv + 1] = tostring(arg)
    end
  end
  return argv
end

local function first_line(s)
  local line = tostring(s):match("^%s*([^\r\n]*)")
  return line and vim.trim(line) or ""
end

local function strip_terminal_sequences(s)
  if not s or s == "" then
    return s
  end
  s = s:gsub("\27%][^\7\27]*\7", "")
  s = s:gsub("\27%][^\27]*\27\\", "")
  s = s:gsub("\27%[[0-?]*[ -/]*[@-~]", "")
  s = s:gsub("\27[@-Z\\-_]", "")
  s = s:gsub("\r\n", "\n")
  s = s:gsub("\r", "\n")
  return s
end

local function json_error_message(json)
  if not json then
    return nil
  end
  local parts = {}
  if json.message ~= nil and tostring(json.message) ~= "" then
    parts[#parts + 1] = first_line(json.message)
  end
  if json.description ~= nil and tostring(json.description) ~= "" then
    local desc = first_line(json.description)
    if desc ~= "" and desc ~= parts[1] then
      parts[#parts + 1] = desc
    end
  end
  if #parts > 0 then
    return table.concat(parts, ": ")
  end
  return nil
end

local function last_stderr(stderr, max_lines)
  local lines = {}
  for _, line in ipairs(vim.split(stderr or "", "\n", { plain = true })) do
    local trimmed = vim.trim(line:gsub("\r$", ""))
    if trimmed ~= "" then
      lines[#lines + 1] = trimmed
    end
  end
  if #lines == 0 then
    return nil
  end
  local start = math.max(1, #lines - (max_lines or 4) + 1)
  local tail = {}
  for i = start, #lines do
    tail[#tail + 1] = lines[i]
  end
  return table.concat(tail, " | ")
end

function M.parse(stdout, stderr, code, signal)
  code = code or 0
  signal = signal or 0
  local raw = stdout or ""
  local json

  local lines = vim.split(raw, "\n", { plain = true })
  for i = #lines, 1, -1 do
    local line = lines[i]:gsub("\r$", ""):match("^%s*(.-)%s*$")
    if line ~= "" and line:sub(1, 1) == "{" then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok and type(decoded) == "table" then
        json = decoded
        break
      end
    end
  end

  local result = {
    raw = raw,
    outcome = json and json.outcome or nil,
    containerId = json and json.containerId or nil,
    remoteUser = json and json.remoteUser or nil,
    remoteWorkspaceFolder = json and json.remoteWorkspaceFolder or nil,
    message = json and json.message or nil,
    description = json and json.description or nil,
  }

  local failed = code ~= 0 or signal ~= 0
  local outcome_error = json ~= nil and json.outcome == "error"
  if failed or outcome_error then
    local msg = json_error_message(json) or last_stderr(stderr)
    if not msg then
      if signal ~= 0 then
        msg = "devcontainer CLI terminated by signal " .. tostring(signal)
      else
        msg = "devcontainer CLI exited with code " .. tostring(code)
      end
    end
    return { kind = "exit", message = msg }, result
  end

  if not json then
    local msg = "could not parse devcontainer CLI output"
    local se = last_stderr(stderr)
    if se then
      msg = msg .. ": " .. se
    end
    return { kind = "parse", message = msg }, result
  end

  return nil, result
end

function M.run(argv, opts, on_done)
  opts = opts or {}
  on_done = on_done or function() end
  local workspace = opts.workspace or opts.cwd
  local stdout = {}
  local stderr = {}
  local done = false

  local function finish(obj)
    vim.schedule(function()
      if done then
        return
      end
      done = true
      local out = table.concat(stdout)
      local errout = table.concat(stderr)
      local err, result = M.parse(out, errout, obj.code, obj.signal)
      if err and out ~= "" then
        log.push(workspace, out)
      end
      on_done(err, result or { raw = out })
    end)
  end

  if opts.terminal then
    local terminal = require("devcontainer.terminal")
    local chunks = {}
    local function finish_terminal(code)
      vim.schedule(function()
        if done then
          return
        end
        done = true
        local clean = strip_terminal_sequences(table.concat(chunks))
        local err, result = M.parse(clean, clean, code or 0, 0)
        if not err then
          terminal.close_task(workspace, true)
        end
        on_done(err, result or { raw = clean })
      end)
    end

    local job, spawn_err = terminal.spawn_task(workspace, argv, {
      cwd = opts.cwd,
      title = opts.title,
      on_output = function(text)
        chunks[#chunks + 1] = text
        local clean = strip_terminal_sequences(text)
        if clean ~= "" then
          log.push(workspace, clean)
        end
        if opts.on_output then
          pcall(opts.on_output, text)
        end
      end,
      on_exit = function(code)
        finish_terminal(code)
      end,
    })
    if not job then
      local msg = tostring(spawn_err)
      if not msg:match("ENOENT") and not msg:match("no such file") then
        msg = "failed to start devcontainer CLI: " .. msg
      end
      vim.schedule(function()
        if done then
          return
        end
        done = true
        log.push(workspace, msg)
        on_done({ kind = "spawn", message = msg }, { raw = "" })
      end)
      return nil
    end

    return {
      pid = job,
      kill = function(_, signal)
        pcall(vim.fn.jobstop, job)
      end,
    }
  end

  local system_opts = {
    text = true,
    stdout = function(_, data)
      if data then
        stdout[#stdout + 1] = data
      end
    end,
    stderr = function(_, data)
      if data then
        stderr[#stderr + 1] = data
        log.push(workspace, data)
        if opts.on_output then
          vim.schedule(function()
            pcall(opts.on_output, data)
          end)
        end
      end
    end,
  }
  if opts.cwd then
    system_opts.cwd = opts.cwd
  end

  local ok, handle = pcall(vim.system, argv, system_opts, function(obj)
    finish(obj)
  end)
  if not ok then
    vim.schedule(function()
      if done then
        return
      end
      done = true
      local msg = tostring(handle)
      if not msg:match("ENOENT") and not msg:match("no such file") then
        msg = "failed to start devcontainer CLI: " .. msg
      end
      log.push(workspace, msg)
      on_done({ kind = "spawn", message = msg }, { raw = "" })
    end)
    return nil
  end

  return {
    pid = handle.pid,
    kill = function(_, signal)
      pcall(handle.kill, handle, signal or 15)
    end,
  }
end

local check_cache = {}
local check_pending = {}

local function check_key(cfg)
  if type(cfg.cli_path) == "function" then
    return "fn:" .. tostring(cfg.cli_path)
  end
  return "str:" .. tostring(cfg.cli_path)
end

function M.check(cb)
  local cfg = config.get()
  local key = check_key(cfg)
  if check_cache[key] then
    if cb then
      cb(check_cache[key])
    end
    return check_cache[key]
  end
  if check_pending[key] then
    if cb then
      table.insert(check_pending[key], cb)
    end
    return nil
  end

  local ok_prefix, prefix = pcall(cli_prefix, cfg)
  if not ok_prefix then
    local res = { ok = false, error = tostring(prefix) }
    check_cache[key] = res
    if cb then
      cb(res)
    end
    return res
  end

  local argv = prefix
  argv[#argv + 1] = "--version"
  check_pending[key] = {}
  if cb then
    table.insert(check_pending[key], cb)
  end

  local function finish(res)
    vim.schedule(function()
      check_cache[key] = res
      local cbs = check_pending[key] or {}
      check_pending[key] = nil
      for _, fn in ipairs(cbs) do
        fn(res)
      end
    end)
  end

  local ok, handle = pcall(vim.system, argv, { text = true }, function(obj)
    local version = vim.trim(obj.stdout or "")
    if version == "" then
      version = vim.trim(obj.stderr or "")
    end
    if obj.code == 0 then
      finish({ ok = true, version = version })
    else
      local err = vim.trim(obj.stderr or "")
      if err == "" then
        err = "exited with code " .. tostring(obj.code)
      end
      finish({ ok = false, error = err })
    end
  end)
  if not ok then
    finish({ ok = false, error = tostring(handle) })
  end
  return nil
end

function M.reset_check()
  check_cache = {}
  check_pending = {}
end

return M
