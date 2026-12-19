-- Branch diff: diff a branch against a base from their fork point, like a pull
-- request. Two pickers in a row (the branch, then the base), then the diff viewer.

local jj = require("jujutsu-nvim.jujutsu")

local M = {}

--- @class JJBranchDiffContext
--- @field cursor JJCursorChange? The change at the cursor, if any
--- @field log_changes JJCursorChange[]? The changes of the log's current revset, in log order

--- @class JJBranchDiffOption
--- @field label string Text shown in the picker
--- @field ref string Revset the option stands for
--- @field name string Name used in the base picker's prompt

local function describe(description)
  if description == nil or description == "" then
    return "(no description set)"
  end
  return description
end

--- @param change JJCursorChange
--- @return JJBranchDiffOption
local function current_change_option(change)
  local tag = change.is_working_copy and "(current change, @)" or "(current change)"
  return {
    label = string.format(
      "%s %s  %s  %s", change.change_id, tag, change.commit_sha:sub(1, 8), describe(change.description)
    ),
    -- The commit id, not the change id, so a divergent change is unambiguous
    ref = change.commit_sha,
    name = change.change_id,
  }
end

--- @param change JJCursorChange A change of the log's revset
--- @param cursor JJCursorChange?
--- @return JJBranchDiffOption
local function log_change_option(change, cursor)
  local id = change.change_id
  if cursor and change.commit_sha == cursor.commit_sha then
    id = id .. (change.is_working_copy and " (current change, @)" or " (current change)")
  elseif change.is_working_copy then
    id = id .. " (@)"
  end
  local fields = { id, change.commit_sha:sub(1, 8) }
  if #change.bookmarks > 0 then
    table.insert(fields, table.concat(change.bookmarks, " "))
  end
  table.insert(fields, describe(change.description))
  return {
    label = table.concat(fields, "  "),
    -- The commit id, not the change id, so a divergent change is unambiguous
    ref = change.commit_sha,
    name = change.change_id,
  }
end

--- Options of the branch picker, most likely first
--- @param ctx JJBranchDiffContext
--- @return JJBranchDiffOption[]
M.branch_options = function(ctx)
  local options = {}
  if ctx.cursor then
    table.insert(options, current_change_option(ctx.cursor))
  end
  return options
end

--- Options of the base picker for the picked branch, most likely first
--- @param ctx JJBranchDiffContext
--- @param branch JJBranchDiffOption
--- @return JJBranchDiffOption[]
M.base_options = function(ctx, branch)
  local options = {
    { label = "trunk()", ref = "trunk()", name = "trunk()" },
  }
  for _, change in ipairs(ctx.log_changes or {}) do
    table.insert(options, log_change_option(change, ctx.cursor))
  end
  return options
end

local function format_item(option)
  return option.label
end

--- Asks for the branch, then the base. Cancelling either ends the flow silently.
--- @param ctx JJBranchDiffContext
--- @param on_picked fun(branch: JJBranchDiffOption, base: JJBranchDiffOption)
M.pick = function(ctx, on_picked)
  vim.ui.select(M.branch_options(ctx), {
    prompt = "Diff branch",
    format_item = format_item,
  }, function(branch)
    if not branch then return end
    vim.ui.select(M.base_options(ctx, branch), {
      prompt = string.format("Diff %s from its fork point with", branch.name),
      format_item = format_item,
    }, function(base)
      if not base then return end
      on_picked(branch, base)
    end)
  end)
end

local function notify_error(message)
  vim.notify(message, vim.log.levels.ERROR)
end

--- Opens `viewer` on everything `ref` adds since its fork point with `base`.
--- @param ref string Revset of the branch
--- @param base string Revset of the base
--- @param viewer fun(target: JJDiffTarget)
--- @param needs_shas boolean Whether the viewer reads `from_sha`/`to_sha`
M.open = function(ref, base, viewer, needs_shas)
  local fork_point = string.format("fork_point(%s | %s)", base, ref)
  local target = { revset = fork_point .. ".." .. ref }
  if not needs_shas then
    viewer(target)
    return
  end

  jj.resolve_commits(ref, function(heads)
    if #heads ~= 1 then
      notify_error(string.format("The branch has %d heads; the diff viewer needs exactly one", #heads))
      return
    end
    jj.resolve_commits(fork_point, function(forks)
      target.from_sha = forks[1]
      target.to_sha = heads[1]
      viewer(target)
    end, notify_error)
  end, notify_error)
end

return M
