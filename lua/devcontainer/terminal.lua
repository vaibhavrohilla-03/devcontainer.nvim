local M = {}

local config = require("devcontainer.config")
local cli = require("devcontainer.cli")
local state = require("devcontainer.state")

local terminals = {}
local tasks = {}

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function border_margin(border)
  if border == nil or border == false or border == "none" then
    return 0
  end
  return 2
end

local function max_float_dims(termcfg)
  local margin = border_margin(termcfg.border)
  return math.max(1, vim.o.columns - margin - 2), math.max(1, vim.o.lines - margin - 2)
end

local function compute_float(t, termcfg)
  local cols, lines = vim.o.columns, vim.o.lines
  local maxw, maxh = max_float_dims(termcfg)
  local sw, sh
  if type(t.saved_size) == "table" then
    sw, sh = t.saved_size.width, t.saved_size.height
  else
    local size = termcfg.size
    if size <= 1 then
      sw = math.floor(cols * size)
      sh = math.floor(lines * size)
    else
      sw = math.floor(size)
      sh = math.floor(size)
    end
  end
  local w = clamp(math.floor(sw or cols), 1, maxw)
  local h = clamp(math.floor(sh or lines), 1, maxh)
  local row, col
  if type(termcfg.row) == "number" then
    row = math.floor(lines * termcfg.row)
  else
    row = math.floor((lines - h) / 2)
  end
  if type(termcfg.col) == "number" then
    col = math.floor(cols * termcfg.col)
  else
    col = math.floor((cols - w) / 2)
  end
  row = clamp(row, 0, math.max(0, lines - h - 2))
  col = clamp(col, 0, math.max(0, cols - w - 2))
  return w, h, row, col
end

local function config_dimension(size, total)
  local v
  if size <= 1 then
    v = math.floor(total * size)
  else
    v = math.floor(size)
  end
  return math.max(1, v)
end

local function find_window(t)
  if t.winid and vim.api.nvim_win_is_valid(t.winid) then
    if t.bufnr and vim.api.nvim_win_get_buf(t.winid) == t.bufnr then
      return t.winid
    end
  end
  if t.bufnr and vim.api.nvim_buf_is_valid(t.bufnr) then
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(win) == t.bufnr then
        t.winid = win
        return win
      end
    end
  end
  t.winid = nil
  return nil
end

local function remember_size(t, win)
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  if t.layout == "float" then
    local ok, wc = pcall(vim.api.nvim_win_get_config, win)
    if ok and wc and wc.relative and wc.relative ~= "" then
      t.saved_size = { width = wc.width, height = wc.height }
    end
  elseif t.layout == "vertical" then
    t.saved_size = vim.api.nvim_win_get_width(win)
  elseif t.layout == "horizontal" then
    t.saved_size = vim.api.nvim_win_get_height(win)
  end
end

local function open_window(ws, t, buf, termcfg, default_title)
  local layout = termcfg.layout
  if t.layout ~= layout then
    t.layout = layout
    t.saved_size = nil
  end

  local win
  if layout == "float" then
    local w, h, row, col = compute_float(t, termcfg)
    local border = termcfg.border or "none"
    local opts = {
      relative = "editor",
      width = w,
      height = h,
      row = row,
      col = col,
      style = "minimal",
      border = border,
    }
    local title = termcfg.title
    if title == nil then
      title = default_title or ("devcontainer: " .. vim.fn.fnamemodify(ws, ":t"))
    end
    if title and border ~= "none" then
      opts.title = tostring(title)
      opts.title_pos = "center"
    end
    win = vim.api.nvim_open_win(buf, true, opts)
  elseif layout == "vertical" then
    local total = vim.o.columns
    local maxd = math.max(1, total - 1)
    local width
    if type(t.saved_size) == "number" then
      width = clamp(math.floor(t.saved_size), 1, maxd)
    else
      width = clamp(config_dimension(termcfg.size, total), 1, maxd)
    end
    vim.cmd("botright vsplit")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    vim.api.nvim_win_set_width(win, width)
  else
    local total = vim.o.lines
    local maxd = math.max(1, total - 2)
    local height
    if type(t.saved_size) == "number" then
      height = clamp(math.floor(t.saved_size), 1, maxd)
    else
      height = clamp(config_dimension(termcfg.size, total), 1, maxd)
    end
    vim.cmd("botright split")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    vim.api.nvim_win_set_height(win, height)
  end
  vim.wo[win].winblend = termcfg.winblend or 0
  t.winid = win
  return win
