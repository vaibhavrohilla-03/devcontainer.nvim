local M = {}

local config = require("devcontainer.config")
local state = require("devcontainer.state")
local workspace = require("devcontainer.workspace")

local uv = vim.uv or vim.loop

local FRAMES = { "◐", "◓", "◑", "◒" }
local SUFFIX = {
  no_config = "NoConfig",
  stopped = "Stopped",
  running = "Running",
  building = "Building",
  starting = "Starting",
  stopping = "Stopping",
  error = "Error",
  unknown = "Unknown",
}

local spinner_index = 0
local timer
local listener_installed = false

local function stop_timer()
  if timer and timer:is_active() then
    timer:stop()
  end
  spinner_index = 0
end

local function sync_timer()
  if state.any_activity() then
    if not timer then
      timer = uv.new_timer()
    end
    if not timer:is_active() then
      timer:start(120, 120, function()
        vim.schedule(function()
          if not state.any_activity() then
            stop_timer()
            pcall(vim.cmd, "redrawstatus")
            return
          end
          spinner_index = (spinner_index + 1) % #FRAMES
          pcall(vim.cmd, "redrawstatus")
        end)
      end)
    end
  else
    stop_timer()
  end
end

local function ensure_listener()
  if listener_installed then
    return
  end
  listener_installed = true
  local group = vim.api.nvim_create_augroup("devcontainer_statusline", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "DevcontainerStateChanged",
    callback = function()
      sync_timer()
      vim.schedule(function()
        pcall(vim.cmd, "redrawstatus")
      end)
    end,
  })
end

local function snapshot_for(opts)
  if type(opts) == "table" and type(opts.workspace) == "string" then
    return state.get(opts.workspace)
  end
  local ctx
  if type(opts) == "table" then
    if opts.bufnr then
      ctx = opts.bufnr
    elseif opts.winid then
      ctx = { winid = opts.winid }
    else
      ctx = opts
    end
  elseif type(opts) == "number" then
    ctx = opts
  end
  local res = workspace.resolve(ctx)
  return state.get(res.root, res)
end

local function classify(snap)
  if not snap.has_config then
    return "no_config"
  end
  if snap.activity ~= "idle" then
    return snap.activity
  end
  if snap.error ~= nil then
    return "error"
  end
  local cstate = snap.container and snap.container.state or "unknown"
  if cstate == "running" then
    return "running"
  end
  if cstate == "unknown" then
    return "unknown"
  end
  return "stopped"
end

function M.component(opts)
  ensure_listener()
  sync_timer()

  local snap = snapshot_for(opts)
  local kind = classify(snap)
  local cfg = config.get()
  local sl = cfg.statusline or {}
  local icons = sl.icons or {}
  local label = sl.label or ""
  local logo = sl.logo
  if logo == nil then
    logo = config.defaults.statusline.logo
  end
  logo = tostring(logo)
  local icon = icons[kind]

  if kind == "building" or kind == "starting" or kind == "stopping" then
    if icon == config.defaults.statusline.icons[kind] then
      icon = FRAMES[spinner_index + 1]
    end
  end

  icon = icon or ""
  label = tostring(label)
  local hl = "DevcontainerStatus" .. (SUFFIX[kind] or "Unknown")
  local defaults = {
    kind = kind,
    state = kind,
    icon = tostring(icon),
    label = label,
    logo = logo,
    highlight = hl,
  }
  defaults.text = defaults.icon .. " " .. defaults.label
  if logo ~= "" then
    defaults.text = logo .. " " .. defaults.text
  end

  local text = defaults.text
  if type(sl.format) == "function" then
    local custom = sl.format(snap, defaults)
    if custom ~= nil then
      text = tostring(custom)
    end
  end

  return {
    text = text,
    hl = hl,
    state = kind,
  }
end

function M.render(opts)
  local comp = M.component(opts)
  local escaped = comp.text:gsub("%%", "%%%%")
  return "%#" .. comp.hl .. "#" .. escaped .. "%*"
end

return M
