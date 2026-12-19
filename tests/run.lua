-- Headless test runner: nvim --headless -l tests/run.lua
-- Loads every tests/*_spec.lua; each spec returns a table of name -> function.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
package.path = root .. "/tests/?.lua;" .. package.path

local failures, passed = 0, 0
for _, file in ipairs(vim.fn.globpath(root .. "/tests", "*_spec.lua", false, true)) do
  local cases = dofile(file)
  for name, fn in pairs(cases) do
    local ok, err = pcall(fn)
    if ok then
      passed = passed + 1
    else
      failures = failures + 1
      io.stderr:write(string.format("FAIL %s: %s\n  %s\n", vim.fn.fnamemodify(file, ":t"), name, err))
    end
  end
end
io.stdout:write(string.format("%d passed, %d failed\n", passed, failures))
os.exit(failures == 0 and 0 or 1)