end

local function set_buffer_keymaps(ws, buf, termcfg, close_fn)
  vim.b[buf].devcontainer_workspace = ws
  vim.keymap.set("t", "<Esc>", "<C-\\><C-n>", {
    buffer = buf,
    desc = "Exit terminal mode",
  })
  local close_key = termcfg.keymaps and termcfg.keymaps.close
  if type(close_key) == "string" and close_key ~= "" then
    local close = close_fn or function()
      M.close(ws)
    end
    vim.keymap.set("n", close_key, close, {
      buffer = buf,
      nowait = true,
      silent = true,
      desc = "Close devcontainer shell window",
    })
  end
end

local function focus_and_insert(win, termcfg)
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_current_win(win)
  end
  if termcfg.start_insert then
    pcall(vim.cmd, "startinsert")
  end
end

local function cleanup_terminal(t)
  if not t then
    return
  end
  local win = find_window(t)
  if win then
    pcall(vim.api.nvim_win_close, win, true)
  end
  if t.bufnr and vim.api.nvim_buf_is_valid(t.bufnr) then
    pcall(vim.api.nvim_buf_delete, t.bufnr, { force = true })
  end
  t.winid = nil
  t.bufnr = nil
  t.job_id = nil
  t.alive = false
end

local function shell_argv(ws, cfg, snap)
  local cmd
  if type(cfg.terminal.shell) == "table" then
    cmd = cfg.terminal.shell
  else
    cmd = { cfg.terminal.shell }
  end
  return cli.exec_argv(ws, cfg, cmd, {
    config = cfg.config_file and snap.config_path or nil,
    terminal = { columns = vim.o.columns, rows = vim.o.lines },
  })
end

function M.open(ws)
  local cfg = config.get()
  local snap = state.get(ws)
  if snap.container.state ~= "running" then
    config.notify("devcontainer.nvim: container not running — run :DevcontainerUp", vim.log.levels.WARN)
    return nil
  end

  local t = terminals[ws]
  if t and t.alive and t.bufnr and vim.api.nvim_buf_is_valid(t.bufnr) then
    local win = find_window(t)
    if not win then
      win = open_window(ws, t, t.bufnr, cfg.terminal)
    end
    focus_and_insert(win, cfg.terminal)
    return win
  end

  if t then
    cleanup_terminal(t)
  else
    t = {}
    terminals[ws] = t
  end

  local ok_argv, argv = pcall(shell_argv, ws, cfg, snap)
  if not ok_argv then
    config.notify(
      "devcontainer.nvim: failed to build shell command: " .. tostring(argv),
      vim.log.levels.ERROR
    )
    return nil
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  t.bufnr = buf
  vim.b[buf].devcontainer_workspace = ws

  local win = open_window(ws, t, buf, cfg.terminal)
  t.winid = win
  set_buffer_keymaps(ws, buf, cfg.terminal)

  local ok, job = pcall(vim.fn.jobstart, argv, {
    term = true,
    cwd = ws,
    on_exit = function(job_id, code)
      vim.schedule(function()
        local cur = terminals[ws]
        if not cur or cur.job_id ~= job_id then
          return
        end
        cur.job_id = nil
        cur.alive = false
        local termcfg = config.get().terminal
        if termcfg.auto_close then
          local w = find_window(cur)
          if w then
            remember_size(cur, w)
            pcall(vim.api.nvim_win_close, w, true)
          end
          if cur.bufnr and vim.api.nvim_buf_is_valid(cur.bufnr) then
            pcall(vim.api.nvim_buf_delete, cur.bufnr, { force = true })
          end
          cur.winid = nil
          cur.bufnr = nil
        end
        if code ~= 0 then
          config.notify(
            "devcontainer.nvim: shell exited with code " .. tostring(code) .. " (check terminal.shell)",
            vim.log.levels.WARN
          )
        end
        pcall(vim.api.nvim_exec_autocmds, "User", {
          pattern = "DevcontainerShellExit",
          modeline = false,
          data = { workspace = ws },
        })
      end)
    end,
  })

  if not ok or type(job) ~= "number" or job <= 0 then
    t.job_id = nil
    t.alive = false
    t.bufnr = nil
    t.winid = nil
    pcall(vim.api.nvim_win_close, win, true)
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    local shell_name = type(cfg.terminal.shell) == "string" and (" '" .. cfg.terminal.shell .. "'") or ""
    config.notify(
      "devcontainer.nvim: failed to start shell" .. shell_name .. "; check terminal.shell or :checkhealth devcontainer",
      vim.log.levels.ERROR
    )
    return nil
  end

  t.job_id = job
  t.alive = true
  focus_and_insert(win, cfg.terminal)
  return win
