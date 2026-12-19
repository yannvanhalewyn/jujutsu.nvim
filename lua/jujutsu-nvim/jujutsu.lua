local M = {}

local terminal_buffer = require("jujutsu-nvim.terminal_buffer")

--- @class JJChange
--- @field change_id string Short change ID
--- @field commit_sha string Full commit SHA
--- @field description string Change description
--- @field parent_is_root boolean? Whether a parent is jj's root commit (no git parent)

--- Git's empty tree, the base of a change whose parent is jj's root commit
M.EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

--- @param cmd string[]
--- @param on_success function?
--- @param on_error function?
local function run_jj_command(cmd, on_success, on_error)
  local result = vim.system(cmd, { text = true }):wait()

  if result.code == 0 then
    if on_success then on_success(result) end
  else
    if on_error then
      on_error(result)
    else
      vim.notify("Command failed: " .. (result.stderr or ""), vim.log.levels.ERROR)
    end
  end
end

--- Runs `cmd`, handing its stdout's non-empty lines to `on_lines`, or jj's
--- trimmed error message to `on_error`
--- @param cmd string[]
--- @param on_lines fun(lines: string[])
--- @param on_error fun(message: string)
local function read_jj_lines(cmd, on_lines, on_error)
  run_jj_command(cmd, function(result)
    on_lines(vim.split(result.stdout or "", "\n", { trimempty = true }))
  end, function(result)
    on_error(vim.trim(result.stderr or ""))
  end)
end

--------------------------------------------------------------------------------
-- Change queries

--- Combine multiple change IDs into a revset expression
--- @param change_ids string[] Array of change IDs
--- @return string Revset expression
M.make_revset = function(change_ids)
  return table.concat(change_ids, " | ")
end

--- Get changes matching a revset expression
--- @param revset string Revset expression to query
--- @param callback fun(changes: JJChange[]) Callback with array of changes
M.get_changes = function(revset, callback)
  local template = 'separate(";", change_id.short(), commit_id, '
    .. 'if(parents.any(|p| p.root()), "root", "-"), coalesce(description, " ")) ++ "\n---END-CHANGE---\n"'

  run_jj_command(
    { "jj", "log", "--no-graph", "-r", revset, "-T", template },
    function(result)
      local output = result.stdout or ""
      local changes = {}

      -- Split by end-of-change separator
      for change_block in output:gmatch("(.-)\n%-%-%-END%-CHANGE%-%-%-\n") do
        if change_block ~= "" then
          -- Split on first semicolon only (to handle multiline descriptions)
          -- local change_id, commit_sha, description = change_block:match("^([^;]*);(.*);(.*)$")
          local change_id, commit_sha, root, description = unpack(vim.split(change_block, ";"))
          if change_id then
            -- Trim the change_id and preserve description as-is (including newlines)
            change_id = change_id:gsub("^%s*(.-)%s*$", "%1")
            table.insert(changes, {
              change_id = change_id,
              commit_sha = commit_sha,
              parent_is_root = root == "root",
              description = description
            })
          end
        end
      end

      callback(changes)
    end,
    function(result)
      vim.notify("Failed to get changes: " .. (result.stderr or ""), vim.log.levels.ERROR)
    end
  )
end

--- @class JJLogChange
--- @field change_id string Shortest change ID, at least 8 characters
--- @field commit_sha string Full commit SHA
--- @field description string First line of the description
--- @field is_working_copy boolean Whether it is this workspace's `@`
--- @field bookmarks string[] Bookmarks on it, as `jj log` shows them (`name` or `name@remote`)

--- Get the changes of a revset, in log order
--- @param revset string? Revset to read; nil reads `jj log`'s default one
--- @param on_success fun(changes: JJLogChange[])
--- @param on_error fun(message: string) Called with jj's own error message
M.get_log_changes = function(revset, on_success, on_error)
  local template = 'change_id.shortest(8) ++ "\\t" ++ commit_id ++ "\\t" '
    .. '++ if(current_working_copy, "@", "-") ++ "\\t" '
    .. '++ bookmarks.map(|b| if(b.remote(), b.name() ++ "@" ++ b.remote(), b.name())).join(" ") ++ "\\t" '
    .. '++ description.first_line() ++ "\\n"'
  local cmd = { "jj", "log", "--no-graph", "-T", template }
  if revset then
    vim.list_extend(cmd, { "-r", revset })
  end
  read_jj_lines(cmd, function(lines)
    local changes = {}
    for _, line in ipairs(lines) do
      local change_id, commit_sha, wc, bookmarks, description =
        line:match("^(.-)\t(.-)\t(.-)\t(.-)\t(.*)$")
      table.insert(changes, {
        change_id = change_id,
        commit_sha = commit_sha,
        description = description,
        is_working_copy = wc == "@",
        bookmarks = vim.split(bookmarks, " ", { trimempty = true }),
      })
    end
    on_success(changes)
  end, on_error)
