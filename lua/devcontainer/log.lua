local M = {}

local MAX_BYTES = 200 * 1024
local logs = {}
local buffers = {}

local function key(ws)
  return ws or "global"
end

function M.push(ws, chunk)
  if chunk == nil or chunk == "" then
    return
  end
  local k = key(ws)
  local data = (logs[k] or "") .. tostring(chunk)
  if #data > MAX_BYTES then
    data = data:sub(-MAX_BYTES)
  end
  logs[k] = data
end

function M.get(ws)
  return logs[key(ws)] or ""
end

local function render(ws)
  local data = M.get(ws)
  local lines = { "-- devcontainer logs: " .. (ws or "global") .. " --" }
  if data == "" then
    lines[#lines + 1] = "(no logs)"
  else
    vim.list_extend(lines, vim.split(data, "\n", { plain = true }))
  end
  return lines
end

function M.open(ws)
  local buf = buffers[key(ws)]
  if buf and not (vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf)) then
    buf = nil
  end
  if not buf then
    buf = vim.api.nvim_create_buf(false, true)
    buffers[key(ws)] = buf
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, render(ws))
  vim.bo[buf].modifiable = false
  vim.api.nvim_win_set_buf(0, buf)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  return buf
end

function M.reset()
  logs = {}
  buffers = {}
end

return M
