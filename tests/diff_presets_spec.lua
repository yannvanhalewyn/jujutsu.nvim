local M = require("jujutsu-nvim")

local function capture(fn)
  local cmds, orig = {}, vim.cmd
  vim.cmd = function(c) table.insert(cmds, c) end
  local ok, err = pcall(fn)
  vim.cmd = orig
  assert(ok, err)
  return cmds
end

local function eq(a, b)
  assert(vim.deep_equal(a, b), string.format("expected %s, got %s", vim.inspect(b), vim.inspect(a)))
end

local one = { { change_id = "aaa", commit_sha = "a1" } }
local many = { { change_id = "aaa", commit_sha = "a1" }, { change_id = "bbb", commit_sha = "b2" } }

return {
  ["target for a single change"] = function()
    eq(M.diff_target_for_changes(one), { revset = "a1", from_sha = "a1~1", to_sha = "a1" })
  end,
  ["target for several changes spans oldest to newest"] = function()
    eq(M.diff_target_for_changes(many), { revset = "a1 | b2", from_sha = "a1~1", to_sha = "b2" })
  end,
  ["difftastic opens the revset"] = function()
    eq(capture(function() M.diff_presets.difftastic(M.diff_target_for_changes(many)) end), { "Difft a1 | b2" })
  end,
  ["diffview opens the range"] = function()
    eq(capture(function() M.diff_presets.diffview(M.diff_target_for_changes(many)) end), { "DiffviewOpen a1~1...b2" })
  end,
  ["codediff opens the range"] = function()
    eq(capture(function() M.diff_presets.codediff(M.diff_target_for_changes(one)) end), { "CodeDiff a1~1 a1" })
  end,
  ["none notifies"] = function()
    local msg, orig = nil, vim.notify
    vim.notify = function(m) msg = m end
    M.diff_presets.none({ revset = "x", from_sha = "x~1", to_sha = "x" })
    vim.notify = orig
    eq(msg, "No diff viewer configured")
  end,
}