end

--- Get one change with its working-copy flag
--- @param rev string Revision resolving to a single commit
--- @param callback fun(change: JJLogChange?) Called with nil unless `rev` is exactly one commit
M.get_change = function(rev, callback)
  M.get_log_changes(rev, function(changes)
    callback(#changes == 1 and changes[1] or nil)
  end, function(message)
    vim.notify("Failed to get change: " .. message, vim.log.levels.ERROR)
  end)
end

--- Resolve a revset to its full commit ids
--- @param revset string
--- @param on_success fun(commit_shas: string[])
--- @param on_error fun(message: string) Called with jj's own error message
M.resolve_commits = function(revset, on_success, on_error)
  read_jj_lines({ "jj", "log", "--no-graph", "-r", revset, "-T", 'commit_id ++ "\n"' }, on_success, on_error)
end

--- Get changes by their IDs
--- @param change_ids string[] Array of change IDs
--- @param callback fun(changes: JJChange[]) Callback with array of changes
M.get_changes_by_ids = function(change_ids, callback)
  M.get_changes(M.make_revset(change_ids), function(changes)
    if #changes ~= #change_ids then
      vim.notify("Could not get change information", vim.log.levels.ERROR)
      return
    end
    callback(changes)
  end)
end

--------------------------------------------------------------------------------
-- Log output parsing

local function strip_ansi(str)
  return str:gsub("\27%[[0-9;]*m", "")
end

--- Try to extract change ID from jj log output
--- Format: "◉  mrtwmypl yann.vanhalewyn@gmail.com 2026-01-03 22:53:01 02a96588"
--- For divergent changes (marked with ??), returns the change ID (without ??)
--- @param line string Line from jj log output
--- @return string? change_id The extracted change ID, or nil if not found
M.extract_change_id =  function(line)
  local clean_line = strip_ansi(line)

  -- Pattern 1: Extract the first alphanumeric string after box-drawing/special chars
  -- This handles both normal and divergent changes (strips the ?? markers)
  local change_id = clean_line:match "^[^%w]*(%w+)%??%??%s+%S+@"

  -- Pattern 2: If that fails, try to get 8-char hex at the end of the line
  if not change_id then
    change_id = clean_line:match "(%x%x%x%x%x%x%x%x)%s*$"
  end

  -- Pattern 3: For lines with branch names, extract the first word
  if not change_id then
    change_id = clean_line:match "[│├└─╮╯]*%s*[◉○◆@x]+%s+(%w+)"
  end

  return change_id
end

--- Extract the commit ID ending a log header line
--- Format: "○  uvykpuku yann@x.com 2026-12-19 14:17:03 my-bookmark 3d7cd003"
--- @param line string Line from jj log output
--- @return string? commit_id The (shortened) commit ID, or nil if not found
M.extract_commit_id = function(line)
  local commit_id = strip_ansi(line):match("%s(%x+)%s*$")
  if commit_id and #commit_id >= 8 then
    return commit_id
  end
  return nil
end

--- Check if two, possibly shortened change IDs, represent the same change
--- @param id1 string
--- @param id2 string
--- @return boolean
M.change_ids_match = function(id1, id2)
  local min_len = math.min(#id1, #id2)
  if min_len == 0 then
    -- Edge case: If one of the IDs is empty, min_len will be zero and the
    -- other ID will be shortened to the empty string as well.
    return id1 == id2
  end
  return id1:sub(1, min_len) == id2:sub(1, min_len)
end

--- Check if a change ID is divergent and get all divergent commits
--- @param change_id string Change ID to check
--- @param callback fun(is_divergent: boolean, commits: JJChange[]?) Callback with divergence info
M.get_divergent_commits = function(change_id, callback)
  -- Use the full change_id() revset to get all commits with this change ID
  local revset = string.format("change_id(%s)", change_id)
  M.get_changes(revset, function(changes)
    local is_divergent = #changes > 1
    callback(is_divergent, changes)
  end)
end

--------------------------------------------------------------------------------
-- Basic Operations

M.new_change = function(revset, on_success)
  run_jj_command({ "jj", "new", revset }, on_success)
end

M.abandon_changes = function(revset, on_success)
  run_jj_command({ "jj", "abandon", revset }, on_success)
end

M.absorb_change = function(revset, on_success)
  terminal_buffer.run_command_in_terminal_window(
    { "absorb", "--from", revset },
    {
      split_mode = "vsplit",
      title = "[JJ Absorb]",
      on_ready = function(window, buffer)
        -- Add 'q' to close the output window
        vim.keymap.set("n", "q", function()
          vim.api.nvim_win_close(window, true)
        end, { buffer = buffer, silent = true, desc = "JJ: Close absorb output" })
      end,
      on_exit = function(exit_code)
        -- Command completed, refresh the log after a brief delay
        -- This ensures we're outside the TermClose event context
        vim.schedule(function()
          if on_success then
            on_success(exit_code)
          end
        end)
      end
    }
  )
end

M.edit_change = function(change_id, on_success, opts)
  opts = opts or {}
  local cmd = { "jj", "edit", change_id }
  if opts.ignore_immutable then
    table.insert(cmd, "--ignore-immutable")
  end
  run_jj_command(cmd, on_success)
end

M.describe = function(change_id, new_description, global_flags, on_success)
  local cmd = { "jj", "describe", "-r", change_id, "-m", new_description }

  if global_flags and global_flags.ignore_immutable then
    table.insert(cmd, "--ignore-immutable")
  end

  run_jj_command(cmd, on_success)
end

M.undo = function(op_id, on_success)
  run_jj_command({ "jj", "undo", op_id }, on_success)
end

--- Get the names of the local bookmarks
--- @param callback fun(names: string[])
M.get_bookmark_names = function(callback)
  run_jj_command(
    { "jj", "bookmark", "list", "-T", "name ++ '\n'"},
    function(result)
      -- Format: "bookmark_name: change_id\n"
      local output = result.stdout or ""
      local bookmarks = vim.tbl_filter(
        function(line) return line end,
        vim.split(output, "\n")
      )
      callback(bookmarks)
    end,
    function(result)
      vim.notify("Failed to get bookmarks: " .. (result.stderr or ""), vim.log.levels.ERROR)
      callback({})
    end
  )
end

--- @class JJBookmark
--- @field name string
--- @field remote string? Remote name, nil for a local bookmark
--- @field commit_sha string Full commit id of the target
--- @field description string First line of the target's description

-- One line per bookmark with a single target, leaving out the internal @git remote
local bookmark_template = 'if(remote != "git" && normal_target, '
  .. 'name ++ "\\t" ++ remote ++ "\\t" ++ normal_target.commit_id() ++ "\\t" '
  .. '++ normal_target.description().first_line() ++ "\\n")'

--- Get all bookmarks, local and remote, with their targets, in `jj bookmark
--- list` order. The internal @git remote and conflicted bookmarks are left out.
--- @param on_success fun(bookmarks: JJBookmark[])
--- @param on_error fun(message: string) Called with jj's own error message
M.get_bookmark_targets = function(on_success, on_error)
  read_jj_lines(
    { "jj", "bookmark", "list", "--all-remotes", "-T", bookmark_template },
    function(lines)
      local bookmarks = {}
      for _, line in ipairs(lines) do
        local name, remote, commit_sha, description = line:match("^(.-)\t(.-)\t(.-)\t(.*)$")
        table.insert(bookmarks, {
          name = name,
          remote = remote ~= "" and remote or nil,
          commit_sha = commit_sha,
          description = description,
        })
      end
      on_success(bookmarks)
    end,
    on_error
  )
end

--- @class JJGraphNode
--- @field parents string[] Parent commit ids, first parent first
--- @field bookmarks string[] Names of the local bookmarks on it, conflicted ones left out

--- @alias JJGraph table<string, JJGraphNode> Nodes by commit id

local graph_template = 'commit_id ++ "\\t" ++ parents.map(|c| c.commit_id()).join(" ") ++ "\\t" '
  .. '++ local_bookmarks.filter(|b| !b.conflict()).map(|b| b.name()).join(" ") ++ "\\n"'

--- Read the commits of a revset, each with its parents and local bookmarks
--- @param revset string
--- @param on_success fun(graph: JJGraph)
--- @param on_error fun(message: string) Called with jj's own error message
M.read_graph = function(revset, on_success, on_error)
  read_jj_lines(
    { "jj", "log", "--no-graph", "-r", revset, "-T", graph_template },
    function(lines)
      local graph = {}
      for _, line in ipairs(lines) do
        local commit_sha, parents, bookmarks = line:match("^(.-)\t(.-)\t(.*)$")
        graph[commit_sha] = {
          parents = vim.split(parents, " ", { trimempty = true }),
          bookmarks = vim.split(bookmarks, " ", { trimempty = true }),
        }
      end
      on_success(graph)
    end,
    on_error
  )
end

M.create_bookmark = function(bookmark_name, change_id, on_success)
  run_jj_command(
    { "jj", "bookmark", "create", bookmark_name, "-r", change_id },
    on_success
  )
end

M.set_bookmark = function(bookmark_name, change_id, on_success)
  run_jj_command(
    { "jj", "bookmark", "set", bookmark_name, "-r", change_id, "--allow-backwards" },
    on_success
  )
end

M.get_bookmarks_for_change = function(change_id, callback)
  run_jj_command(
    { "jj", "log", "--no-graph", "-r", change_id, "-T", "bookmarks ++ '\n'" },
    function(result)
      local output = result.stdout or ""
      local bookmarks = {}

      -- Parse space-separated bookmark names
      for bookmark in output:gmatch("%S+") do
        if bookmark ~= "" then
          local cleaned = string.gsub(bookmark, "*$", "")
          table.insert(bookmarks, cleaned)
        end
      end

      callback(bookmarks)
    end,
    function(result)
      vim.notify("Failed to get bookmarks for change: " .. (result.stderr or ""), vim.log.levels.ERROR)
      callback({})
    end
  )
end

M.push_bookmarks_for_changes = function(revset, opts, on_success)
  local cmd = { "jj", "git", "push", "-r", revset }
  if opts.create then
    table.insert(cmd, "--allow-new")
  end
  run_jj_command(cmd, on_success)
end

M.delete_bookmark = function(bookmark_name, on_success)
  run_jj_command(
    { "jj", "bookmark", "delete", bookmark_name },
    on_success
  )
end

M.rename_bookmark = function(old_name, new_name, on_success)
  run_jj_command(
    { "jj", "bookmark", "rename", old_name, new_name },
    on_success
  )
end

M.git_fetch = function(on_success)
  run_jj_command(
    { "jj", "git", "fetch" },
    on_success
  )
end

M.pull_bookmark = function(bookmark_name, on_success)
  M.git_fetch(function()
    -- Then set the bookmark to point to the remote version
    run_jj_command(
      { "jj", "bookmark", "set", bookmark_name, "-r", bookmark_name .. "@origin" },
      on_success
    )
  end)
end

--------------------------------------------------------------------------------
-- Squash

M.execute_squash = function(source_ids, target_id, message, global_flags, on_success)
  local args = {
    "jj", "squash",
    "--from", M.make_revset(source_ids),
    "--into", target_id,
    "-m", message
  }

  if global_flags.ignore_immutable then
    table.insert(args, "--ignore-immutable")
  end

  run_jj_command(
    args,
    function()
      vim.notify(string.format(
        "Squashed %d %s into %s",
        #source_ids, #source_ids == 1 and "change" or "changes", target_id
      ), vim.log.levels.INFO)
      on_success()
    end,
    function(result)
      vim.notify("Squash failed: " .. (result.stderr or ""), vim.log.levels.ERROR)
    end
  )
end

--------------------------------------------------------------------------------
-- Rebase

M.rebase_source_types = {
  { key = 'r', label = 'Revision (single change)', flag = '-r' },
  { key = 's', label = 'Source (subtree - change + descendants)', flag = '-s' },
  { key = 'b', label = 'Branch (all revisions in branch)', flag = '-b' },
}

M.rebase_destination_types = {
  {
    key = 'd',
    label = 'Destination (onto - default)',
    flag = '-d',
    preposition = 'onto'
  },
  {
    key = 'a',
    label = 'After destination',
    flag = '-A',
    preposition = 'after'
  },
  {
    key = 'b',
    label = 'Before destination',
    flag = '-B',
    preposition = 'before'
  },
}

M.execute_rebase = function(source_ids, source_type, dest_id, dest_type, global_flags, on_success)
  local args = { "jj", "rebase" }

  -- Add global flags
  if global_flags.ignore_immutable then
    table.insert(args, "--ignore-immutable")
  end

  -- Add all selected changes as -r arguments
  for _, change_id in ipairs(source_ids) do
    table.insert(args, source_type.flag)
    table.insert(args, change_id)
  end

  -- Add destination args
  table.insert(args, dest_type.flag)
  table.insert(args, dest_id)

  local count = #source_ids

  run_jj_command(args, function()
    vim.notify(string.format(
      "Rebased %d change%s %s %s",
      count,
      count == 1 and "" or "s",
      dest_type.preposition,
      dest_id:sub(1, 8)
    ), vim.log.levels.INFO)
    on_success()
  end, function(result)
    vim.notify("Rebase failed: " .. (result.stderr or ""), vim.log.levels.ERROR)
  end)
end

return M
