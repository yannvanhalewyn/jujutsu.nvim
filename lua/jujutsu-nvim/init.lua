-- A JJ frontend for Neovim
--
-- Provides an interactive interface for running jj commands and displaying
-- results in Neovim buffers with custom keymaps and highlighting.
--
-- Usage:
--   :JJ log           - Open interactive log view
--   :JJ <any command> - Run any jj command

local capture_buffer = require("jujutsu-nvim.capture_buffer")
local jj = require("jujutsu-nvim.jujutsu")
local u = require("jujutsu-nvim.utils")
local help_window = require("jujutsu-nvim.help_window")
local log_view = require("jujutsu-nvim.log_view")
local branch_diff = require("jujutsu-nvim.branch_diff")

local M = {}

local default_state = {
  log_window = nil,
  log_buffer = nil,
  custom_revset = nil,
  selected_changes = {},
  global_flags = {
    ignore_immutable = false,
  },
}

M.state = default_state

-- Highlight group for jj log change lines
vim.api.nvim_set_hl(0, "JJLogChange", { link = "CursorLine" })
-- Highlight groups for flag display
vim.api.nvim_set_hl(0, "JJFlagDisabled", { fg = "#808080" })  -- Gray
vim.api.nvim_set_hl(0, "JJFlagEnabled", { fg = "#9D7CD8" })   -- Purple-ish

--------------------------------------------------------------------------------
-- Configuration
--------------------------------------------------------------------------------

--- @class KeymapBinding
--- @field cmd string|function Command name or function to execute
--- @field desc string Description of the keybinding

--- @class JJConfig
--- @field diff_preset "difftastic"|"diffview"|"codediff"|"none" Diff viewer preset
--- @field help_position "center"|"bottom_right" Help window position
--- @field keymap table<string, KeymapBinding> Keymap configuration

local default_config = {
  -- Diff viewer preset options: "difftastic", "diffview", "codediff" or "none"
  diff_preset = "difftastic",
  -- Help window position: "center" or "bottom_right"
  help_position = "center",
  keymap = {
    ["?"] = { cmd = "show_help", desc = "Show keybindings help" },
    j = { cmd = "jump_to_next_change", desc = "Jump to next change" },
    k = { cmd = "jump_to_prev_change", desc = "Jump to previous change" },
    ["@"] = { cmd = "jump_to_current_change", desc = "Jump to the currently edited change" },
    q = { cmd = "quit", desc = "Close window" },
    R = { cmd = "refresh", desc = "Refresh log view" },
    ["<CR>"] = { cmd = "open_diff", desc = "Open diff (commit or file)" },
    D = { cmd = "diff_branch", desc = "Diff a branch against a base" },
    ["<Tab>"] = { cmd = "toggle_inline_files", desc = "Toggle changed files for this commit" },
    ["o"] = { cmd = "open_file_at_cursor", desc = "Open working-copy file under cursor" },
    gf = { cmd = "open_file_at_revision", desc = "Open file under cursor as of its change" },
    gF = { cmd = "open_file_menu", desc = "Open file menu (window/split/tab, revision or working copy)" },
    O = { cmd = "open_file_menu", desc = "Open file menu (window/split/tab, revision or working copy)" },
    v = { cmd = "switch_diff_viewer", desc = "Switch diff viewer preset" },
    G = { cmd = "show_global_flags", desc = "Toggle global flags", nowait = true },
    l = { cmd = "set_revset", desc = "Set custom revset" },
    d = { cmd = "describe", desc = "Edit description" },
    n = { cmd = "new_change", desc = "Create new change" },
    N = { cmd = "new_change_menu", desc = "New change options menu" },
    a = { cmd = "abandon_changes", desc = "Abandon change(s)" },
    A = { cmd = "absorb_changes", desc = "Absorb change(s)" },
    e = { cmd = "edit_change", desc = "Edit (checkout) change" },
    E = { cmd = "edit_change_menu", desc = "Edit change options menu" },
    u = { cmd = "undo", desc = "Undo last operation" },
    r = { cmd = "rebase_change", desc = "Rebase change" },
    s = { cmd = "squash_change", desc = "Squash into parent" },
    S = { cmd = "squash_to_target", desc = "Squash to target" },
    b = { cmd = "bookmark_change", desc = "Set/create bookmark" },
    B = { cmd = "bookmark_menu", desc = "Bookmark operations menu" },
    p = { cmd = "push_bookmarks", desc = "Push bookmarks" },
    P = { cmd = "push_bookmarks_and_create", desc = "Push and create bookmarks" },
    f = { cmd = "git_fetch", desc = "Fetch from remote" },
    F = { cmd = "pull_bookmark", desc = "Pull" },
    m = { cmd = "toggle_change", desc = "Toggle selection" },
    c = { cmd = "clear_selections", desc = "Clear all selections" },
  }
}

M.config = vim.deepcopy(default_config)

--- @class JJDiffTarget
--- @field revset string Revset covering the changes to diff
--- @field from_sha string? Commit the range starts from (exclusive base); set for presets needing shas
--- @field to_sha string? Commit the range ends at (inclusive); set for presets needing shas

--- @class JJDiffPreset
--- @field open fun(target: JJDiffTarget)
--- @field needs_shas boolean Whether `open` reads `from_sha`/`to_sha`, not only `revset`

