-- Shared test helpers: require("helpers") from a spec
local M = {}

M.eq = function(a, b)
  assert(vim.deep_equal(a, b), string.format("expected %s, got %s", vim.inspect(b), vim.inspect(a)))
end

--- Runs `fn` in an empty temp dir; `fn` gets a jj runner, a commit id resolver and the dir.
M.in_temp_dir = function(fn)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local prev = vim.fn.getcwd()
  vim.fn.chdir(dir)
  local function run(...)
    local result = vim.system({ "jj", ... }, { text = true }):wait()
    assert(result.code == 0, result.stderr)
    return vim.trim(result.stdout)
  end
  local function sha(rev)
    return run("log", "--no-graph", "-r", rev, "-T", "commit_id")
  end
  local ok, err = pcall(fn, run, sha, dir)
  vim.fn.chdir(prev)
  vim.fn.delete(dir, "rf")
  assert(ok, err)
end

return M
