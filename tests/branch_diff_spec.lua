local branch_diff = require("jujutsu-nvim.branch_diff")
local jj = require("jujutsu-nvim.jujutsu")

local helpers = require("helpers")
local eq, in_temp_dir = helpers.eq, helpers.in_temp_dir

local function labels(options)
  return vim.tbl_map(function(o) return o.label end, options)
end

local cursor = {
  change_id = "kxqpmzry",
  commit_sha = "1a2b3c4d5e6f7a8b9c0d1a2b3c4d5e6f7a8b9c0d",
  description = "Add branch diff",
  is_working_copy = false,
}

local A, B, M = ("a"):rep(40), ("b"):rep(40), ("e"):rep(40)

-- In `jj bookmark list` order: `feat-2@origin` is behind `feat-2`, which sits on
-- the cursor; `main`, `main@origin` and `release` coincide.
local bookmarks = {
  { name = "feat-1", commit_sha = A, description = "Add feat 1" },
  { name = "feat-1", remote = "origin", commit_sha = A, description = "Add feat 1" },
  { name = "feat-2", commit_sha = cursor.commit_sha, description = "Add branch diff" },
  { name = "feat-2", remote = "origin", commit_sha = B, description = "Old feat 2" },
  { name = "main", commit_sha = M, description = "" },
  { name = "main", remote = "origin", commit_sha = M, description = "" },
  { name = "release", commit_sha = M, description = "" },
}

local elsewhere = vim.tbl_extend("force", cursor, { commit_sha = ("f"):rep(40) })

