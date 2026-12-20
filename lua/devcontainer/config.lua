local M = {}

M.defaults = {
  cli_path = "devcontainer",
  docker_path = "docker",
  config_file = nil,
  workspace_folder = nil,
  up = { extra_args = {} },
  build = { extra_args = {} },
  terminal = {
    layout = "float",
    size = 0.8,
    border = "rounded",
    title = nil,
    winblend = 0,
    row = nil,
    col = nil,
    auto_close = true,
    start_insert = true,
    shell = "bash",
    resize_step = 2,
    keymaps = { close = "<C-q>" },
  },
  stop = { timeout = 10 },
  statusline = {
    label = "dc",
    logo = "",
    icons = {
      running = "●",
      stopped = "○",
      building = "◐",
      starting = "◐",
      stopping = "◐",
      error = "✗",
      no_config = "·",
      unknown = "?",
    },
    format = nil,
    highlights = {},
  },
  refresh = { poll_interval = 0 },
  notify = nil,
  log_level = "info",
}

local STATUS_GROUPS = {
  no_config = "NoConfig",
  stopped = "Stopped",
  running = "Running",
  building = "Building",
  starting = "Starting",
  stopping = "Stopping",
  error = "Error",
  unknown = "Unknown",
}

local DEFAULT_LINKS = {
  NoConfig = "Comment",
  Stopped = "DiagnosticWarn",
  Running = "DiagnosticOk",
  Building = "DiagnosticInfo",
  Starting = "DiagnosticInfo",
  Stopping = "DiagnosticInfo",
  Error = "DiagnosticError",
  Unknown = "Comment",
}

local function is_array(t)
  local count = 0
  for k in pairs(t) do
    if type(k) ~= "number" then
      return false
    end
    count = count + 1
  end
  return count > 0 and count == #t
end

local function merge(base, override)
  local out = vim.deepcopy(base)
  for k, v in pairs(override) do
    if type(v) == "table" and not is_array(v) and type(out[k]) == "table" and not is_array(out[k]) then
      out[k] = merge(out[k], v)
    else
      out[k] = vim.deepcopy(v)
    end
  end
  return out
end

local function validate(cfg)
  if type(cfg.cli_path) ~= "string" and type(cfg.cli_path) ~= "function" then
    error("devcontainer.nvim: cli_path must be a string or function returning an argv list")
  end
  if type(cfg.docker_path) ~= "string" or cfg.docker_path == "" then
    error("devcontainer.nvim: docker_path must be a non-empty string")
  end
  if cfg.workspace_folder ~= nil and type(cfg.workspace_folder) ~= "function" then
    error("devcontainer.nvim: workspace_folder must be a function")
  end
  if cfg.notify ~= nil and type(cfg.notify) ~= "function" then
    error("devcontainer.nvim: notify must be a function")
  end

  local t = cfg.terminal
  if t.layout ~= "float" and t.layout ~= "vertical" and t.layout ~= "horizontal" then
    error("devcontainer.nvim: terminal.layout must be 'float', 'vertical', or 'horizontal'")
  end
  local size = t.size
  if type(size) ~= "number" or size <= 0 or (size > 1 and math.floor(size) ~= size) then
    error("devcontainer.nvim: terminal.size must be a fraction (0 < size <= 1) or a positive integer")
  end
  if type(t.resize_step) ~= "number" or t.resize_step <= 0 then
    error("devcontainer.nvim: terminal.resize_step must be a positive number")
  end
  if t.keymaps ~= nil and type(t.keymaps) ~= "table" then
    error("devcontainer.nvim: terminal.keymaps must be a table")
  end
  if t.shell == nil or (type(t.shell) ~= "string" and type(t.shell) ~= "table") then
    error("devcontainer.nvim: terminal.shell must be a string or argv list")
  end
  if cfg.refresh and (type(cfg.refresh.poll_interval) ~= "number" or cfg.refresh.poll_interval < 0) then
    error("devcontainer.nvim: refresh.poll_interval must be a non-negative number")
  end
  if cfg.statusline and cfg.statusline.format ~= nil and type(cfg.statusline.format) ~= "function" then
    error("devcontainer.nvim: statusline.format must be a function")
  end
end

function M.apply_highlights(cfg)
  local overrides = (cfg.statusline and cfg.statusline.highlights) or {}
  for kind, suffix in pairs(STATUS_GROUPS) do
    local spec = overrides[kind]
    if spec == nil then
      spec = { link = DEFAULT_LINKS[suffix] }
    end
    vim.api.nvim_set_hl(0, "DevcontainerStatus" .. suffix, spec)
  end
end

local current

function M.get()
  if not current then
    current = vim.deepcopy(M.defaults)
    M.apply_highlights(current)
  end
  return current
end

function M.setup(opts)
  if opts ~= nil and type(opts) ~= "table" then
    error("devcontainer.nvim: setup() expects a table")
  end
  local merged = merge(M.defaults, opts or {})
  -- An explicit keymaps table replaces the default so {} disables close.
  if type(opts) == "table" and type(opts.terminal) == "table" and opts.terminal.keymaps ~= nil then
    merged.terminal.keymaps = vim.deepcopy(opts.terminal.keymaps)
  end
  validate(merged)
  current = merged
  M.apply_highlights(current)
  return current
end

function M.notify(msg, level)
  local cfg = M.get()
  level = level or vim.log.levels.INFO
  if type(cfg.notify) == "function" then
    cfg.notify(msg, level)
  else
    vim.notify(msg, level)
  end
end

return M
