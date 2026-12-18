local M = {}

local config = require("devcontainer.config")
local cli = require("devcontainer.cli")
local workspace = require("devcontainer.workspace")

local function version_string()
  local v = vim.version()
  return tostring(v.major) .. "." .. tostring(v.minor) .. "." .. tostring(v.patch)
end

function M.check()
  vim.health.start("devcontainer.nvim")

  if vim.fn.has("nvim-0.10") == 1 then
    vim.health.ok("Neovim " .. version_string())
  else
    vim.health.error("Neovim >= 0.10 is required")
  end

  local cfg = config.get()

  local cli_result
  cli.check(function(res)
    cli_result = res
  end)
  if cli_result == nil then
    vim.wait(5000, function()
      return cli_result ~= nil
    end, 20)
  end
  if cli_result == nil then
    vim.health.error("devcontainer CLI check timed out")
  elseif cli_result.ok then
    local version = cli_result.version
    vim.health.ok("devcontainer CLI: " .. (version ~= "" and version or "available"))
  else
    vim.health.error("devcontainer CLI unavailable: " .. tostring(cli_result.error), {
      "Install @devcontainers/cli and check cli_path.",
    })
  end

  local ok, proc = pcall(vim.system, {
    cfg.docker_path,
    "version",
    "--format",
    "{{.Server.Version}}",
  }, { text = true })
  if not ok then
    vim.health.error("docker unavailable: " .. tostring(proc), {
      "Install Docker and check docker_path.",
    })
  else
    local ok_wait, done = pcall(proc.wait, proc, 3000)
    if not ok_wait or not done then
      vim.health.error("docker check timed out")
    elseif done.code == 0 then
      local version = vim.trim(done.stdout or "")
      vim.health.ok("docker: " .. (version ~= "" and version or "available"))
    else
      local err = vim.trim(done.stderr or "")
      if err == "" then
        err = "exited with code " .. tostring(done.code)
      end
      vim.health.error("docker unavailable: " .. err, {
        "Start the Docker daemon and check docker_path.",
      })
    end
  end

  local ok_res, res = pcall(workspace.resolve)
  if ok_res and res then
    vim.health.info("workspace: " .. res.root)
    vim.health.info("config: " .. (res.config_path or "(none)"))
  end
end

return M