end

function M.close(ws)
  local t = terminals[ws]
  if not t then
    return false
  end
  local win = find_window(t)
  if not win then
    return false
  end
  remember_size(t, win)
  local ok = pcall(vim.api.nvim_win_close, win, true)
  if ok then
    t.winid = nil
  end
  return ok
end

function M.toggle(ws)
  local t = terminals[ws]
  if t and t.alive and t.bufnr and vim.api.nvim_buf_is_valid(t.bufnr) then
    local win = find_window(t)
    if win then
      M.close(ws)
      return false
    end
  end
  return M.open(ws) ~= nil
end

local RESIZE_DELTA = {
  left = { -1, 0 },
  right = { 1, 0 },
  up = { 0, -1 },
  down = { 0, 1 },
}

local function resize_terminal(t, direction, step, termcfg)
  local delta = RESIZE_DELTA[direction]
  if not delta or not t then
    return
  end
  local win = find_window(t)
  if not win then
    return
  end
  termcfg = termcfg or config.get().terminal
  step = step or termcfg.resize_step or 2
  local dw, dh = delta[1] * step, delta[2] * step

  if t.layout == "float" then
    local wc = vim.api.nvim_win_get_config(win)
    local maxw, maxh = max_float_dims(termcfg)
    local nw = clamp(math.floor((wc.width or 1) + dw), 1, maxw)
    local nh = clamp(math.floor((wc.height or 1) + dh), 1, maxh)
    local row = clamp(math.floor(wc.row or 0), 0, math.max(0, vim.o.lines - nh - 2))
    local col = clamp(math.floor(wc.col or 0), 0, math.max(0, vim.o.columns - nw - 2))
    vim.api.nvim_win_set_config(win, {
      relative = "editor",
      width = nw,
      height = nh,
      row = row,
      col = col,
    })
    t.saved_size = { width = nw, height = nh }
  elseif t.layout == "vertical" then
    if dw ~= 0 then
      local maxd = math.max(1, vim.o.columns - 1)
      local nw = clamp(vim.api.nvim_win_get_width(win) + dw, 1, maxd)
      vim.api.nvim_win_set_width(win, nw)
      t.saved_size = nw
    end
  elseif t.layout == "horizontal" then
    if dh ~= 0 then
      local maxd = math.max(1, vim.o.lines - 2)
      local nh = clamp(vim.api.nvim_win_get_height(win) + dh, 1, maxd)
      vim.api.nvim_win_set_height(win, nh)
      t.saved_size = nh
    end
  end