--- Stubs vim.ui.select and vim.notify; `answers` picks an option index per
--- picker (nil cancels). Returns the prompts, the offered labels and notifications.
local function with_pickers(answers, fn)
  local seen = { prompts = {}, labels = {}, notes = {} }
  local orig_select, orig_notify = vim.ui.select, vim.notify
  vim.ui.select = function(items, opts, on_choice)
    table.insert(seen.prompts, opts.prompt)
    table.insert(seen.labels, vim.tbl_map(opts.format_item, items))
    local answer = answers[#seen.prompts]
    on_choice(answer and items[answer] or nil)
  end
  vim.notify = function(msg, level)
    assert(level == vim.log.levels.ERROR, msg)
    table.insert(seen.notes, msg)
  end
  local ok, err = pcall(fn)
  vim.ui.select, vim.notify = orig_select, orig_notify
  assert(ok, err)
  return seen
end

--- Runs `fn` inside a throwaway jj repo holding `main ← a ← b`, with a second
--- head `c` on `main`. Passes the commit ids by name.
local function in_repo(fn)
  in_temp_dir(function(run, sha)
    run("git", "init", ".")
    run("describe", "-m", "main")
    run("bookmark", "create", "main", "-r", "@")
    run("new", "-m", "a")
    vim.fn.writefile({ "a" }, "a")
    run("new", "-m", "b")
    vim.fn.writefile({ "b" }, "b")
    run("new", "main", "-m", "c")
    vim.fn.writefile({ "c" }, "c")
    fn({
      main = sha("main"),
      a = sha("description(exact:'a\n')"),
      b = sha("description(exact:'b\n')"),
      c = sha("description(exact:'c\n')"),
    }, run)
  end)
end

--- The targets opened, and a maker of a preset recording them
local function capture_viewer()
  local targets = {}
  return targets, function(needs_shas)
    return { needs_shas = needs_shas, open = function(target) table.insert(targets, target) end }
  end
end

--- A graph from `{ id = { parents, bookmarks } }`; ids are single letters, made
--- full commit ids. Parents not listed are outside the graph (at or below trunk).
local function graph(nodes)
  local g = {}
  for id, node in pairs(nodes) do
    g[id:rep(40)] = {
      parents = vim.tbl_map(function(p) return p:rep(40) end, node[1]),
      bookmarks = node[2] or {},
    }
  end
  return g
end

--- The found commits, back to their single letter
local function parents_of(g, id)
  return vim.tbl_map(function(sha) return sha:sub(1, 1) end, branch_diff.parent_commits(g, id:rep(40)))
end

--- Runs `fn` in a temp repo with a bare `origin` it pushes to; `main` is pushed
--- first, so it is trunk.
local function in_pushed_repo(fn)
  in_temp_dir(function(run, sha, dir)
    vim.system({ "git", "init", "--bare", "-q", dir .. "/origin.git" }):wait()
    vim.fn.mkdir(dir .. "/repo", "p")
    vim.fn.chdir(dir .. "/repo")
    run("git", "init", "--colocate", ".")
    run("git", "remote", "add", "origin", dir .. "/origin.git")
    run("describe", "-m", "main")
    run("bookmark", "create", "main", "-r", "@")
    run("git", "push", "-b", "main")
    fn(run, sha)
  end)
end

--- Reads the context with the cursor on `rev`, as `D` does
local function context_at(rev)
  local cursor, ctx
  jj.get_change(rev, function(ch) cursor = ch end)
  branch_diff.read_context(cursor, nil, function(c) ctx = c end)
  return ctx
end

local function capture_notify(fn)
  local notes, orig = {}, vim.notify
  vim.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
  local ok, err = pcall(fn)
  vim.notify = orig
  assert(ok, err)
  return notes
end

return {
  ["the branch picker offers the change at the cursor"] = function()
    eq(labels(branch_diff.branch_options({ cursor = cursor })),
      { "kxqpmzry (current change)  1a2b3c4d  Add branch diff" })
  end,

  ["the current change tag mentions @ on the working copy"] = function()
    local wc = vim.tbl_extend("force", cursor, { is_working_copy = true, description = "" })
    eq(labels(branch_diff.branch_options({ cursor = wc })),
      { "kxqpmzry (current change, @)  1a2b3c4d  (no description set)" })
  end,

  ["the change at the cursor stands for its commit id"] = function()
    eq(branch_diff.branch_options({ cursor = cursor })[1].ref, cursor.commit_sha)
  end,

  ["without a change at the cursor there is no current-change option"] = function()
    eq(branch_diff.branch_options({}), {})
  end,

  ["a bookmark group on the cursor's change replaces the change option"] = function()
    local options = branch_diff.branch_options({ cursor = cursor, bookmarks = bookmarks })
    eq(labels(options), {
      "feat-2 (current change)  1a2b3c4d  Add branch diff",
      "feat-1 feat-1@origin  aaaaaaaa  Add feat 1",
      "feat-2@origin  bbbbbbbb  Old feat 2",
      "main release main@origin  eeeeeeee  (no description set)",
    })
    eq(vim.tbl_map(function(o) return o.ref end, options), { "feat-2", "feat-1", "feat-2@origin", "main" })
  end,

  ["without a bookmark on the cursor's change every group follows the change"] = function()
    eq(labels(branch_diff.branch_options({ cursor = elsewhere, bookmarks = bookmarks })), {
      "kxqpmzry (current change)  ffffffff  Add branch diff",
      "feat-1 feat-1@origin  aaaaaaaa  Add feat 1",
      "feat-2  1a2b3c4d  Add branch diff",
      "feat-2@origin  bbbbbbbb  Old feat 2",
      "main release main@origin  eeeeeeee  (no description set)",
    })
  end,

  ["groups are ordered by their first bookmark in the list"] = function()
    local listed = {
      { name = "a", remote = "origin", commit_sha = B, description = "b" },
      { name = "b", commit_sha = A, description = "a" },
      { name = "c", commit_sha = B, description = "b" },
    }
    eq(labels(branch_diff.branch_options({ bookmarks = listed })), {
      "c a@origin  bbbbbbbb  b",
      "b  aaaaaaaa  a",
    })
  end,

  ["the base picker offers trunk() then every other group"] = function()
    local ctx = { cursor = cursor, bookmarks = bookmarks }
    local options = branch_diff.base_options(ctx, branch_diff.branch_options(ctx)[1])
    eq(labels(options), {
      "trunk()",
      "feat-1 feat-1@origin  aaaaaaaa  Add feat 1",
      "feat-2@origin  bbbbbbbb  Old feat 2",
      "main release main@origin  eeeeeeee  (no description set)",
    })
  end,

  ["the base picker for a change without bookmarks offers every group"] = function()
    local ctx = { cursor = elsewhere, bookmarks = bookmarks }
    eq(#branch_diff.base_options(ctx, branch_diff.branch_options(ctx)[1]), 5)
  end,

  ["a picked group is named by its first name in the base prompt"] = function()
    local picked
    local seen = with_pickers({ 3, 2 }, function()
      branch_diff.pick({ cursor = cursor, bookmarks = bookmarks }, function(branch, base)
        picked = { branch.ref, base.ref }
      end)
    end)
    eq(seen.prompts, { "Diff branch", "Diff feat-2@origin from its fork point with" })
    eq(picked, { "feat-2@origin", "feat-1" })
  end,

  ["a bookmark diffed against another opens the same range in each preset"] = function()
    in_repo(function(c, run)
      run("bookmark", "create", "feat", "-r", c.b)
      run("bookmark", "create", "other", "-r", c.c)
      local presets = require("jujutsu-nvim").diff_presets
      local cmds, orig_cmd = {}, vim.cmd
      vim.cmd = function(cmd) table.insert(cmds, cmd) end
      local ok, err = pcall(function()
        for _, preset in ipairs({ "difftastic", "diffview", "codediff" }) do
          branch_diff.read_context(nil, nil, function(ctx)
            with_pickers({ 1, 3 }, function()
              branch_diff.pick(ctx, function(branch, base)
                branch_diff.open(branch.ref, base.ref, presets[preset])
              end)
            end)
          end)
        end
      end)
      vim.cmd = orig_cmd
      assert(ok, err)
      eq(cmds, {
        "Difft fork_point(other | feat)..feat",
        string.format("DiffviewOpen %s...%s", c.main, c.b),
        string.format("CodeDiff %s %s", c.main, c.b),
      })
    end)
  end,

  ["the base picker offers trunk()"] = function()
    local branch = branch_diff.branch_options({ cursor = cursor })[1]
    eq(labels(branch_diff.base_options({ cursor = cursor }, branch)), { "trunk()" })
    eq(branch_diff.base_options({ cursor = cursor }, branch)[1].ref, "trunk()")
  end,

  ["the base picker ends with the log's changes, in log order"] = function()
    local wc = { change_id = "wwwwwwww", commit_sha = "fedcba9876543210", description = "Wip",
      bookmarks = {}, is_working_copy = true }
    local other = { change_id = "oooooooo", commit_sha = "0123456789abcdef", description = "",
      bookmarks = { "feat-1", "feat-1@origin" }, is_working_copy = false }
    local at_cursor = vim.tbl_extend("force", cursor, { bookmarks = {} })
    local ctx = { cursor = cursor, log_changes = { wc, at_cursor, other } }
    local branch = branch_diff.branch_options(ctx)[1]
    eq(labels(branch_diff.base_options(ctx, branch)), {
      "trunk()",
      "wwwwwwww  fedcba98  Wip",
      "kxqpmzry (current change)  1a2b3c4d  Add branch diff",
      "oooooooo  01234567  feat-1 feat-1@origin  (no description set)",
    })
  end,

  ["the cursor change in the log carries @ when it is the working copy"] = function()
    local wc = vim.tbl_extend("force", cursor, { bookmarks = { "feat" }, is_working_copy = true })
    local ctx = { cursor = wc, log_changes = { wc } }
    local options = branch_diff.base_options(ctx, branch_diff.branch_options(ctx)[1])
    eq(options[#options].label, "kxqpmzry (current change, @)  1a2b3c4d  feat  Add branch diff")
  end,

  ["a log change as base stands for its commit id"] = function()
    local divergent = vim.tbl_extend("force", cursor, { bookmarks = {} })
    local ctx = { log_changes = { divergent } }
    local base = branch_diff.base_options(ctx, { ref = "x", name = "x" })[2]
    eq({ base.ref, base.name }, { cursor.commit_sha, "kxqpmzry" })
  end,

  ["the log's changes are read from jj in log order"] = function()
    in_repo(function(c)
      local changes
      jj.get_log_changes("all()", function(chs) changes = chs end)
      eq(vim.tbl_map(function(ch) return ch.commit_sha end, changes),
        { c.c, c.b, c.a, c.main, string.rep("0", 40) })
      eq({ changes[1].is_working_copy, changes[1].description, changes[1].bookmarks },
        { true, "c", {} })
      eq({ changes[4].is_working_copy, changes[4].bookmarks }, { false, { "main" } })
    end)
  end,

  ["a custom log revset offers only its changes"] = function()
    in_repo(function(c)
      local changes
      jj.get_log_changes("main..", function(chs) changes = chs end)
      eq(vim.tbl_map(function(ch) return ch.commit_sha end, changes), { c.c, c.b, c.a })
    end)
  end,

  ["picking a log change as base diffs the branch from their fork point"] = function()
    in_repo(function(c)
      local log_changes
      jj.get_log_changes("all()", function(chs) log_changes = chs end)
      local ctx = { cursor = log_changes[2], log_changes = log_changes }
      local picked
      with_pickers({ 1, 2 }, function()
        branch_diff.pick(ctx, function(branch, base) picked = { branch.ref, base.ref } end)
      end)
      eq(picked, { c.b, c.c })
      local targets, viewer = capture_viewer()
      branch_diff.open(picked[1], picked[2], viewer(true))
      branch_diff.open(picked[1], picked[2], viewer(false))
      local revset = string.format("fork_point(%s | %s)..%s", c.c, c.b, c.b)
      eq(targets, {
        { revset = revset, from_sha = c.main, to_sha = c.b },
        { revset = revset },
      })
    end)
  end,

  ["picking a branch then a base hands both on"] = function()
    local picked
    local seen = with_pickers({ 1, 1 }, function()
      branch_diff.pick({ cursor = cursor }, function(branch, base) picked = { branch.ref, base.ref } end)
    end)
    eq(seen.prompts, { "Diff branch", "Diff kxqpmzry from its fork point with" })
    eq(picked, { cursor.commit_sha, "trunk()" })
  end,

  ["cancelling the branch picker ends the flow silently"] = function()
    local picked = false
    local seen = with_pickers({}, function()
      branch_diff.pick({ cursor = cursor }, function() picked = true end)
    end)
    eq({ #seen.prompts, picked, seen.notes }, { 1, false, {} })
  end,

  ["cancelling the base picker ends the flow silently"] = function()
    local picked = false
    local seen = with_pickers({ 1 }, function()
      branch_diff.pick({ cursor = cursor }, function() picked = true end)
    end)
    eq({ #seen.prompts, picked, seen.notes }, { 2, false, {} })
  end,

  ["the diff spans the branch from its fork point with the base"] = function()
    in_repo(function(c)
      local targets, viewer = capture_viewer()
      branch_diff.open(c.b, c.c, viewer(true))
      eq(targets, { {
        revset = string.format("fork_point(%s | %s)..%s", c.c, c.b, c.b),
        from_sha = c.main,
        to_sha = c.b,
      } })
    end)
  end,

  ["presets without shas get only the revset"] = function()
    local targets, viewer = capture_viewer()
    branch_diff.open("abc", "trunk()", viewer(false))
    eq(targets, { { revset = "fork_point(trunk() | abc)..abc" } })
  end,

  ["a branch with several heads is refused"] = function()
    in_repo(function(c)
      local targets, viewer = capture_viewer()
      local notes = capture_notify(function()
        branch_diff.open(c.b .. " | " .. c.c, c.main, viewer(true))
      end)
      eq(targets, {})
      eq(notes, { {
        msg = "The branch has 2 heads; the diff viewer needs exactly one",
        level = vim.log.levels.ERROR,
      } })
    end)
  end,

  ["a revset jj rejects is reported with jj's message"] = function()
    in_repo(function()
      local targets, viewer = capture_viewer()
      local notes = capture_notify(function()
        branch_diff.open("nope", "trunk()", viewer(true))
      end)
      eq(targets, {})
      eq(#notes, 1)
      eq(notes[1].level, vim.log.levels.ERROR)
      assert(notes[1].msg:find("Revision `nope` doesn't exist", 1, true), notes[1].msg)
    end)
  end,

  ["the commit id is read from a log header line"] = function()
    eq(jj.extract_commit_id("○  uvykpuku yann@x.com 2026-12-19 14:17:03 feat 3d7cd003"), "3d7cd003")
    eq(jj.extract_commit_id("│  Make diff presets take a target"), nil)
  end,

  ["bookmarks are read local and remote, without @git or conflicted ones"] = function()
    in_temp_dir(function(run, sha, dir)
      vim.system({ "git", "init", "--bare", "-q", dir .. "/origin.git" }):wait()
      vim.fn.mkdir(dir .. "/repo", "p")
      vim.fn.chdir(dir .. "/repo")
      run("git", "init", "--colocate", ".")
      run("git", "remote", "add", "origin", dir .. "/origin.git")
      run("describe", "-m", "base\n\nmore")
      run("bookmark", "create", "main", "feat", "-r", "@")
      run("git", "push", "-b", "main", "-b", "feat")
      -- Pushing `main` made it trunk, so `@` already moved onto a fresh commit
      run("describe", "-m", "y")
      run("bookmark", "create", "tmp", "-r", "@")
      run("git", "push", "-b", "tmp")
      local base, y = sha("@-"), sha("@")
      -- `feat` moves on the remote and locally: the fetch leaves it conflicted
      vim.system({ "git", "--git-dir", dir .. "/origin.git", "update-ref", "refs/heads/feat", y }):wait()
      run("new", base, "-m", "x")
      local x = sha("@")
      run("bookmark", "set", "main", "feat", "-r", "@")
      run("git", "fetch")
      local bookmarks
      jj.get_bookmark_targets(function(bms) bookmarks = bms end, error)
      eq(bookmarks, {
        { name = "feat", remote = "origin", commit_sha = y, description = "y" },
        { name = "main", commit_sha = x, description = "x" },
        { name = "main", remote = "origin", commit_sha = base, description = "base" },
        { name = "tmp", commit_sha = y, description = "y" },
        { name = "tmp", remote = "origin", commit_sha = y, description = "y" },
      })
    end)
  end,

  ["a failure to read the bookmarks is reported and no picker opens"] = function()
    in_temp_dir(function()
      local seen = with_pickers({}, function()
        branch_diff.read_context(cursor, nil, function() error("no picker") end)
      end)
      eq({ #seen.prompts, #seen.notes }, { 0, 1 })
      assert(seen.notes[1]:find("no jj repo", 1, true), seen.notes[1])
    end)
  end,

  -- The spec's "Parent bookmarks" table, with trunk() at `main` (outside the graph)

  ["a stacked branch's parent is the bookmark below it"] = function()
    local g = graph({ a = { { "m" } }, b = { { "a" }, { "feat-1" } }, c = { { "b" } },
      d = { { "c" }, { "feat-2" } } })
    eq(parents_of(g, "d"), { "b" })
  end,

  ["a branch on trunk has no parent bookmarks"] = function()
    local g = graph({ a = { { "m" } }, b = { { "a" }, { "feat-1" } }, c = { { "b" } },
      d = { { "c" }, { "feat-2" } } })
    eq(parents_of(g, "b"), {})
  end,

  ["a path stops at its first bookmarked commit"] = function()
    local g = graph({ a = { { "m" }, { "feat-1" } }, x = { { "a" }, { "feat-2" } },
      y = { { "x" }, { "feat-3" } } })
    eq(parents_of(g, "y"), { "x" })
  end,

  ["a merge of two branches has both as parents, the first parent's first"] = function()
    local g = graph({ a = { { "m" }, { "feat-a" } }, b = { { "m" }, { "feat-b" } },
      c = { { "b", "a" } } })
    eq(parents_of(g, "c"), { "b", "a" })
    g = graph({ a = { { "m" }, { "feat-a" } }, b = { { "m" }, { "feat-b" } },
      c = { { "a", "b" } } })
    eq(parents_of(g, "c"), { "a", "b" })
  end,

  ["a merge where one branch is built on the other has only the nearer one"] = function()
    local g = graph({ a = { { "m" }, { "feat-a" } }, b = { { "a" }, { "feat-b" } },
      c = { { "a", "b" } } })
    eq(parents_of(g, "c"), { "b" })
  end,

  ["nearer bookmarks come before farther ones"] = function()
    -- c's first parent reaches feat-a two commits down, its second feat-b right away
    local g = graph({ a = { { "m" }, { "feat-a" } }, x = { { "a" } }, b = { { "m" }, { "feat-b" } },
      c = { { "x", "b" } } })
    eq(parents_of(g, "c"), { "b", "a" })
  end,

  ["a commit outside the graph has no parent bookmarks"] = function()
    eq(parents_of(graph({ a = { { "m" }, { "feat-a" } } }), "z"), {})
  end,

  ["a remote bookmark behind its local one is not its parent"] = function()
    local g = graph({ a = { { "m" } }, b = { { "a" }, { "feature" } } })
    local listed = {
      { name = "feature", commit_sha = B, description = "new" },
      { name = "feature", remote = "origin", commit_sha = A, description = "old" },
    }
    local ctx = { bookmarks = listed, graph = g, cursor = vim.tbl_extend("force", cursor, { commit_sha = B }) }
    local branch = branch_diff.branch_options(ctx)[1]
    eq(labels(branch_diff.branch_options(ctx)), {
      "feature (current change)  bbbbbbbb  new",
      "feature@origin  aaaaaaaa  old",
    })
    eq(labels(branch_diff.base_options(ctx, branch)), { "trunk()", "feature@origin  aaaaaaaa  old" })
  end,

  ["parent bookmarks follow the current change in the branch picker, nearest first"] = function()
    -- a(feat-1 feat-1@origin) ← b(feat-2) ← the cursor
    local g = graph({ a = { { "m" }, { "feat-1" } }, b = { { "a" }, { "feat-2" } },
      ["1"] = { { "b" } } })
    local listed = {
      { name = "feat-1", commit_sha = A, description = "Add feat 1" },
      { name = "feat-1", remote = "origin", commit_sha = A, description = "Add feat 1" },
      { name = "feat-2", commit_sha = B, description = "Add feat 2" },
      { name = "main", commit_sha = M, description = "" },
    }
    local at = vim.tbl_extend("force", cursor, { commit_sha = ("1"):rep(40) })
    eq(labels(branch_diff.branch_options({ cursor = at, bookmarks = listed, graph = g })), {
      "kxqpmzry (current change)  11111111  Add branch diff",
      "feat-2 (parent)  bbbbbbbb  Add feat 2",
      "feat-1 feat-1@origin  aaaaaaaa  Add feat 1",
      "main  eeeeeeee  (no description set)",
    })
  end,

  ["the base picker puts the branch's parents before trunk() and leaves them out below"] = function()
    local g = graph({ a = { { "m" }, { "feat-a" } }, b = { { "m" }, { "feat-b" } },
      c = { { "a", "b" }, { "merged" } } })
    local listed = {
      { name = "feat-b", commit_sha = B, description = "b" },
      { name = "main", commit_sha = M, description = "m" },
      { name = "merged", commit_sha = ("c"):rep(40), description = "c" },
      { name = "feat-a", commit_sha = A, description = "a" },
    }
    local ctx = { bookmarks = listed, graph = g }
    local branch = branch_diff.branch_options(ctx)[3]
    eq(branch.ref, "merged")
    local options = branch_diff.base_options(ctx, branch)
    eq(labels(options), {
      "feat-a (parent)  aaaaaaaa  a",
      "feat-b (parent)  bbbbbbbb  b",
      "trunk()",
      "main  eeeeeeee  m",
    })
    eq(options[1].ref, "feat-a")
  end,

  ["the graph is read between trunk and the bookmarks plus the cursor change"] = function()
    in_pushed_repo(function(run, sha)
      run("new", "main", "-m", "a")
      run("bookmark", "create", "feat-a", "-r", "@")
      run("new", "main", "-m", "b")
      run("new", "-m", "c")
      local g
      jj.read_graph("trunk()..(bookmarks() | " .. sha("@") .. ")", function(gr) g = gr end, error)
      eq(g, {
        [sha("feat-a")] = { parents = { sha("main") }, bookmarks = { "feat-a" } },
        [sha("@-")] = { parents = { sha("main") }, bookmarks = {} },
        [sha("@")] = { parents = { sha("@-") }, bookmarks = {} },
      })
      local c = sha("@")
      run("new", "feat-a", "@", "-m", "merge")
      jj.read_graph("trunk()..@", function(gr) g = gr end, error)
      eq(g[sha("@")].parents, { sha("feat-a"), c })
    end)
  end,

  ["a failure to read the graph is reported and no picker opens"] = function()
    in_pushed_repo(function()
      local orig = jj.read_graph
      jj.read_graph = function(_, _, on_error) on_error("boom") end
      local seen = with_pickers({}, function()
        branch_diff.read_context(cursor, nil, function() error("no picker") end)
      end)
      jj.read_graph = orig
      eq({ #seen.prompts, seen.notes }, { 0, { "Failed to read the graph: boom" } })
    end)
  end,

  -- The spec's manual testing, steps 1 to 5: main ← feat-1 ← feat-2, feat-1
  -- pushed and in sync, feat-2 with unpushed work on top of feat-2@origin

  ["manual testing steps 1 to 5"] = function()
    in_pushed_repo(function(run, sha)
      run("new", "main", "-m", "one")
      vim.fn.writefile({ "1" }, "one")
      run("bookmark", "create", "feat-1", "-r", "@")
      run("new", "-m", "two")
      vim.fn.writefile({ "2" }, "two")
      run("bookmark", "create", "feat-2", "-r", "@")
      run("git", "push", "-b", "feat-1", "-b", "feat-2")
      run("new", "feat-2", "-m", "three")
      vim.fn.writefile({ "3" }, "three")
      run("bookmark", "set", "feat-2", "-r", "@")
      local f1, f2, f2_old = sha("feat-1"), sha("feat-2"), sha("feat-2@origin")

      -- 1. Cursor on feat-2
      local ctx = context_at("feat-2")
      local options = branch_diff.branch_options(ctx)
      eq(labels(options)[1], "feat-2 (current change)  " .. f2:sub(1, 8) .. "  three")
      eq(labels(options)[2], "feat-1 feat-1@origin (parent)  " .. f1:sub(1, 8) .. "  one")

      -- 2. Pick feat-2: feat-1 then trunk(), feat-2@origin further down, not a parent
      local bases = branch_diff.base_options(ctx, options[1])
      local base_labels = labels(bases)
      eq({ base_labels[1], base_labels[2] },
        { "feat-1 feat-1@origin (parent)  " .. f1:sub(1, 8) .. "  one", "trunk()" })
      assert(vim.tbl_contains(base_labels, "feat-2@origin  " .. f2_old:sub(1, 8) .. "  two"),
        vim.inspect(base_labels))

      -- 3. Pick the parent: only the changes above feat-1
      local targets, viewer = capture_viewer()
      branch_diff.open(options[1].ref, bases[1].ref, viewer(true))
      eq({ targets[1].from_sha, targets[1].to_sha }, { f1, f2 })
      local above = vim.split(run("log", "--no-graph", "-r", targets[1].revset, "-T", 'commit_id ++ "\n"'), "\n")
      eq(above, { f2, f2_old })

      -- 4. Cursor on a change without bookmarks above feat-2
      run("new", "feat-2", "-m", "four")
      ctx = context_at("@")
      options = branch_diff.branch_options(ctx)
      eq(labels(options)[2], "feat-2 (parent)  " .. f2:sub(1, 8) .. "  three")
      eq(options[1].ref, sha("@"))

      -- 5. Cursor on a merge of two bookmarked branches
      run("new", "main", "-m", "side")
      run("bookmark", "create", "side", "-r", "@")
      run("new", "feat-2", "side", "-m", "merge")
      ctx = context_at("@")
      options = branch_diff.branch_options(ctx)
      eq({ labels(options)[2], labels(options)[3] }, {
        "feat-2 (parent)  " .. f2:sub(1, 8) .. "  three",
        "side (parent)  " .. sha("side"):sub(1, 8) .. "  side",
      })
      local refs = vim.tbl_map(function(o) return o.ref end, options)
      eq(#refs, #vim.tbl_keys(vim.iter(refs):fold({}, function(set, r) set[r] = true return set end)))
    end)
  end,

  ["the change at the cursor is read from jj"] = function()
    in_repo(function(c)
      local change
      jj.get_change(c.a, function(ch) change = ch end)
      eq({ change.commit_sha, change.description, change.is_working_copy },
        { c.a, "a", false })
      assert(#change.change_id >= 8, change.change_id)
      jj.get_change("@", function(ch) change = ch end)
      eq({ change.commit_sha, change.is_working_copy }, { c.c, true })
    end)
  end,

  ["a criss-cross merge with several fork points is refused"] = function()
    in_repo(function(c, run)
      run("new", c.a, c.c, "-m", "m1")
      run("new", c.c, c.a, "-m", "m2")
      local m1, m2 = run("log", "--no-graph", "-r", "description(exact:'m1\n')", "-T", "commit_id"),
        run("log", "--no-graph", "-r", "@", "-T", "commit_id")
      local targets, viewer = capture_viewer()
      local notes = capture_notify(function()
        branch_diff.open(m1, m2, viewer(true))
      end)
      eq(targets, {})
      eq(notes, { {
        msg = "The fork point has 2 commits; the diff viewer needs exactly one",
        level = vim.log.levels.ERROR,
      } })
    end)
  end,

  ["a commit whose only bookmark is conflicted does not stop the parent walk"] = function()
    in_pushed_repo(function(run, sha)
      run("new", "main", "-m", "a")
      run("bookmark", "create", "feat-a", "-r", "@")
      run("new", "-m", "b")
      run("bookmark", "create", "feat", "-r", "@")
      run("git", "push", "-b", "feat-a", "-b", "feat")
      -- `feat` moves on the remote and locally: the fetch leaves it conflicted
      run("new", "feat-a", "-m", "y")
      run("bookmark", "create", "tmp", "-r", "@")
      run("git", "push", "-b", "tmp")
      local y = sha("@")
      local origin = vim.fn.getcwd() .. "/../origin.git"
      vim.system({ "git", "--git-dir", origin, "update-ref", "refs/heads/feat", y }):wait()
      run("new", "feat", "-m", "x")
      run("bookmark", "set", "feat", "-r", "@")
      run("git", "fetch")
      run("new", "-m", "top")
      local ctx = context_at("@")
      eq(ctx.graph[sha("@-")].bookmarks, {})
      eq(branch_diff.parent_commits(ctx.graph, sha("@")), { sha("feat-a") })
    end)
  end,
}
