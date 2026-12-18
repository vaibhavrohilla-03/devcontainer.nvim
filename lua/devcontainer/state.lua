local M = {}

M.NIL = vim.NIL

local states = {}

local function default_state(ws)
  return {
    workspace = ws,
    config_path = nil,
    has_config = false,
    container = { state = "unknown", id = nil },
    activity = "idle",
    error = nil,
    result = nil,
  }
end

local function snapshot(st)
  return vim.deepcopy(st)
end

function M.get(ws, presence)
  if not states[ws] then
    local st = default_state(ws)
    if type(presence) == "table" then
      st.config_path = presence.config_path
      st.has_config = presence.has_config == true
    end
    states[ws] = st
  end
  return snapshot(states[ws])
end

function M.update(ws, patch)
  local st = states[ws]
  if not st then
    st = default_state(ws)
    states[ws] = st
  end
  local changed = false
  for k, v in pairs(patch) do
    if v == vim.NIL then
      v = nil
    elseif type(v) == "table" then
      v = vim.deepcopy(v)
    end
    if not vim.deep_equal(st[k], v) then
      st[k] = v
      changed = true
    end
  end
  if changed then
    vim.api.nvim_exec_autocmds("User", {
      pattern = "DevcontainerStateChanged",
      modeline = false,
      data = snapshot(st),
    })
  end
  return snapshot(st)
end

function M.any_activity()
  for _, st in pairs(states) do
    if st.activity ~= "idle" then
      return true
    end
  end
  return false
end

function M.all()
  local list = {}
  for _, st in pairs(states) do
    list[#list + 1] = snapshot(st)
  end
  table.sort(list, function(a, b)
    return a.workspace < b.workspace
  end)
  return list
end

function M.reset()
  states = {}
end

return M