end

function M.resize(ws, direction, step)
  resize_terminal(terminals[ws], direction, step, config.get().terminal)
end

local function entry_for_buf(buf)
  for ws, t in pairs(terminals) do
    if t.bufnr == buf then
      return ws, t
    end
  end
  for ws, t in pairs(tasks) do
    if t.bufnr == buf then
      return ws, t
    end
  end
end

function M.spawn_task(ws, argv, opts)
  opts = opts or {}
  local termcfg = config.get().terminal
  local t = tasks[ws]
  if t then
    cleanup_terminal(t)
  else
    t = {}
    tasks[ws] = t
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.b[buf].devcontainer_workspace = ws
  t.bufnr = buf

  local win = open_window(ws, t, buf, termcfg, opts.title)
  t.winid = win
  set_buffer_keymaps(ws, buf, termcfg, function()
    M.close_task(ws)
  end)

  local ok, job = pcall(vim.fn.jobstart, argv, {
    term = true,
    cwd = opts.cwd or ws,
    on_stdout = function(_, data)
      if data and opts.on_output then
        pcall(opts.on_output, table.concat(data, "\n"))
      end
    end,
    on_exit = function(job_id, code, event)
      vim.schedule(function()
        local cur = tasks[ws]
        if not cur or cur.job_id ~= job_id then
          return
        end
        cur.job_id = nil
        cur.alive = false
        if opts.on_exit then
          pcall(opts.on_exit, code, event)
        end
      end)
    end,
  })
  if not ok or type(job) ~= "number" or job <= 0 then
    local msg = ok and ("jobstart returned " .. tostring(job)) or tostring(job)
    M.close_task(ws, true)
    return nil, msg
  end

  t.job_id = job
  t.alive = true
  if vim.api.nvim_win_is_valid(win) and vim.api.nvim_get_current_win() ~= win then
    pcall(vim.api.nvim_set_current_win, win)
  end
  return job
end

function M.close_task(ws, discard)
  local t = tasks[ws]
  if not t then
    return false
  end
  local win = find_window(t)
  if win then
    remember_size(t, win)
    pcall(vim.api.nvim_win_close, win, true)
    t.winid = nil
  end
  if discard or not t.alive then
    if t.bufnr and vim.api.nvim_buf_is_valid(t.bufnr) then
      pcall(vim.api.nvim_buf_delete, t.bufnr, { force = true })
    end
    t.bufnr = nil
    t.winid = nil
    if discard and t.job_id then
      pcall(vim.fn.jobstop, t.job_id)
      t.job_id = nil
      t.alive = false
    end
    if not discard then
      t.job_id = nil
    end
  end
  return win ~= nil or discard
end

local did_setup = false

function M.setup()
  if did_setup then
    return
  end
  did_setup = true

  local group = vim.api.nvim_create_augroup("devcontainer_terminal", { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      local cfg = config.get()
      for _, group in ipairs({ terminals, tasks }) do
        for _, t in pairs(group) do
          if t.layout == "float" then
            local win = find_window(t)
            if win then
              local ok, wc = pcall(vim.api.nvim_win_get_config, win)
              if ok and wc and wc.relative and wc.relative ~= "" then
                local w, h, row, col = compute_float(t, cfg.terminal)
                pcall(vim.api.nvim_win_set_config, win, {
                  relative = "editor",
                  width = w,
                  height = h,
                  row = row,
                  col = col,
                })
              end
            end
          end
        end
      end
    end,
  })

  for direction in pairs(RESIZE_DELTA) do
    vim.keymap.set("n", "<Plug>(devcontainer-resize-" .. direction .. ")", function()
      local _, t = entry_for_buf(vim.api.nvim_get_current_buf())
      if t then
        resize_terminal(t, direction, nil, config.get().terminal)
      end
    end, { desc = "Resize devcontainer terminal " .. direction })
  end
end

M.setup()

return M
