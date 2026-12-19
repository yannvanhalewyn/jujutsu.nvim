local branch_diff = require("jujutsu-nvim.branch_diff")
local jj = require("jujutsu-nvim.jujutsu")

local function eq(a, b)
  assert(vim.deep_equal(a, b), string.format("expected %s, got %s", vim.inspect(b), vim.inspect(a)))
end

local function labels(options)
  return vim.tbl_map(function(o) return o.label end, options)
end

local cursor = {
  change_id = "kxqpmzry",
  commit_sha = "1a2b3c4d5e6f7a8b9c0d1a2b3c4d5e6f7a8b9c0d",
  description = "Add branch diff",
  is_working_copy = false,
}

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
  vim.notify = function(msg) table.insert(seen.notes, msg) end
  local ok, err = pcall(fn)
  vim.ui.select, vim.notify = orig_select, orig_notify
  assert(ok, err)
  return seen
end

--- Runs `fn` inside a throwaway jj repo holding `main ← a ← b`, with a second
--- head `c` on `main`. Passes the commit ids by name.
local function in_repo(fn)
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
  local ok, err = pcall(function()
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
    })
  end)
  vim.fn.chdir(prev)
  vim.fn.delete(dir, "rf")
  assert(ok, err)
end

local function capture_viewer()
  local targets = {}
  return targets, function(target) table.insert(targets, target) end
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

  ["the base picker offers trunk()"] = function()
    local branch = branch_diff.branch_options({ cursor = cursor })[1]
    eq(labels(branch_diff.base_options({ cursor = cursor }, branch)), { "trunk()" })
    eq(branch_diff.base_options({ cursor = cursor }, branch)[1].ref, "trunk()")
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
      branch_diff.open(c.b, c.c, viewer, true)
      eq(targets, { {
        revset = string.format("fork_point(%s | %s)..%s", c.c, c.b, c.b),
        from_sha = c.main,
        to_sha = c.b,
      } })
    end)
  end,

  ["presets without shas get only the revset"] = function()
    local targets, viewer = capture_viewer()
    branch_diff.open("abc", "trunk()", viewer, false)
    eq(targets, { { revset = "fork_point(trunk() | abc)..abc" } })
  end,

  ["a branch with several heads is refused"] = function()
    in_repo(function(c)
      local targets, viewer = capture_viewer()
      local notes = capture_notify(function()
        branch_diff.open(c.b .. " | " .. c.c, c.main, viewer, true)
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
        branch_diff.open("nope", "trunk()", viewer, true)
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
}
