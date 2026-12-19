-- Branch diff: diff a branch against a base from their fork point, like a pull
-- request. Two pickers in a row (the branch, then the base), then the diff viewer.

local jj = require("jujutsu-nvim.jujutsu")

local M = {}

--- @class JJBranchDiffContext
--- @field cursor JJLogChange? The change at the cursor, if any
--- @field bookmarks JJBookmark[]? All bookmarks, in `jj bookmark list` order
--- @field log_changes JJLogChange[]? The changes of the log's current revset, in log order
--- @field graph JJGraph? The commits between trunk and the bookmarks plus the cursor change
--- @field groups JJBookmarkGroup[]? `bookmarks` grouped, computed once on first use
--- @field groups_by_commit table<string, JJBookmarkGroup>? `groups` by commit id

--- @class JJBranchDiffOption
--- @field label string Text shown in the picker
--- @field ref string Revset the option stands for
--- @field name string Name used in the base picker's prompt
--- @field commit_sha string? Commit the option sits on, nil for `trunk()`

--- @class JJBookmarkGroup
--- @field names string[] Local names first, then remote ones (`name@remote`)
--- @field commit_sha string Full commit id all its bookmarks point at
--- @field description string First line of the commit's description

local function describe(description)
  if description == nil or description == "" then
    return "(no description set)"
  end
  return description
end

--- @param commit_sha string
--- @return string
local function short_sha(commit_sha)
  return commit_sha:sub(1, 8)
end

--- @param change JJLogChange The change at the cursor
--- @return string
local function current_change_tag(change)
  return change.is_working_copy and "(current change, @)" or "(current change)"
end

-- Changes stand for their commit id, not their change id, so a divergent
-- change is unambiguous

--- @param change JJLogChange
--- @return JJBranchDiffOption
local function current_change_option(change)
  return {
    label = string.format(
      "%s %s  %s  %s",
      change.change_id, current_change_tag(change), short_sha(change.commit_sha), describe(change.description)
    ),
    ref = change.commit_sha,
    name = change.change_id,
    commit_sha = change.commit_sha,
  }
end

--- Groups bookmarks pointing at the same commit, ordered by the position of
--- their first bookmark in `bookmarks`
--- @param bookmarks JJBookmark[] In `jj bookmark list` order
--- @return JJBookmarkGroup[]
M.bookmark_groups = function(bookmarks)
  local groups, by_commit, remotes = {}, {}, {}
  for _, bookmark in ipairs(bookmarks) do
    local group = by_commit[bookmark.commit_sha]
    if not group then
      group = { names = {}, commit_sha = bookmark.commit_sha, description = bookmark.description }
      by_commit[bookmark.commit_sha] = group
      remotes[group] = {}
      table.insert(groups, group)
    end
    if bookmark.remote then
      table.insert(remotes[group], bookmark.name .. "@" .. bookmark.remote)
    else
      table.insert(group.names, bookmark.name)
    end
  end
  for _, group in ipairs(groups) do
    vim.list_extend(group.names, remotes[group])
  end
  return groups
end

--- @param group JJBookmarkGroup
--- @param tag string? Shown right after the names
--- @return JJBranchDiffOption
local function group_option(group, tag)
  local names = table.concat(group.names, " ")
  return {
    label = string.format(
      "%s%s  %s  %s",
      names, tag and " " .. tag or "", short_sha(group.commit_sha), describe(group.description)
    ),
    ref = group.names[1],
    name = group.names[1],
    commit_sha = group.commit_sha,
  }
end

--- @param change JJLogChange A change of the log's revset
--- @param cursor JJLogChange?
--- @return JJBranchDiffOption
local function log_change_option(change, cursor)
  local id = change.change_id
  if cursor and change.commit_sha == cursor.commit_sha then
    id = id .. " " .. current_change_tag(change)
  end
  local fields = { id, short_sha(change.commit_sha) }
  if #change.bookmarks > 0 then
    table.insert(fields, table.concat(change.bookmarks, " "))
  end
  table.insert(fields, describe(change.description))
  return {
    label = table.concat(fields, "  "),
    ref = change.commit_sha,
    name = change.change_id,
  }
end

--- Whether `ancestor` is an ancestor of `commit_sha` within the graph
--- @param graph JJGraph
--- @param ancestor string
--- @param commit_sha string
--- @return boolean
local function is_ancestor(graph, ancestor, commit_sha)
  local stack, visited = { commit_sha }, {}
  while #stack > 0 do
    local sha = table.remove(stack)
    if sha == ancestor then return true end
    local node = graph[sha]
    if node and not visited[sha] then
      visited[sha] = true
      vim.list_extend(stack, node.parents)
    end
  end
  return false
end

--- The commits `commit_sha` stacks on: walking its ancestors breadth first, each
--- path stops at its first commit carrying a local bookmark, or ends with nothing
--- outside the graph. Any found commit that is an ancestor of another is dropped.
--- @param graph JJGraph
--- @param commit_sha string
--- @return string[] Commit ids, nearest first, first parents before later ones
M.parent_commits = function(graph, commit_sha)
  local start = graph[commit_sha]
  if not start then return {} end
  local queue, head, visited, found = vim.list_slice(start.parents), 1, {}, {}
  while head <= #queue do
    local sha = queue[head]
    head = head + 1
    local node = graph[sha]
    if node and not visited[sha] then
      visited[sha] = true
      if #node.bookmarks > 0 then
        table.insert(found, sha)
      else
        vim.list_extend(queue, node.parents)
      end
    end
  end
  return vim.tbl_filter(function(sha)
    for _, other in ipairs(found) do
      if other ~= sha and is_ancestor(graph, sha, other) then return false end
    end
    return true
  end, found)
