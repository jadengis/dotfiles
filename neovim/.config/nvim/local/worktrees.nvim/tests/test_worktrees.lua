-- Tests for worktrees.nvim (mini.test). Each case runs in a child Neovim that
-- loads only this plugin (tests/minimal_init.lua) inside a throwaway repo.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local eq = MiniTest.expect.equality

-- Keep git away from the user's own config (signing, hooks, default branch).
local GIT_ENV = {
  GIT_CONFIG_GLOBAL = "/dev/null",
  GIT_CONFIG_NOSYSTEM = "1",
  GIT_AUTHOR_NAME = "test",
  GIT_AUTHOR_EMAIL = "test@example.com",
  GIT_COMMITTER_NAME = "test",
  GIT_COMMITTER_EMAIL = "test@example.com",
}

local function git(dir, ...)
  local res = vim.system({ "git", "-C", dir, ... }, { text = true, env = GIT_ENV }):wait()
  assert(res.code == 0, res.stderr)
  return res.stdout
end

local function write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(lines, path)
end

--- A repo with a nested worktree (like Claude Code's) and a sibling one.
local function make_repo()
  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  base = vim.uv.fs_realpath(base)
  local r = {
    base = base,
    main = base .. "/repo",
    nested = base .. "/repo/.claude/worktrees/feat",
    sibling = base .. "/repo-sibling",
  }
  write(r.main .. "/a.txt", { "one", "two", "three" })
  write(r.main .. "/sub/b.txt", { "b" })
  git(r.main, "init", "-q", "-b", "main")
  git(r.main, "add", ".")
  git(r.main, "commit", "-q", "-m", "init")
  git(r.main, "worktree", "add", "-q", "-b", "claude/feat", r.nested)
  git(r.main, "worktree", "add", "-q", "-b", "sibling", r.sibling)
  write(r.main .. "/main-only.txt", { "untracked, so not in the other worktrees" })
  write(r.sibling .. "/a.txt", { "one", "TWO", "three" })
  write(base .. "/outside.txt", { "not in the repo" })
  return r
end

local child = MiniTest.new_child_neovim()

local function wait(expr, timeout)
  return vim.wait(timeout or 3000, function()
    local ok, res = pcall(child.lua_get, expr)
    return ok and res and true or false
  end, 20)
end

local function listed()
  return child.lua [[
    local names = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.bo[b].buflisted and vim.api.nvim_buf_get_name(b) ~= "" then
        table.insert(names, vim.api.nvim_buf_get_name(b))
      end
    end
    table.sort(names)
    return names
  ]]
end

local function notes(level)
  return child.lua(
    [[
    local level = ...
    return vim.tbl_map(function(n) return n.msg end,
      vim.tbl_filter(function(n) return n.level == level end, _G.notes))
  ]],
    { level }
  )
end

local r
local T = MiniTest.new_set {
  hooks = {
    pre_case = function()
      r = make_repo()
      child.restart { "-u", root .. "/tests/minimal_init.lua" }
      child.lua [[
        _G.notes = {}
        vim.notify = function(msg, level) table.insert(_G.notes, { msg = msg, level = level }) end
      ]]
      child.cmd("cd " .. r.main)
    end,
    post_case = function()
      vim.fn.delete(r.base, "rf")
    end,
    post_once = child.stop,
  },
}

T["parse() reads every kind of porcelain record"] = function()
  local out = table.concat({
    "worktree /repo",
    "HEAD aaa",
    "branch refs/heads/main",
    "",
    "worktree /tmp/with space\nand newline",
    "HEAD bbb",
    "detached",
    "",
    "worktree /wt/locked",
    "HEAD ccc",
    "branch refs/heads/feat/x",
    "locked agent busy",
    "",
    "worktree /wt/gone",
    "HEAD ddd",
    "branch refs/heads/gone",
    "prunable gitdir file points to non-existent location",
    "",
  }, "\0") .. "\0"
  local list = child.lua("return require('worktrees.git').parse(...)", { out })
  eq(#list, 4)
  eq({ list[1].path, list[1].branch, list[1].main }, { "/repo", "main", true })
  eq({ list[2].path, list[2].detached, list[2].branch, list[2].main }, { "/tmp/with space\nand newline", true, nil, false })
  eq({ list[3].branch, list[3].ref, list[3].locked }, { "feat/x", "refs/heads/feat/x", "agent busy" })
  eq(list[4].prunable, "gitdir file points to non-existent location")

  local bare = child.lua("return require('worktrees.git').parse(...)", { "worktree /r.git\0bare\0\0" })
  eq({ bare[1].bare, bare[1].main }, { true, true })
end

T["list() marks the current worktree and tags agent worktrees"] = function()
  local function by_branch()
    local map = {}
    for _, wt in ipairs(child.lua "return require('worktrees').list()") do
      map[wt.branch] = wt
    end
    return map
  end
  local list = by_branch()
  eq(vim.tbl_count(list), 3)
  eq({ list.main.path, list["claude/feat"].path, list.sibling.path }, { r.main, r.nested, r.sibling })
  eq({ list.main.current, list["claude/feat"].current, list.sibling.current }, { true, false, false })
  eq({ list.main.main, list["claude/feat"].tag, list.sibling.tag }, { true, "claude", nil })

  -- nested inside the main checkout: the deepest worktree is the current one
  child.cmd("cd " .. r.nested .. "/sub")
  list = by_branch()
  eq({ list.main.current, list["claude/feat"].current, list.sibling.current }, { false, true, false })
end

T["list() tags Antigravity and Gemini worktrees"] = function()
  git(r.main, "worktree", "add", "-q", "-b", "agy_feat", r.base .. "/.gemini/antigravity/worktrees/repo/agy_feat")
  git(r.main, "worktree", "add", "-q", "-b", "gemini/feat", r.main .. "/.gemini/worktrees/feat")

  local tags = {}
  for _, wt in ipairs(child.lua "return require('worktrees').list()") do
    tags[wt.branch] = wt.tag
  end
  eq(tags.agy_feat, "antigravity")
  eq(tags["gemini/feat"], "gemini")
  eq(tags.sibling, nil)
end

T["switch()"] = MiniTest.new_set()

T["switch()"]["re-roots the editor and reopens the open files there"] = function()
  child.cmd("edit " .. r.base .. "/outside.txt")
  child.cmd "edit sub/b.txt"
  child.cmd "edit main-only.txt"
  child.cmd "edit a.txt"
  child.api.nvim_win_set_cursor(0, { 2, 1 })

  eq(child.lua "return require('worktrees').switch('sibling')", true)
  eq(child.fn.getcwd(), r.sibling)
  eq(child.api.nvim_buf_get_name(0), r.sibling .. "/a.txt")
  eq(child.api.nvim_win_get_cursor(0), { 2, 1 })
  eq(listed(), { r.base .. "/outside.txt", r.sibling .. "/a.txt", r.sibling .. "/sub/b.txt" })
  eq(#notes(vim.log.levels.WARN), 1)
  MiniTest.expect.no_equality(notes(vim.log.levels.WARN)[1]:find("main-only.txt", 1, true), nil)
end

T["switch()"]["keeps the same subdirectory when it exists"] = function()
  child.cmd("cd " .. r.main .. "/sub")
  child.lua "require('worktrees').switch('claude/feat')"
  eq(child.fn.getcwd(), r.nested .. "/sub")
end

T["switch()"]["accepts a path or directory name"] = function()
  child.lua("require('worktrees').switch(...)", { "../repo-sibling" })
  eq(child.fn.getcwd(), r.sibling)
  child.lua "require('worktrees').switch('feat')"
  eq(child.fn.getcwd(), r.nested)
  child.lua("require('worktrees').switch(...)", { r.main })
  eq(child.fn.getcwd(), r.main)
end

T["switch()"]["refuses while a file has unsaved changes"] = function()
  child.cmd "edit a.txt"
  child.api.nvim_buf_set_lines(0, 0, 1, false, { "changed" })
  eq(child.lua "return require('worktrees').switch('sibling')", false)
  eq(child.fn.getcwd(), r.main)
  eq(child.api.nvim_buf_get_name(0), r.main .. "/a.txt")
  MiniTest.expect.no_equality(notes(vim.log.levels.WARN)[1]:find("a.txt", 1, true), nil)
end

T["switch()"]["refuses unknown and current worktrees"] = function()
  eq(child.lua "return require('worktrees').switch('nope')", false)
  eq(child.lua "return require('worktrees').switch('main')", false)
  eq(child.fn.getcwd(), r.main)
end

T["switch()"]["runs on_leave and on_enter, and on_enter can take over"] = function()
  child.lua [[
    require("worktrees").setup({
      on_leave = function(ev) _G.left = { ev.from.path, vim.fn.getcwd(), ev.files } end,
      on_enter = function(ev) _G.entered = { ev.to.path, vim.fn.getcwd() } return true end,
    })
  ]]
  child.cmd "edit a.txt"
  child.lua "require('worktrees').switch('sibling')"
  eq(child.lua_get "_G.left", { r.main, r.main, { "a.txt" } })
  eq(child.lua_get "_G.entered", { r.sibling, r.sibling })
  -- on_enter returned true, so nothing was reopened
  eq(listed(), {})
end

T["switch()"]["stops language servers left without buffers in the old worktree"] = function()
  child.cmd "edit a.txt"
  child.lua(
    [[
    local function server(dispatchers)
      local closing = false
      return {
        request = function(method, _, callback)
          if method == "initialize" then
            callback(nil, { capabilities = {} })
          elseif method == "shutdown" then
            callback(nil, vim.NIL)
          end
          return true, 1
        end,
        notify = function(method)
          if method == "exit" then dispatchers.on_exit(0, 15) end
          return true
        end,
        is_closing = function() return closing end,
        terminate = function() closing = true end,
      }
    end
    _G.client_id = vim.lsp.start({ name = "fake", cmd = server, root_dir = ... })
  ]],
    { r.main }
  )
  eq(wait "vim.lsp.get_client_by_id(_G.client_id).initialized", true)

  child.lua "require('worktrees').switch('sibling')"
  eq(wait "(function() local c = vim.lsp.get_client_by_id(_G.client_id) return c == nil or c:is_stopped() end)()", true)
end

T["tab() opens the worktree in a new tab with its own cwd"] = function()
  child.cmd "edit a.txt"
  child.api.nvim_win_set_cursor(0, { 3, 0 })
  eq(child.lua "return require('worktrees').tab('sibling')", true)
  eq(child.fn.tabpagenr "$", 2)
  eq(child.fn.getcwd(-1, 0), r.sibling)
  eq(child.fn.getcwd(-1, -1), r.main)
  eq(child.api.nvim_buf_get_name(0), r.sibling .. "/a.txt")
  eq(child.api.nvim_win_get_cursor(0), { 3, 0 })
end

T["diff() splits the file against its copy in the worktree"] = function()
  child.cmd "edit a.txt"
  eq(child.lua "return require('worktrees').diff('sibling')", true)
  eq(child.fn.winnr "$", 2)
  eq(child.lua_get "vim.wo[vim.fn.win_getid(1)].diff and vim.wo[vim.fn.win_getid(2)].diff", true)
  local names = child.lua "return vim.tbl_map(function(w) return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)) end, vim.api.nvim_tabpage_list_wins(0))"
  local want = { r.main .. "/a.txt", r.sibling .. "/a.txt" }
  table.sort(names)
  table.sort(want)
  eq(names, want)

  -- a file missing from the target is refused
  child.cmd "only | diffoff! | edit main-only.txt"
  eq(child.lua "return require('worktrees').diff('sibling')", false)
end

T["pick() offers the worktrees through vim.ui.select"] = function()
  child.lua [[
    vim.ui.select = function(items, opts, on_choice)
      _G.labels = vim.tbl_map(opts.format_item, items)
      _G.kind = opts.kind
      for _, wt in ipairs(items) do
        if wt.branch == "sibling" then return on_choice(wt) end
      end
    end
  ]]
  child.lua "require('worktrees').pick()"
  eq(child.fn.getcwd(), r.sibling)
  eq(child.lua_get "_G.kind", "worktree")
  local labels = child.lua_get "_G.labels"
  eq(#labels, 3)
  eq(vim.startswith(labels[1], "●"), true)
  local claude = vim.tbl_filter(function(l) return l:find("claude  claude/feat", 1, true) ~= nil end, labels)
  eq(#claude, 1)
end

T[":Worktree"] = MiniTest.new_set()

T[":Worktree"]["switches, opens tabs and diffs"] = function()
  child.cmd "edit a.txt"
  child.cmd "Worktree tab sibling"
  eq(child.fn.tabpagenr "$", 2)
  child.cmd "tabclose"
  child.cmd "Worktree diff sibling"
  eq(child.fn.winnr "$", 2)
  child.cmd "only | diffoff!"
  child.cmd "Worktree claude/feat"
  eq(child.fn.getcwd(), r.nested)
end

T[":Worktree"]["completes actions and worktrees"] = function()
  local all = child.fn.getcompletion("Worktree ", "cmdline")
  for _, want in ipairs {
    "cleanup",
    "diff",
    "remove",
    "switch",
    "tab",
    "main",
    "claude/feat",
    "feat",
    "sibling",
    "repo-sibling",
  } do
    eq(vim.tbl_contains(all, want), true)
  end
  eq(child.fn.getcompletion("Worktree cl", "cmdline"), { "cleanup", "claude/feat" })
  eq(child.fn.getcompletion("Worktree cla", "cmdline"), { "claude/feat" })
  eq(vim.tbl_contains(child.fn.getcompletion("Worktree tab ", "cmdline"), "tab"), false)
  eq(vim.tbl_contains(child.fn.getcompletion("Worktree remove ", "cmdline"), "main"), false)
  eq(vim.tbl_contains(child.fn.getcompletion("Worktree remove ", "cmdline"), "sibling"), true)
  eq(vim.tbl_contains(child.fn.getcompletion("Worktree cleanup ", "cmdline"), "main"), true)
  eq(child.fn.getcompletion("Worktree tab main ", "cmdline"), {})
end

local function has_branch(dir, name)
  local res = vim.system(
    { "git", "-C", dir, "show-ref", "--verify", "--quiet", "refs/heads/" .. name },
    { env = GIT_ENV }
  ):wait()
  return res.code == 0
end

T["remove()"] = MiniTest.new_set()

T["remove()"]["removes a clean worktree, deletes its merged branch, and calls on_remove"] = function()
  child.lua [[
    _G.removed = {}
    require("worktrees").setup({
      on_remove = function(wt) table.insert(_G.removed, wt.path) end,
    })
  ]]
  eq(child.lua "return require('worktrees').remove('claude/feat')", true)
  eq(vim.uv.fs_stat(r.nested), nil)
  eq(has_branch(r.main, "claude/feat"), false)
  eq(child.lua_get "_G.removed", { r.nested })
end

T["remove()"]["keeps an unmerged branch unless forced"] = function()
  write(r.nested .. "/unmerged.txt", { "wip" })
  git(r.nested, "add", ".")
  git(r.nested, "commit", "-q", "-m", "wip")

  eq(child.lua "return require('worktrees').remove('claude/feat')", true)
  eq(vim.uv.fs_stat(r.nested), nil)
  eq(has_branch(r.main, "claude/feat"), true)

  -- With force = true, dirty worktree and unmerged branch are both removed
  write(r.sibling .. "/unmerged.txt", { "wip" })
  git(r.sibling, "add", ".")
  git(r.sibling, "commit", "-q", "-m", "wip")
  write(r.sibling .. "/dirty.txt", { "untracked" })

  eq(child.lua "return require('worktrees').remove('sibling')", false)
  MiniTest.expect.no_equality(vim.uv.fs_stat(r.sibling), nil)

  eq(child.lua "return require('worktrees').remove('sibling', { force = true })", true)
  eq(vim.uv.fs_stat(r.sibling), nil)
  eq(has_branch(r.main, "sibling"), false)
end

T["remove()"]["refuses main, locked, and unsaved worktrees"] = function()
  eq(child.lua "return require('worktrees').remove('main')", false)

  git(r.main, "worktree", "lock", r.nested)
  eq(child.lua "return require('worktrees').remove('claude/feat')", false)
  eq(child.lua "return require('worktrees').remove('claude/feat', { force = true })", true)
  eq(vim.uv.fs_stat(r.nested), nil)

  -- unsaved buffer in sibling prevents removal
  child.cmd("edit " .. r.sibling .. "/a.txt")
  child.api.nvim_buf_set_lines(0, 0, 1, false, { "unsaved" })
  eq(child.lua "return require('worktrees').remove('sibling')", false)
  MiniTest.expect.no_equality(vim.uv.fs_stat(r.sibling), nil)
end

T["remove()"]["switches to main when removing the current worktree and detaches tabs"] = function()
  child.cmd "edit a.txt"
  git(r.sibling, "checkout", "--", "a.txt")
  child.lua "require('worktrees').switch('sibling')"
  eq(child.fn.getcwd(), r.sibling)

  -- Removing current worktree switches back to main
  eq(child.lua "return require('worktrees').remove('sibling')", true)
  eq(child.fn.getcwd(), r.main)
  eq(vim.uv.fs_stat(r.sibling), nil)

  -- Open another worktree in tab 2 (with an outside file so tab 2 stays open)
  child.lua "require('worktrees').tab('claude/feat')"
  child.cmd("vsplit " .. r.base .. "/outside.txt")
  eq(child.fn.getcwd(-1, 2), r.nested)
  child.cmd "tabfirst"

  -- Removing worktree open in tab 2 resets tab 2's cwd to main and closes its buffer
  eq(child.lua "return require('worktrees').remove('claude/feat')", true)
  eq(child.fn.getcwd(-1, 2), r.main)
  eq(vim.tbl_contains(listed(), r.nested .. "/a.txt"), false)
  eq(vim.uv.fs_stat(r.nested), nil)
end

T["remove()"]["prunes a prunable worktree"] = function()
  vim.fn.delete(r.nested, "rf")
  eq(child.lua "return require('worktrees').remove('claude/feat')", true)
  eq(has_branch(r.main, "claude/feat"), false)
  local branches = vim.tbl_map(function(wt) return wt.branch end, child.lua "return require('worktrees').list()")
  eq(vim.tbl_contains(branches, "claude/feat"), false)
end

T["cleanup()"] = MiniTest.new_set()

T["cleanup()"]["removes regular, rebased, squash-merged, and prunable worktrees while keeping unmerged and dirty"] = function()
  -- Make sibling clean with an unmerged commit
  git(r.sibling, "add", ".")
  git(r.sibling, "commit", "-q", "-m", "unmerged work")

  -- 1. Regular merge commit into main
  local wt_merged = r.base .. "/wt-merged"
  git(r.main, "worktree", "add", "-q", "-b", "feat/merged", wt_merged)
  write(wt_merged .. "/m.txt", { "merged" })
  git(wt_merged, "add", ".")
  git(wt_merged, "commit", "-q", "-m", "merged work")
  git(r.main, "merge", "-q", "--no-ff", "feat/merged", "-m", "merge feat/merged")

  -- 2. Squash-merged branch (multiple commits squashed onto main after intervening commit)
  local wt_squashed = r.base .. "/wt-squashed"
  git(r.main, "worktree", "add", "-q", "-b", "feat/squashed", wt_squashed)
  write(wt_squashed .. "/sq.txt", { "one" })
  git(wt_squashed, "add", ".")
  git(wt_squashed, "commit", "-q", "-m", "sq1")
  write(wt_squashed .. "/sq.txt", { "one", "two" })
  git(wt_squashed, "add", ".")
  git(wt_squashed, "commit", "-q", "-m", "sq2")
  write(r.main .. "/intervening.txt", { "main moved" })
  git(r.main, "add", "intervening.txt")
  git(r.main, "commit", "-q", "-m", "intervening")
  git(r.main, "merge", "-q", "--squash", "feat/squashed")
  git(r.main, "commit", "-q", "-m", "squash feat/squashed")

  -- 3. Rebased (cherry-picked) branch
  local wt_rebased = r.base .. "/wt-rebased"
  git(r.main, "worktree", "add", "-q", "-b", "feat/rebased", wt_rebased)
  write(wt_rebased .. "/rb.txt", { "rebased" })
  git(wt_rebased, "add", ".")
  git(wt_rebased, "commit", "-q", "-m", "rb1")
  git(r.main, "cherry-pick", "feat/rebased")

  -- 4. Merged but dirty worktree -> must be skipped
  local wt_dirty = r.base .. "/wt-dirty"
  git(r.main, "worktree", "add", "-q", "-b", "feat/dirty", wt_dirty)
  write(wt_dirty .. "/untracked.txt", { "keep me" })

  -- 5. Merged but locked worktree -> must be skipped
  local wt_locked = r.base .. "/wt-locked"
  git(r.main, "worktree", "add", "-q", "-b", "feat/locked", wt_locked)
  git(r.main, "worktree", "lock", wt_locked)

  -- 6. Prunable unmerged worktree -> pruned, but unmerged branch kept
  local wt_prunable = r.base .. "/wt-prunable"
  git(r.main, "worktree", "add", "-q", "-b", "feat/prunable-unmerged", wt_prunable)
  write(wt_prunable .. "/p.txt", { "unmerged" })
  git(wt_prunable, "add", ".")
  git(wt_prunable, "commit", "-q", "-m", "unmerged before rm")
  vim.fn.delete(wt_prunable, "rf")

  local res = child.lua "return require('worktrees').cleanup({ confirm = false })"
  local removed_branches = vim.tbl_map(function(wt) return wt.branch end, res.removed)
  table.sort(removed_branches)
  eq(removed_branches, { "claude/feat", "feat/merged", "feat/prunable-unmerged", "feat/rebased", "feat/squashed" })
  eq(#res.failed, 0)

  local skipped = {}
  for _, s in ipairs(res.skipped) do
    skipped[s.worktree.branch] = s.reason
  end
  eq(skipped, { ["feat/dirty"] = "uncommitted changes", ["feat/locked"] = "locked" })

  -- Disk and branch state
  for _, p in ipairs { r.nested, wt_merged, wt_squashed, wt_rebased } do
    eq(vim.uv.fs_stat(p), nil)
  end
  for _, br in ipairs { "claude/feat", "feat/merged", "feat/rebased", "feat/squashed" } do
    eq(has_branch(r.main, br), false)
  end
  -- Unmerged, dirty, and locked stay intact; prunable unmerged branch is preserved
  for _, p in ipairs { r.sibling, wt_dirty, wt_locked } do
    MiniTest.expect.no_equality(vim.uv.fs_stat(p), nil)
  end
  eq(has_branch(r.main, "sibling"), true)
  eq(has_branch(r.main, "feat/prunable-unmerged"), true)
end

T["cleanup()"]["detects merges against origin/main even when local main is behind"] = function()
  local origin = r.base .. "/origin.git"
  git(r.base, "init", "-q", "--bare", origin)
  git(r.main, "remote", "add", "origin", origin)
  git(r.main, "push", "-q", "-u", "origin", "main")
  git(r.main, "remote", "set-head", "origin", "main")

  -- Commit in claude/feat and push it directly to origin/main (local main stays behind)
  write(r.nested .. "/remote.txt", { "pushed" })
  git(r.nested, "add", ".")
  git(r.nested, "commit", "-q", "-m", "merged on remote")
  git(r.nested, "push", "-q", "origin", "claude/feat:main")
  git(r.main, "fetch", "-q", "origin")

  -- Make sibling unmerged so only claude/feat is merged
  git(r.sibling, "add", ".")
  git(r.sibling, "commit", "-q", "-m", "local wip")

  local scan = child.lua "return require('worktrees').merged()"
  eq(scan.base, "main")
  eq(#scan.removable, 1)
  eq(scan.removable[1].branch, "claude/feat")
end

T["cleanup()"]["switches to main when the current worktree is cleaned up"] = function()
  git(r.sibling, "add", ".")
  git(r.sibling, "commit", "-q", "-m", "wip")
  child.lua "require('worktrees').switch('claude/feat')"
  eq(child.fn.getcwd(), r.nested)

  child.cmd "Worktree! cleanup"
  eq(child.fn.getcwd(), r.main)
  eq(vim.uv.fs_stat(r.nested), nil)
end

T["cleanup()"]["confirms before removing and supports picking one"] = function()
  -- Make sibling clean and merged too so there are 2 removable worktrees
  git(r.sibling, "checkout", "--", "a.txt")

  -- Cancel (choice 3) removes nothing
  child.lua [[
    vim.fn.confirm = function(msg) _G.confirm_msg = msg return 3 end
  ]]
  local res = child.lua "return require('worktrees').cleanup()"
  eq(#res.removed, 0)
  MiniTest.expect.no_equality(vim.uv.fs_stat(r.nested), nil)
  MiniTest.expect.no_equality(vim.uv.fs_stat(r.sibling), nil)
  MiniTest.expect.no_equality(child.lua_get("_G.confirm_msg"):find("Clean up 2 merged worktrees", 1, true), nil)

  -- Pick (choice 2) lets vim.ui.select choose just one
  child.lua [[
    vim.fn.confirm = function() return 2 end
    vim.ui.select = function(items, _, on_choice)
      for _, wt in ipairs(items) do
        if wt.branch == "claude/feat" then return on_choice(wt) end
      end
    end
  ]]
  child.lua "require('worktrees').cleanup()"
  eq(vim.uv.fs_stat(r.nested), nil)
  MiniTest.expect.no_equality(vim.uv.fs_stat(r.sibling), nil)
end

T["cleanup()"]["respects explicit base branch and delete_branch = false"] = function()
  git(r.main, "branch", "develop")
  write(r.nested .. "/dev.txt", { "on dev" })
  git(r.nested, "add", ".")
  git(r.nested, "commit", "-q", "-m", "dev feat")
  -- Merge claude/feat into develop only (not main)
  local wt_dev = r.base .. "/wt-dev"
  git(r.main, "worktree", "add", "-q", wt_dev, "develop")
  git(wt_dev, "merge", "-q", "--no-ff", "claude/feat", "-m", "merge into develop")
  git(r.sibling, "add", ".")
  git(r.sibling, "commit", "-q", "-m", "unmerged")

  -- Against main: claude/feat is not merged
  local scan_main = child.lua "return require('worktrees').merged({ base = 'main' })"
  eq(#scan_main.removable, 0)

  -- Against develop: claude/feat is merged, develop worktree itself is protected
  local res = child.lua "return require('worktrees').cleanup({ base = 'develop', confirm = false, delete_branch = false })"
  eq(vim.tbl_map(function(wt) return wt.branch end, res.removed), { "claude/feat" })
  eq(vim.uv.fs_stat(r.nested), nil)
  eq(has_branch(r.main, "claude/feat"), true)
  MiniTest.expect.no_equality(vim.uv.fs_stat(wt_dev), nil)
end

return T
