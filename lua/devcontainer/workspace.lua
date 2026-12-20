local M = {}

local uv = vim.uv or vim.loop
local config = require("devcontainer.config")

local function join(dir, rel)
  if dir == "/" then
    return "/" .. rel
  end
  return dir .. "/" .. rel
end

local function normalize(path)
  return vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
end

local function canonical_dir(path)
  path = normalize(path)
  local real = uv.fs_realpath(path)
  if real then
    return real
  end
  return path
end

local function existing_dir(path)
  local p = normalize(path)
  while p do
    local real = uv.fs_realpath(p)
    if real then
      return real
    end
    local parent = vim.fs.dirname(p)
    if not parent or parent == p then
      break
    end
    p = parent
  end
  return p or "/"
end

local function first_config_at(root)
  local nested = join(root, ".devcontainer/devcontainer.json")
  if uv.fs_stat(nested) then
    return nested
  end
  local flat = join(root, ".devcontainer.json")
  if uv.fs_stat(flat) then
    return flat
  end
  return nil
end

local function find_config_up(start)
  local dir = start
  while true do
    local nested = join(dir, ".devcontainer/devcontainer.json")
    if uv.fs_stat(nested) then
      return dir, ".devcontainer/devcontainer.json"
    end
    local flat = join(dir, ".devcontainer.json")
    if uv.fs_stat(flat) then
      return dir, ".devcontainer.json"
    end
    local parent = vim.fs.dirname(dir)
    if not parent or parent == dir then
      break
    end
    dir = parent
  end
end

local function context(ctx)
  local cwd
  local bufnr
  local explicit_buf = false

  if type(ctx) == "number" then
    bufnr = ctx
    explicit_buf = true
  elseif type(ctx) == "table" then
    cwd = ctx.cwd
    if ctx.winid and vim.api.nvim_win_is_valid(ctx.winid) then
      bufnr = ctx.bufnr or vim.api.nvim_win_get_buf(ctx.winid)
      explicit_buf = true
    elseif ctx.bufnr then
      bufnr = ctx.bufnr
      explicit_buf = true
    elseif not cwd then
      bufnr = vim.api.nvim_get_current_buf()
      explicit_buf = true
    end
  else
    bufnr = vim.api.nvim_get_current_buf()
    explicit_buf = true
  end

  cwd = vim.fn.fnamemodify(cwd or vim.fn.getcwd(), ":p")
  return bufnr, cwd, explicit_buf
end

local function terminal_workspace(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local ws = vim.b[bufnr].devcontainer_workspace
  if type(ws) == "string" and ws ~= "" then
    return ws
  end
  return nil
end

local function buffer_dir(bufnr)
  local ws = terminal_workspace(bufnr)
  if ws then
    return ws
  end
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  if vim.bo[bufnr].buftype ~= "" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return nil
  end
  return vim.fn.fnamemodify(name, ":p:h")
end

local function resolve_explicit_config(cfg, cwd, override_root)
  local cf = cfg.config_file
  local full
  if vim.startswith(cf, "/") then
    full = normalize(cf)
  elseif override_root then
    full = normalize(join(override_root, cf))
  else
    full = normalize(join(cwd, cf))
  end

  local root
  if override_root then
    root = override_root
  else
    local found
    local p = vim.fs.dirname(full)
    while p do
      if vim.fs.basename(p) == ".devcontainer" then
        found = p
        break
      end
      local parent = vim.fs.dirname(p)
      if not parent or parent == p then
        break
      end
      p = parent
    end
    if found then
      root = canonical_dir(vim.fs.dirname(found))
    else
      root = canonical_dir(cwd)
    end
  end

  local real = uv.fs_realpath(full)
  if real then
    full = real
  end
  return {
    root = root,
    config_path = full,
    has_config = true,
    explicit = true,
  }
end

function M.resolve(ctx)
  local cfg = config.get()
  local bufnr, cwd, explicit_buf = context(ctx)
  if explicit_buf then
    local ws = terminal_workspace(bufnr)
    if ws then
      cwd = ws
    end
  end

  if type(cfg.workspace_folder) == "function" then
    local override = cfg.workspace_folder({
      bufnr = bufnr,
      winid = vim.api.nvim_get_current_win(),
      cwd = cwd,
    })
    if type(override) ~= "string" or override == "" then
      error("devcontainer.nvim: workspace_folder must return a path string")
    end
    local root = canonical_dir(override)
    if cfg.config_file then
      return resolve_explicit_config(cfg, cwd, root)
    end
    local cfgpath = first_config_at(root)
    return {
      root = root,
      config_path = cfgpath,
      has_config = cfgpath ~= nil,
      explicit = false,
    }
  end

  if cfg.config_file then
    return resolve_explicit_config(cfg, cwd, nil)
  end

  local start
  local bdir = explicit_buf and buffer_dir(bufnr) or nil
  if bdir then
    start = existing_dir(bdir)
  else
    start = existing_dir(cwd)
  end

  local found_dir, rel = find_config_up(start)
  if found_dir then
    local root = canonical_dir(found_dir)
    local cfgpath = join(root, rel)
    cfgpath = uv.fs_realpath(cfgpath) or cfgpath
    return {
      root = root,
      config_path = cfgpath,
      has_config = true,
      explicit = false,
    }
  end

  return {
    root = canonical_dir(start),
    config_path = nil,
    has_config = false,
    explicit = false,
  }
end

function M.root(ctx)
  return M.resolve(ctx).root
end

function M.config(ctx)
  local res = M.resolve(ctx)
  return res.config_path, res.has_config
end

return M