end

--- The bookmark groups of `ctx`, computed on first use
--- @param ctx JJBranchDiffContext
--- @return JJBookmarkGroup[]
local function groups_of(ctx)
  if not ctx.groups then
    ctx.groups = M.bookmark_groups(ctx.bookmarks or {})
    ctx.groups_by_commit = {}
    for _, group in ipairs(ctx.groups) do
      ctx.groups_by_commit[group.commit_sha] = group
    end
  end
  return ctx.groups
end

--- The groups on the commits `commit_sha` stacks on, as a list in parent order
--- and as a set
--- @param ctx JJBranchDiffContext
--- @param commit_sha string?
--- @return JJBookmarkGroup[], table<JJBookmarkGroup, true>
local function parent_groups(ctx, commit_sha)
  local parents, is_parent = {}, {}
  if not (commit_sha and ctx.graph) then return parents, is_parent end
  groups_of(ctx)
  for _, sha in ipairs(M.parent_commits(ctx.graph, commit_sha)) do
    local group = ctx.groups_by_commit[sha]
    if group then
      table.insert(parents, group)
      is_parent[group] = true
    end
  end
  return parents, is_parent
end

--- @param groups JJBookmarkGroup[]
--- @return JJBranchDiffOption[]
local function parent_options(groups)
  return vim.tbl_map(function(group) return group_option(group, "(parent)") end, groups)
end

--- Options of the branch picker, most likely first
--- @param ctx JJBranchDiffContext
--- @return JJBranchDiffOption[]
M.branch_options = function(ctx)
  local cursor_sha = ctx.cursor and ctx.cursor.commit_sha
  local parents, is_parent = parent_groups(ctx, cursor_sha)
  local options, rest = {}, {}
  for _, group in ipairs(groups_of(ctx)) do
    if group.commit_sha == cursor_sha then
      table.insert(options, group_option(group, "(current change)"))
    elseif not is_parent[group] then
      table.insert(rest, group_option(group))
    end
  end
  if ctx.cursor and #options == 0 then
    table.insert(options, current_change_option(ctx.cursor))
  end
  vim.list_extend(options, parent_options(parents))
  return vim.list_extend(options, rest)
end

--- Options of the base picker for the picked branch, most likely first
--- @param ctx JJBranchDiffContext
--- @param branch JJBranchDiffOption
--- @return JJBranchDiffOption[]
M.base_options = function(ctx, branch)
  local parents, is_parent = parent_groups(ctx, branch.commit_sha)
  local options = parent_options(parents)
  table.insert(options, { label = "trunk()", ref = "trunk()", name = "trunk()" })
  for _, group in ipairs(groups_of(ctx)) do
    if group.commit_sha ~= branch.commit_sha and not is_parent[group] then
      table.insert(options, group_option(group))
    end
  end
  for _, change in ipairs(ctx.log_changes or {}) do
    table.insert(options, log_change_option(change, ctx.cursor))
  end
  return options
end

local function notify_error(message)
  vim.notify(message, vim.log.levels.ERROR)
end

--- Reads from jj what the pickers offer. A failure is reported and `callback`
--- is not called.
--- @param cursor JJLogChange? The change at the cursor, if any
--- @param log_revset string? The log view's revset; nil for `jj log`'s default one
--- @param callback fun(ctx: JJBranchDiffContext)
M.read_context = function(cursor, log_revset, callback)
  local heads = cursor and "bookmarks() | " .. cursor.commit_sha or "bookmarks()"
  jj.get_bookmark_targets(function(bookmarks)
    jj.read_graph("trunk()..(" .. heads .. ")", function(graph)
      jj.get_log_changes(log_revset, function(log_changes)
        callback({ cursor = cursor, bookmarks = bookmarks, log_changes = log_changes, graph = graph })
      end, function(message)
        notify_error("Failed to read the log's changes: " .. message)
      end)
    end, function(message)
      notify_error("Failed to read the graph: " .. message)
    end)
  end, function(message)
    notify_error("Failed to read bookmarks: " .. message)
  end)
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

--- Opens `viewer` on everything `ref` adds since its fork point with `base`.
--- @param ref string Revset of the branch
--- @param base string Revset of the base
--- @param viewer JJDiffPreset
M.open = function(ref, base, viewer)
  local fork_point = string.format("fork_point(%s | %s)", base, ref)
  local target = { revset = fork_point .. ".." .. ref }
  if not viewer.needs_shas then
    viewer.open(target)
    return
  end

  jj.resolve_commits(ref, function(heads)
    if #heads ~= 1 then
      notify_error(string.format("The branch has %d heads; the diff viewer needs exactly one", #heads))
      return
    end
    jj.resolve_commits(fork_point, function(forks)
      if #forks ~= 1 then
        notify_error(string.format("The fork point has %d commits; the diff viewer needs exactly one", #forks))
        return
      end
      target.from_sha = forks[1]
      target.to_sha = heads[1]
      viewer.open(target)
    end, notify_error)
  end, notify_error)
end

return M
