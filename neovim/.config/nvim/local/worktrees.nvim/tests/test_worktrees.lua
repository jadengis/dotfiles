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
  for _, want in ipairs { "diff", "switch", "tab", "main", "claude/feat", "feat", "sibling", "repo-sibling" } do
    eq(vim.tbl_contains(all, want), true)
  end
  eq(child.fn.getcompletion("Worktree cl", "cmdline"), { "claude/feat" })
  eq(vim.tbl_contains(child.fn.getcompletion("Worktree tab ", "cmdline"), "tab"), false)
  eq(child.fn.getcompletion("Worktree tab main ", "cmdline"), {})
end

return T
