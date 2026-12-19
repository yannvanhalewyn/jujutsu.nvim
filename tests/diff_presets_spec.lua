local M = require("jujutsu-nvim")

local function capture(fn)
  local cmds, orig = {}, vim.cmd
  vim.cmd = function(c) table.insert(cmds, c) end
  local ok, err = pcall(fn)
  vim.cmd = orig
  assert(ok, err)
  return cmds
end

local eq = require("helpers").eq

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
    eq(capture(function() M.diff_presets.difftastic.open(M.diff_target_for_changes(many)) end), { "Difft a1 | b2" })
  end,
  ["diffview opens the range"] = function()
    eq(capture(function() M.diff_presets.diffview.open(M.diff_target_for_changes(many)) end), { "DiffviewOpen a1~1...b2" })
  end,
  ["codediff opens the range"] = function()
    eq(capture(function() M.diff_presets.codediff.open(M.diff_target_for_changes(one)) end), { "CodeDiff a1~1 a1" })
  end,
  ["none notifies"] = function()
    local msg, orig = nil, vim.notify
    vim.notify = function(m) msg = m end
    M.diff_presets.none.open({ revset = "x", from_sha = "x~1", to_sha = "x" })
    vim.notify = orig
    eq(msg, "No diff viewer configured")
  end,
  ["a change on the root commit opens from the empty tree"] = function()
    local root = { { change_id = "aaa", commit_sha = "a1", parent_is_root = true } }
    local empty = require("jujutsu-nvim.jujutsu").EMPTY_TREE
    eq(capture(function() M.diff_presets.diffview.open(M.diff_target_for_changes(root)) end),
      { "DiffviewOpen " .. empty .. "..a1" })
    eq(capture(function() M.diff_presets.codediff.open(M.diff_target_for_changes(root)) end),
      { "CodeDiff " .. empty .. " a1" })
  end,
  ["a change on the root commit is read as such"] = function()
    require("helpers").in_temp_dir(function(run, sha)
      run("git", "init", ".")
      run("new", "-m", "second")
      local changes
      require("jujutsu-nvim.jujutsu").get_changes("@- | @", function(chs) changes = chs end)
      eq(vim.tbl_map(function(ch) return { ch.commit_sha, ch.parent_is_root } end, changes),
        { { sha("@"), false }, { sha("@-"), true } })
    end)
  end,
}