--- Builds a diff target from changes in chronological order (oldest to newest).
--- Uses commit SHAs instead of change IDs to avoid issues with divergent changes.
--- A change on jj's root commit has no git parent: it starts from the empty tree.
--- @param changes JJChange[]
--- @return JJDiffTarget
M.diff_target_for_changes = function(changes)
  local commit_shas = vim.tbl_map(function(c) return c.commit_sha end, changes)
  return {
    revset = jj.make_revset(commit_shas),
    from_sha = changes[1].parent_is_root and jj.EMPTY_TREE or changes[1].commit_sha .. "~1",
    to_sha = changes[#changes].commit_sha,
  }
end

--- @type table<string, JJDiffPreset>
M.diff_presets = {
  difftastic = {
    needs_shas = false,
    open = function(target)
      vim.cmd("Difft " .. target.revset)
    end,
  },

  diffview = {
    needs_shas = true,
    open = function(target)
      -- From the merge-base; the empty tree has none, so it diffs directly
      local dots = target.from_sha == jj.EMPTY_TREE and ".." or "..."
      vim.cmd(string.format("DiffviewOpen %s%s%s", target.from_sha, dots, target.to_sha))
    end,
  },

  codediff = {
    needs_shas = true,
    open = function(target)
      vim.cmd(string.format("CodeDiff %s %s", target.from_sha, target.to_sha))
    end,
  },

  none = {
    needs_shas = false,
    open = function(_)
      vim.notify("No diff viewer configured", vim.log.levels.INFO)
    end,
  },
}

--- @return JJDiffPreset
local function get_diff_viewer()
  local preset = M.config.diff_preset

  local viewer = M.diff_presets[preset]
  if viewer then
    return viewer
  else
    vim.notify(
      string.format("Unknown diff viewer preset: '%s'. Using 'none'.", preset),
      vim.log.levels.WARN
    )
    return M.diff_presets.none
  end
end

--------------------------------------------------------------------------------
-- Multi Selection
--------------------------------------------------------------------------------

local ns_id = vim.api.nvim_create_namespace("jj_selections")

local function clear_selections()
  M.state.selected_changes = {}
  if M.state.log_buffer and vim.api.nvim_buf_is_valid(M.state.log_buffer) then
    -- Clear all extmarks for selections
    vim.api.nvim_buf_clear_namespace(M.state.log_buffer, ns_id, 0, -1)
  end
end

local function toggle_selection(change_id)
  if M.state.selected_changes[change_id] then
    M.state.selected_changes[change_id] = nil
  else
    M.state.selected_changes[change_id] = true
  end
end

local function get_selected_ids()
  return u.keys(M.state.selected_changes)
end

--- Get selected changes in chronological order (oldest to newest) by querying JJ
--- Used to ensure deterministic ordering for operations like diffview and squashing
--- @param callback fun(changes: JJChange[]) Callback with array of changes in chronological order (oldest to newest)
local function get_ordered_selected_changes(callback)
  local selected_ids = get_selected_ids()
  if #selected_ids == 0 then
    callback({})
    return
  end

  jj.get_changes_by_ids(selected_ids, function(changes)
    -- JJ log returns newest first, so reverse to get chronological order (oldest to newest)
    callback(u.reverse(changes))
  end)
end

--- Helper to extract change IDs from an array of changes
--- @param changes JJChange[] Array of changes
--- @return string[] Array of change IDs
local function extract_change_ids(changes)
  return vim.tbl_map(function(change)
    return change.change_id
  end, changes)
end

--------------------------------------------------------------------------------
-- Interacting with the log buffer
--------------------------------------------------------------------------------

--- Finds the header line of the change at cursor, walking upward from
--- description or file lines.
--- @return string? line The header line
--- @return string? change_id The change ID on it
local function change_line_at_cursor()
  local buf = M.state.log_buffer
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil, nil
  end

  local cur_line = vim.api.nvim_win_get_cursor(0)[1]
  for line_num = cur_line, 1, -1 do
    local line = vim.api.nvim_buf_get_lines(buf, line_num - 1, line_num, false)[1]
    if line then
      local change_id = jj.extract_change_id(line)
      if change_id and #change_id >= 4 then
        return line, change_id
      end
    end
  end
  return nil, nil
end

--- Extracts the change ID of the change at cursor, and when valid calls the
--- operation with it. If the cursor is on a description or file line (within
--- an expanded commit), walks upward to find the enclosing commit header.
--- @param operation fun(change_id: string) Function to call with the change ID
M.with_change_at_cursor = function(operation)
  local _, change_id = change_line_at_cursor()
  if change_id then
    operation(change_id)
  else
    vim.notify("Could not find change ID on current line", vim.log.levels.WARN)
  end
end

--- @class SelectChangeOpts
--- @field prompt string? Optional custom prompt text displayed at the bottom

--- Prompts the user to select a change from the log buffer and hit <CR> (or
--- <ESC> to cancel). When user makes a selection it calls the callback
--- function with the selected change_id
--- @param opts SelectChangeOpts Options for the selection prompt
--- @param cb fun(change_id: string) Callback function that receives the selected change ID
local function select_change(opts, cb)
  vim.notify(
    (opts.prompt or "Select destination change")
    .. " (navigate with j/k, <CR> to select, <Esc> to cancel)",
    vim.log.levels.INFO
  )

  local keymap_opts = { buffer = M.state.log_buffer, silent = true }

  vim.keymap.set("n", "<CR>", function()
    M.with_change_at_cursor(function(change_id)
      vim.keymap.del("n", "<CR>", { buffer = M.state.log_buffer })
      vim.keymap.del("n", "<Esc>", { buffer = M.state.log_buffer })
      cb(change_id)
    end)
  end, keymap_opts)

  vim.keymap.set("n", "<Esc>", function()
    vim.keymap.del("n", "<CR>", { buffer = M.state.log_buffer })
    vim.keymap.del("n", "<Esc>", { buffer = M.state.log_buffer })
    vim.notify("Selection cancelled", vim.log.levels.INFO)
  end, keymap_opts)
end

--------------------------------------------------------------------------------
-- Basic Operations
--------------------------------------------------------------------------------

local dialog_window = require("jujutsu-nvim.dialog_window")

local function execute_new_change(args, message, on_success, opts)
  opts = opts or {}
  local cmd = { "jj", "new" }
  if opts.no_edit then
    table.insert(cmd, "--no-edit")
  end
  if opts.ignore_immutable then
    table.insert(cmd, "--ignore-immutable")
  end
  vim.list_extend(cmd, args)

  local result = vim.system(cmd, { text = true }):wait()
  if result.code == 0 then
    vim.notify(message, vim.log.levels.INFO)
    if on_success then on_success() end
  else
    vim.notify("Command failed: " .. (result.stderr or ""), vim.log.levels.ERROR)
  end
end

local function new_change()
  local selected_ids = get_selected_ids()
  if #selected_ids > 0 then
    execute_new_change(
      { jj.make_revset(selected_ids) },
      "Created new change on " .. table.concat(selected_ids, ", "),
      function()
        clear_selections()
        M.log()
        vim.cmd.checktime()
      end
    )
  else
    M.with_change_at_cursor(function(change_id)
      execute_new_change(
        { change_id },
        "Created new change after " .. change_id,
        function()
          M.log()
          vim.cmd.checktime()
        end
      )
    end)
  end
end

local function new_change_menu_impl(change_id, no_edit, ignore_immutable)
  local no_edit_flag = no_edit and "✓ --no-edit" or "  --no-edit"
  local no_edit_hl = no_edit and "JJFlagEnabled" or "JJFlagDisabled"

  local ignore_immutable_flag = ignore_immutable and "✓ --ignore-immutable" or "  --ignore-immutable"
  local ignore_immutable_hl = ignore_immutable and "JJFlagEnabled" or "JJFlagDisabled"

  local options = {
    { key = 'a', label = 'Insert after', value = 'after' },
    { key = 'b', label = 'Insert before', value = 'before' },
    { key = 'e', label = no_edit_flag, value = 'toggle_no_edit', hl_group = no_edit_hl },
    { key = 'i', label = ignore_immutable_flag, value = 'toggle_ignore_immutable', hl_group = ignore_immutable_hl },
  }

  dialog_window.show_floating_options({
    prompt = 'New change options:',
    options = options,
    on_select = function(option)
      if option.value == 'toggle_no_edit' then
        -- Reopen the menu with toggled no_edit state
        new_change_menu_impl(change_id, not no_edit, ignore_immutable)
      elseif option.value == 'toggle_ignore_immutable' then
        -- Reopen the menu with toggled ignore_immutable state
        new_change_menu_impl(change_id, no_edit, not ignore_immutable)
      elseif option.value == 'after' then
        execute_new_change(
          { "-A", change_id },
          "Created new change after " .. change_id,
          function()
            M.log()
            vim.cmd.checktime()
          end,
          { no_edit = no_edit, ignore_immutable = ignore_immutable }
        )
      elseif option.value == 'before' then
        execute_new_change(
          { "-B", change_id },
          "Created new change before " .. change_id,
          function()
            M.log()
            vim.cmd.checktime()
          end,
          { no_edit = no_edit, ignore_immutable = ignore_immutable }
        )
      end
    end,
    on_cancel = function()
      vim.notify("New change cancelled", vim.log.levels.INFO)
    end
  })
end

local function new_change_menu()
  M.with_change_at_cursor(function(change_id)
    new_change_menu_impl(change_id, false, false)
  end)
end

local function describe(change_id)
  jj.get_changes_by_ids({ change_id }, function(changes)
    local description = changes[1].description
    capture_buffer.open({
      content = description,
      filetype = 'jjdescription',
      on_ready = function(_, _)
        if u.is_blank(description) then
          vim.cmd.startinsert()
        end
      end,
      on_submit = function(new_description)
        jj.describe(change_id, new_description, M.state.global_flags, function()
          vim.notify("Description updated for " .. change_id, vim.log.levels.INFO)
          M.log()
        end)
      end,
      on_abort = function()
        vim.notify("Aborted description edit", vim.log.levels.INFO)
      end
    })
  end)
end

local function abandon_changes()
  local selected_ids = get_selected_ids()

  local function abandon(changes, prompt, success_msg)
    dialog_window.confirm(
      prompt,
      function()
        jj.abandon_changes(jj.make_revset(changes), function()
          vim.notify(success_msg)
          clear_selections()
          M.log()
          vim.cmd.checktime()
        end)
      end,
      function()
        vim.notify("Abandon cancelled", vim.log.levels.INFO)
      end
    )
  end

  if #selected_ids > 0 then
    local prompt = string.format(
      "Abandon the following changes?\n\n%s",
      table.concat(
        vim.tbl_map(function(id) return "- " .. id end, selected_ids),
        "\n"
      )
    )
    abandon(selected_ids, prompt, string.format("Abandoned %d changes", #selected_ids)
  )
  else
    M.with_change_at_cursor(function(change_id)
      abandon(
        { change_id },
        string.format("Abandon change %s?", change_id:sub(1, 8)),
        string.format("Abandoned change %s", change_id:sub(1, 8))
      )
    end)
  end
end

local function absorb_changes()
  M.with_change_at_cursor(function(change_id)
    jj.absorb_change(change_id, function()
      -- Refresh log after closing the absorb output window
      M.log()
    end)
  end)
end

local function edit_change(change_id, opts)
  opts = opts or {}
  -- Merge global flags with local opts, with local opts taking precedence
  local merged_opts = vim.tbl_extend("force", M.state.global_flags, opts)
  jj.edit_change(change_id, function()
    vim.notify("Checked out change " .. change_id, vim.log.levels.INFO)
    M.log()
    vim.cmd.checktime()
  end, merged_opts)
end

local function edit_change_menu_impl(change_id, ignore_immutable)
  local ignore_immutable_flag = ignore_immutable and "✓ --ignore-immutable" or "  --ignore-immutable"
  local ignore_immutable_hl = ignore_immutable and "JJFlagEnabled" or "JJFlagDisabled"

  local options = {
    { key = 'e', label = 'Edit (checkout) change', value = 'edit' },
    { key = 'i', label = ignore_immutable_flag, value = 'toggle_ignore_immutable', hl_group = ignore_immutable_hl },
  }

  dialog_window.show_floating_options({
    prompt = 'Edit change options:',
    options = options,
    on_select = function(option)
      if option.value == 'toggle_ignore_immutable' then
        -- Reopen the menu with toggled ignore_immutable state
        edit_change_menu_impl(change_id, not ignore_immutable)
      elseif option.value == 'edit' then
        edit_change(change_id, { ignore_immutable = ignore_immutable })
      end
    end,
    on_cancel = function()
      vim.notify("Edit change cancelled", vim.log.levels.INFO)
    end
  })
end

local function edit_change_menu()
  M.with_change_at_cursor(function(change_id)
    edit_change_menu_impl(change_id, false)
  end)
end

local function undo()
  jj.undo(nil, function()
    vim.notify("Undid latest operation", vim.log.levels.INFO)
    M.log()
    vim.cmd.checktime()
  end)
end

local function prompt_and_set_revset()
  vim.ui.input({
    prompt = "Custom revset (empty to reset): ",
    default = ""
  }, function(input)
    if input == nil then
      vim.notify("Revset input cancelled", vim.log.levels.INFO)
      return
    end
    M.set_custom_revset(input)
  end)
end

local function switch_diff_viewer()
  local preset_names = { "difftastic", "diffview", "codediff", "none" }
  local current = M.config.diff_preset

  -- Build display items with current preset marked
  local items = vim.tbl_map(function(name)
    return name == current and name .. " (current)" or name
  end, preset_names)

  vim.ui.select(items, {
    prompt = "Select diff viewer preset:",
    format_item = function(item) return item end
  }, function(choice)
    if not choice then
      vim.notify("Diff viewer switch cancelled", vim.log.levels.INFO)
      return
    end

    -- Strip " (current)" suffix if present
    local preset = choice:match("^(%w+)") or choice
    M.config.diff_preset = preset
    vim.notify("Switched to diff viewer: " .. preset, vim.log.levels.INFO)
  end)
end

local function show_global_flags_menu()
  local ignore_immutable = M.state.global_flags.ignore_immutable
  local ignore_immutable_flag = ignore_immutable and "✓ --ignore-immutable" or "  --ignore-immutable"
  local ignore_immutable_hl = ignore_immutable and "JJFlagEnabled" or "JJFlagDisabled"

  local options = {
    { key = 'i', label = ignore_immutable_flag, value = 'toggle_ignore_immutable', hl_group = ignore_immutable_hl },
  }

  dialog_window.show_floating_options({
    prompt = 'Global flags (applied to rebase, squash, edit):',
    options = options,
    on_select = function(option)
      if option.value == 'toggle_ignore_immutable' then
        M.state.global_flags.ignore_immutable = not M.state.global_flags.ignore_immutable
        -- Reopen the menu with updated state
        show_global_flags_menu()
      end
    end,
    on_cancel = function()
      vim.notify("Global flags menu closed", vim.log.levels.INFO)
    end
  })
end

--------------------------------------------------------------------------------
-- Bookmarks
--------------------------------------------------------------------------------

local function bookmark_change(change_id)
  jj.get_bookmark_names(function(bookmarks)
    -- Add "Create new bookmark" option at the beginning
    local new_bookmark_name = "[Create new bookmark]"
    local items = { new_bookmark_name }
    vim.list_extend(items, bookmarks)

    vim.ui.select(items, {
      prompt = "Select bookmark:",
      format_item = function(item) return item end
    }, function(choice)
      if not choice then
        vim.notify("Bookmark cancelled", vim.log.levels.INFO)
        return
      end

      if choice == new_bookmark_name then
        vim.ui.input({ prompt = "New bookmark name: " }, function(bookmark_name)
          if not bookmark_name or bookmark_name == "" then
            vim.notify("Bookmark cancelled", vim.log.levels.INFO)
            return
          end

          jj.create_bookmark(bookmark_name, change_id, function()
            vim.notify("Created bookmark '" .. bookmark_name .. "' at " .. change_id, vim.log.levels.INFO)
            M.log()
          end)
        end)
      else
        jj.set_bookmark(choice, change_id, function()
          vim.notify("Moved bookmark '" .. choice .. "' to " .. change_id, vim.log.levels.INFO)
          M.log()
        end)
      end
    end)
  end)
end

local function bookmark_menu(change_id)
  jj.get_bookmarks_for_change(change_id, function(bookmarks)
    if #bookmarks == 0 then
      vim.notify("No bookmarks on change " .. change_id, vim.log.levels.WARN)
      return
    end

    local options = {
      { key = 'd', label = 'Delete bookmark', value = 'delete' },
      { key = 'r', label = 'Rename bookmark', value = 'rename' },
    }

    dialog_window.show_floating_options({
      prompt = 'Bookmark operations:',
      options = options,
      on_select = function(option)
        if option.value == 'delete' then
          -- Select which bookmark to delete
          vim.ui.select(bookmarks, {
            prompt = "Delete bookmark:",
            format_item = function(item) return item end
          }, function(bookmark)
            if not bookmark then
              vim.notify("Delete cancelled", vim.log.levels.INFO)
              return
            end

            dialog_window.confirm(
              string.format("Delete bookmark '%s'?", bookmark),
              function()
                jj.delete_bookmark(bookmark, function()
                  vim.notify("Deleted bookmark '" .. bookmark .. "'", vim.log.levels.INFO)
                  M.log()
                end)
              end,
              function()
                vim.notify("Delete cancelled", vim.log.levels.INFO)
              end
            )
          end)
        elseif option.value == 'rename' then
          -- Select which bookmark to rename
          vim.ui.select(bookmarks, {
            prompt = "Rename bookmark:",
            format_item = function(item) return item end
          }, function(bookmark)
            if not bookmark then
              vim.notify("Rename cancelled", vim.log.levels.INFO)
              return
            end

            vim.ui.input({ prompt = "New name for '" .. bookmark .. "': " }, function(new_name)
              if not new_name or new_name == "" then
                vim.notify("Rename cancelled", vim.log.levels.INFO)
                return
              end

              jj.rename_bookmark(bookmark, new_name, function()
                vim.notify("Renamed bookmark '" .. bookmark .. "' to '" .. new_name .. "'", vim.log.levels.INFO)
                M.log()
              end)
            end)
          end)
        end
      end,
      on_cancel = function()
        vim.notify("Bookmark operation cancelled", vim.log.levels.INFO)
      end
    })
  end)
end

local function push_bookmarks(opts)
  local selected_ids = get_selected_ids()
  if #selected_ids > 0 then
    jj.push_bookmarks_for_changes(
      jj.make_revset(selected_ids),
      { create = opts.create },
      function()
        vim.notify(
          string.format("Pushed bookmarks for %s",
          table.concat(selected_ids, ", ")
        ),
        vim.log.levels.INFO
      )
      M.log()
    end)
  else
    M.with_change_at_cursor(function(change_id)
      jj.push_bookmarks_for_changes(
        change_id,
        { create = opts.create },
        function()
          vim.notify("Pushed change " .. change_id, vim.log.levels.INFO)
          M.log()
        end
      )
    end)
  end
end

M.git_fetch = function()
  jj.git_fetch(function()
    vim.notify("Fetched from remote", vim.log.levels.INFO)
    M.log()
  end)
end

M.pull_bookmark = function()
  M.with_change_at_cursor(function(change_id)
    jj.get_bookmarks_for_change(change_id, function(bookmarks)
      if #bookmarks == 0 then
        vim.notify("No bookmarks on change " .. change_id, vim.log.levels.WARN)
        return
      end

      vim.ui.select(bookmarks, {
        prompt = "Pull bookmark:",
        format_item = function(item) return item end
      }, function(bookmark)
        if not bookmark then
          vim.notify("Pull cancelled", vim.log.levels.INFO)
          return
        end

        jj.pull_bookmark(bookmark, function()
          vim.notify("Pulled bookmark '" .. bookmark .. "' from remote", vim.log.levels.INFO)
          M.log()
          vim.cmd.checktime()
        end)
      end)
    end)
  end)
end

--------------------------------------------------------------------------------
-- Rebase operations
--------------------------------------------------------------------------------

local function prompt_source_type(cb)
  local options = {}
  for _, source_type in ipairs(jj.rebase_source_types) do
    table.insert(options, {
      key = source_type.key,
      label = source_type.label,
      value = source_type
    })
  end

  dialog_window.show_floating_options({
    prompt = 'Rebase source type:',
    options = options,
    on_select = function(option) cb(option.value) end,
    on_cancel = function()
      vim.notify("Rebase cancelled", vim.log.levels.INFO)
    end
  })
end

local function prompt_destination_type(cb)
  local options = {}
  for _, dest_type in ipairs(jj.rebase_destination_types) do
    table.insert(options, {
      key = dest_type.key,
      label = dest_type.label,
      value = dest_type
    })
  end

  dialog_window.show_floating_options({
    prompt = 'Rebase destination type:',
    options = options,
    on_select = function(option) cb(option.value) end,
    on_cancel = function()
      vim.notify("Rebase cancelled", vim.log.levels.INFO)
    end
  })
end

local function execute_rebase(source_ids, source_type, dest_id, dest_type)
  jj.execute_rebase(source_ids, source_type, dest_id, dest_type, M.state.global_flags, function()
    clear_selections()
    M.log()
    vim.cmd.checktime()
  end)
end

local function rebase_change()
  M.with_change_at_cursor(function (change_at_cursor_id)
    local source_ids = get_selected_ids()
    if #source_ids > 0 then
      prompt_destination_type(function(dest_type)
        execute_rebase(source_ids, jj.rebase_source_types[1], change_at_cursor_id, dest_type)
      end)
    else
      prompt_source_type(function(source_type)
        select_change({ prompt = "Select change to rebase onto" }, function(dest_id)
          prompt_destination_type(function(dest_type)
            execute_rebase({ change_at_cursor_id }, source_type, dest_id, dest_type)
          end)
        end)
      end)
    end
  end)
end

--------------------------------------------------------------------------------
-- Diff operations
--------------------------------------------------------------------------------

local function handle_divergent_change(change_id, on_commit_selected)
  jj.get_divergent_commits(change_id, function(is_divergent, changes)
    if not is_divergent then
      -- Not divergent, just use the change_id
      on_commit_selected({ change_id }, false)
      return
    end

    -- Build options for each divergent commit
    local options = {}
    for i, commit in ipairs(changes) do
      table.insert(options, {
        key = tostring(i),
        label = string.format(
          "%s - %s",
          commit.commit_sha:sub(1, 12),
          commit.description:match("^[^\n]*") or "(no description)"
        ),
        value = commit
      })
    end

    -- Add option to compare divergent commits
    table.insert(options, {
      key = 'd',
      label = 'Show diff between divergent commits',
      value = 'diff'
    })

    dialog_window.show_floating_options({
      prompt = string.format('Divergent change detected (%d commits):', #changes),
      options = options,
      on_select = function(option)
        if option.value == 'diff' then
          on_commit_selected(changes, true)
        else
          on_commit_selected({ option.value }, true)
        end
      end,
      on_cancel = function()
        vim.notify("Selection cancelled", vim.log.levels.INFO)
      end
    })
  end)
end

local function open_diff_for_changes()
  local viewer = get_diff_viewer()
  local function open(changes)
    viewer.open(M.diff_target_for_changes(changes))
  end
  if #get_selected_ids() > 0 then
    get_ordered_selected_changes(open)
  else
    M.with_change_at_cursor(function(change_id)
      handle_divergent_change(change_id, function(items, is_commit_data)
        if is_commit_data then
          -- Items are already JJChange objects
          open(items)
        else
          -- Items are change IDs, need to fetch the changes first
          jj.get_changes_by_ids(items, open)
        end
      end)
    end)
  end
end

--- Diffs a branch against a base, starting from the change at cursor.
--- Selections are ignored.
local function diff_branch()
  local function pick(cursor)
    -- The base picker offers the changes the log view shows
    branch_diff.read_context(cursor, M.state.custom_revset, function(ctx)
      branch_diff.pick(ctx, function(branch, base)
        branch_diff.open(branch.ref, base.ref, get_diff_viewer())
      end)
    end)
  end

  local line, change_id = change_line_at_cursor()
  if not line then
    pick(nil)
    return
  end
  -- The commit id pins a divergent change to the commit on the line
  jj.get_change(jj.extract_commit_id(line) or change_id, pick)
end

-- <CR> dispatcher: on a file line, open native diff for that file; otherwise
-- fall back to the configured whole-change diff viewer.
local function on_enter()
  local meta = log_view.get_meta_at_cursor(M.state.log_window)
  if meta and meta.kind == "file" then
    log_view.open_diff_at_cursor(M.state.log_window)
  else
    open_diff_for_changes()
  end
end

--------------------------------------------------------------------------------
-- Squash operations
--------------------------------------------------------------------------------

--- Describe and squash changes with their descriptions combined
--- @param source_changes JJChange[] Array of source changes to squash (in chronological order)
--- @param target_change JJChange Target change to squash into
local function describe_and_squash_changes(source_changes, target_change)
  local source_ids = extract_change_ids(source_changes)
  local target_id = target_change.change_id

  -- Combine all changes for description display
  local all_changes = vim.list_extend({}, source_changes)
  table.insert(all_changes, target_change)

  local change_descriptions = {}
  for _, change in ipairs(all_changes) do
    if vim.trim(change.description) ~= "" then
      table.insert(
        change_descriptions,
        string.format("JJ: %s\n%s", change.change_id, change.description)
      )
    end
  end

  capture_buffer.open({
    content = table.concat(change_descriptions, "\n"),
    filetype = 'jjdescription',
    extra_help_text = string.format(
      "JJ: Squashing %d %s into %s. Enter a description for the combined commit.",
      #source_ids, #source_ids == 1 and "change" or "changes", target_id
    ),

    on_submit = function(message)
      jj.execute_squash(source_ids, target_id, message, M.state.global_flags, function()
        clear_selections()
        M.log()
      end)
    end,

    on_abort = function()
      vim.notify("Squash cancelled", vim.log.levels.INFO)
    end
  })
end

local function squash_change()
  M.with_change_at_cursor(function(cursor_change_id)
    local selected_ids = get_selected_ids()
    if #selected_ids > 0 then
      -- Get ordered changes and target change for deterministic squashing
      get_ordered_selected_changes(function(ordered_changes)
        jj.get_changes_by_ids({ cursor_change_id }, function(target_changes)
          describe_and_squash_changes(u.reverse(ordered_changes), target_changes[1])
        end)
      end)
    else
      -- For single change, fetch both source and target (parent)
      jj.get_changes_by_ids({ cursor_change_id, cursor_change_id .. "-" }, function(changes)
        -- changes[1] is source, changes[2] is target (parent)
        describe_and_squash_changes({ changes[1] }, changes[2])
      end)
    end
  end)
end

-- Squash change into custom target
local function squash_to_target(change_id)
  select_change({ prompt = "Select target to squash into" }, function(target_id)
    jj.get_changes_by_ids({ change_id }, function(changes)
      jj.get_changes_by_ids({ target_id }, function(target_changes)
        describe_and_squash_changes(changes, target_changes[1])
      end)
    end)
  end)
end

--------------------------------------------------------------------------------
-- Selection UI
--------------------------------------------------------------------------------

local function is_navigable_line(line_num)
  local meta = log_view.get_meta_at_line(line_num)
  if meta and (meta.kind == "header" or meta.kind == "file") then
    return true
  end
  -- Fallback for buffers not rendered by log_view (defensive).
  if not meta then
    local line = vim.api.nvim_buf_get_lines(M.state.log_buffer, line_num - 1, line_num, false)[1]
    return line ~= nil and jj.extract_change_id(line) ~= nil
  end
  return false
end

-- Navigate to next change header or expanded file line
local function jump_to_next_change()
  local current_line = vim.api.nvim_win_get_cursor(0)[1]
  local total_lines = vim.api.nvim_buf_line_count(M.state.log_buffer)

  for line_num = current_line + 1, total_lines do
    if is_navigable_line(line_num) then
      vim.api.nvim_win_set_cursor(0, { line_num, 0 })
      return
    end
  end
end

-- Navigate to previous change header or expanded file line
local function jump_to_prev_change()
  local current_line = vim.api.nvim_win_get_cursor(0)[1]

  for line_num = current_line - 1, 1, -1 do
    if is_navigable_line(line_num) then
      vim.api.nvim_win_set_cursor(0, { line_num, 0 })
      return
    end
  end
end

-- Navigate to the line representing the current change
local function jump_to_current_change(ignore_not_found)
  jj.get_changes("@", function(changes)
    if #changes ~= 1 then
      return
    end
    local current_change_id = changes[1].change_id
    local total_lines = vim.api.nvim_buf_line_count(M.state.log_buffer)
    for line_num = 1, total_lines do
      local line = vim.api.nvim_buf_get_lines(M.state.log_buffer, line_num - 1, line_num, false)[1]
      local line_change_id = jj.extract_change_id(line)
      if line_change_id and jj.change_ids_match(line_change_id, current_change_id) then
        vim.api.nvim_win_set_cursor(M.state.log_window, { line_num, 0 })
        return
      end
    end
    if not ignore_not_found then
      vim.notify("The current change " .. " does not appear in the revset", vim.log.levels.ERROR)
    end
  end)
end

-- Update visual indicators for selections
local function update_selection_display()
  vim.api.nvim_buf_clear_namespace(M.state.log_buffer, ns_id, 0, -1)

  -- Add visual indicators for each selected change
  local lines = vim.api.nvim_buf_get_lines(M.state.log_buffer, 0, -1, false)
  for i, line in ipairs(lines) do
    local change_id = jj.extract_change_id(line)
    if change_id and M.state.selected_changes[change_id] then
      -- Add checkmark at the start of the line
      vim.api.nvim_buf_set_extmark(M.state.log_buffer, ns_id, i - 1, 0, {
        virt_text = {{ "✓ ", "DiffAdd" }},
        virt_text_pos = "overlay",
      })
      -- Highlight the line
      vim.api.nvim_buf_add_highlight(M.state.log_buffer, ns_id, "Visual", i - 1, 0, -1)
    end
  end

  -- Update status message
  local count = #get_selected_ids()
  if count > 0 then
    vim.notify(string.format("%d change%s selected", count, count == 1 and "" or "s"), vim.log.levels.INFO)
  end
end

-- Toggle selection of the change at cursor (header, description or file line)
local function toggle_selection_at_cursor()
  M.with_change_at_cursor(function(change_id)
    toggle_selection(change_id)
    update_selection_display()
    jump_to_next_change()
  end)
end

--------------------------------------------------------------------------------
-- Log view and keymaps
--------------------------------------------------------------------------------

local terminal_buffer = require("jujutsu-nvim.terminal_buffer")

-- Cleanup jj window and buffer
local function close_jj_window()
  -- Close window first, which will trigger buffer cleanup if bufhidden=wipe
  if M.state.log_window and vim.api.nvim_win_is_valid(M.state.log_window) then
    vim.api.nvim_win_close(M.state.log_window, true)
  end
  -- Force delete buffer if it still exists (ensures terminal buffer is wiped)
  if M.state.log_buffer and vim.api.nvim_buf_is_valid(M.state.log_buffer) then
    vim.api.nvim_buf_delete(M.state.log_buffer, { force = true })
  end

  -- Clean up any orphaned JJ terminal buffers
  -- This catches buffers that weren't properly cleaned up in previous sessions
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      -- Match both term:// buffers and renamed [JJ] buffers
      if name:match("term://.*jj.*%-%-no%-pager") or name:match("%[JJ") or name:match("JJ Log") or name:match("JJ:") then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
  end

  M.state = default_state
  log_view.reset()
end

local function run_in_jj_window(args, title, setup_keymaps_fn)
  terminal_buffer.run_command_in_terminal_window(args, {
    buf = M.state.log_buffer,
    window = M.state.log_window,
    title = title,
    on_ready = function(window, buffer)
      M.state.log_buffer = buffer
      M.state.log_window = window
      setup_keymaps_fn(buffer, window)
    end,
    on_close = function()
      M.state.log_window = nil
      M.state.log_buffer = nil
    end
  })
end

local function run_in_jj_log_window(args, title, setup_keymaps_fn, on_content_loaded)
  terminal_buffer.run_command_in_plain_buffer(args, {
    buf = M.state.log_buffer,
    window = M.state.log_window,
    title = title,
    on_ready = function(window, buffer)
      M.state.log_buffer = buffer
      M.state.log_window = window
      -- Use explicit scope=local. `vim.wo[win].opt = val` in current Neovim
      -- behaves like `:set` (mutates the global value too), which would also
      -- turn off line numbers in any diff/file split we spawn later.
      vim.api.nvim_set_option_value("number", false, { scope = "local", win = window })
      vim.api.nvim_set_option_value("relativenumber", false, { scope = "local", win = window })
      setup_keymaps_fn(buffer, window)
    end,
    process_output = log_view.process_output,
    on_content_loaded = on_content_loaded,
    on_close = function()
      M.state.log_window = nil
      M.state.log_buffer = nil
    end,
  })
end

local function open_file_menu_impl(file_info, block, use_working_copy)
  local options = {
    { key = 'f', label = 'Open in window', value = 'window' },
    { key = 's', label = 'Open in split', value = 'split' },
    { key = 'v', label = 'Open in vertical split', value = 'vsplit' },
    { key = 't', label = 'Open in new tab', value = 'tab' },
  }
  -- The working copy change has no separate snapshot: always the file on disk.
  if not block.is_working_copy then
    table.insert(options, {
      key = 'w',
      label = use_working_copy and "✓ working copy version" or "  working copy version",
      value = 'toggle_working_copy',
      hl_group = use_working_copy and "JJFlagEnabled" or "JJFlagDisabled",
    })
  end

  local version = (use_working_copy or block.is_working_copy)
    and "working copy" or ("revision " .. block.change_id)
  dialog_window.show_floating_options({
    prompt = string.format("Open %s (%s):", file_info.new_path or file_info.path, version),
    options = options,
    on_select = function(option)
      if option.value == 'toggle_working_copy' then
        open_file_menu_impl(file_info, block, not use_working_copy)
      else
        log_view.open_file_at_cursor(M.state.log_window, {
          source = use_working_copy and "working_copy" or "revision",
          target = option.value,
        })
      end
    end,
  })
end

local function open_file_menu()
  local file_info, block = log_view.get_file_at_cursor(M.state.log_window)
  if not file_info or not block then
    vim.notify("Cursor not on a file line", vim.log.levels.WARN)
    return
  end
  open_file_menu_impl(file_info, block, false)
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

local actions = {
  ["show_help"] = function() help_window.show(M.config.keymap, M.config.help_position) end,
  ["quit"] = close_jj_window,
  ["jump_to_next_change"] = jump_to_next_change,
  ["jump_to_prev_change"] = jump_to_prev_change,
  ["jump_to_current_change"] = jump_to_current_change,
  ["refresh"] = function() M.log() end,
  ["undo"] = undo,
  ["set_revset"] = prompt_and_set_revset,
  ["switch_diff_viewer"] = switch_diff_viewer,
  ["show_global_flags"] = show_global_flags_menu,
  ["open_diff"] = on_enter,
  ["diff_branch"] = diff_branch,
  ["toggle_inline_files"] = function()
    log_view.toggle_at_cursor(M.state.log_buffer, M.state.log_window)
    update_selection_display()
  end,
  ["open_file_at_cursor"] = function()
    log_view.open_file_at_cursor(M.state.log_window, { source = "working_copy", target = "window" })
  end,
  ["open_file_at_revision"] = function()
    log_view.open_file_at_cursor(M.state.log_window, { source = "revision", target = "window" })
  end,
  ["open_file_menu"] = open_file_menu,
  ["describe"] = function() M.with_change_at_cursor(describe) end,
  ["new_change"] = new_change,
  ["new_change_menu"] = new_change_menu,
  ["abandon_changes"] = abandon_changes,
  ["absorb_changes"] = absorb_changes,
  ["edit_change"] = function() M.with_change_at_cursor(edit_change) end,
  ["edit_change_menu"] = edit_change_menu,
  ["rebase_change"] = rebase_change,
  ["squash_change"] = squash_change,
  ["squash_to_target"] = function() M.with_change_at_cursor(squash_to_target) end,
  ["bookmark_change"] = function() M.with_change_at_cursor(bookmark_change) end,
  ["bookmark_menu"] = function() M.with_change_at_cursor(bookmark_menu) end,
  ["push_bookmarks"] = function() push_bookmarks({}) end,
  ["push_bookmarks_and_create"] = function() push_bookmarks({ create = true }) end,
  ["git_fetch"] = M.git_fetch,
  ["pull_bookmark"] = M.pull_bookmark,
  ["toggle_change"] = toggle_selection_at_cursor,
  ["clear_selections"] = function()
    clear_selections()
    update_selection_display()
    vim.notify("Cleared all selections", vim.log.levels.INFO)
  end,
}

--- Setup jujutsu.nvim with user configuration
--- @param user_config JJConfig? User configuration to merge with defaults
function M.setup(user_config)
  M.config = vim.tbl_deep_extend("force", default_config, user_config or {})
  -- Coerce missing binding descriptions
  for _, binding in pairs(M.config.keymap) do
    if type(binding) == "table" and not binding.desc then
      binding.desc = (type(binding.cmd) == "string" and binding.cmd) or "Unnamed custom command"
    end
  end
end

--- Open jj log view
--- @param args string[]? Additional arguments to pass to jj log
function M.log(args)
  args = args or {}
  local log_args = { "log", "-s" }

  -- Add custom revset if set
  if M.state.custom_revset then
    table.insert(log_args, "-r")
    table.insert(log_args, M.state.custom_revset)
  end

  vim.list_extend(log_args, args)

  -- Capture current working-copy change_id; on first open also auto-expand `@`.
  -- A non-nil log_buffer indicates a refresh into the existing window.
  local is_first_open = M.state.log_buffer == nil
  log_view.prepare_open(is_first_open)

  run_in_jj_log_window(log_args, "JJ Log", function(buf)
    -- Bind keymaps
    for key, binding in pairs(M.config.keymap) do
      if binding ~= false then
        vim.keymap.set(
          "n", key, actions[binding.cmd] or binding.cmd,
          { buffer = buf, silent = true, nowait = true, desc = "JJ: " .. binding.desc }
        )
      end
    end
  end, function()
    jump_to_current_change(true)
  end)
end

--- Run any jj command interactively
--- @param args_str string? Command arguments as a string (prompts if nil)
function M.run(args_str)
  if not args_str or args_str == "" then
    vim.ui.input({ prompt = "jj command: " }, function(input)
      if input then M.run(input) end
    end)
    return
  end

  local args = vim.split(args_str, "%s+")

  run_in_jj_window(args, "JJ: " .. args_str, function(buf)
    vim.keymap.set("n", "q", ":close<CR>", { buffer = buf, silent = true, desc = "JJ: Close window" })
  end)
end

M.set_custom_revset = function(revset)
  if u.is_blank(revset) then
    M.state.custom_revset = nil
    vim.notify("Revset reset to default", vim.log.levels.INFO)
  else
    M.state.custom_revset = revset
    vim.notify("Revset set to: " .. revset, vim.log.levels.INFO)
  end
  clear_selections()
  M.log()
end

return M
