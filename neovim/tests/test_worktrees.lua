-- The worktrees.nvim local plugin as wired into this config (keymaps, lazy
-- loading, auto-session hooks). The plugin's own tests live in
-- .config/nvim/local/worktrees.nvim/tests/.
local H = require "tests.helpers"
local eq = H.eq

local child = H.new_child()
local T = MiniTest.new_set({
  hooks = { post_once = child.stop },
})

local function git(dir, ...)
  local res = vim.system({ "git", "-C", dir, ... }, {
    text = true,
    env = {
      GIT_CONFIG_GLOBAL = "/dev/null",
      GIT_CONFIG_NOSYSTEM = "1",
      GIT_AUTHOR_NAME = "test",
      GIT_AUTHOR_EMAIL = "test@example.com",
      GIT_COMMITTER_NAME = "test",
      GIT_COMMITTER_EMAIL = "test@example.com",
    },
  }):wait()
  assert(res.code == 0, res.stderr)
end

--- A repo with one extra worktree next to it.
local function make_repo()
  local base = vim.uv.fs_realpath(H.tmpdir({
    ["repo/a.txt"] = "one\ntwo",
    ["repo/sub/b.txt"] = "b",
  }))
  local main, sibling = base .. "/repo", base .. "/repo-sibling"
  git(main, "init", "-q", "-b", "main")
  git(main, "add", ".")
  git(main, "commit", "-q", "-m", "init")
  git(main, "worktree", "add", "-q", "-b", "sibling", sibling)
  return main, sibling
end

T["keymaps and :Worktree are set up"] = function()
  local main = make_repo()
  child.setup({ cwd = main })
  eq(child.fn.exists ":Worktree", 2)
  eq(child.lua_get [[vim.fn.maparg("<leader>gw", "n", false, true).desc]], "Switch worktree")
  eq(child.lua_get [[vim.fn.maparg("<leader>gW", "n", false, true).desc]], "Open worktree in tab")
  eq(child.lua_get [[vim.fn.maparg("<leader>gD", "n", false, true).desc]], "Diff file against worktree")
  eq(child.lua_get [[vim.fn.maparg("<leader>gx", "n", false, true).desc]], "Remove worktree")
  eq(child.lua_get [[vim.fn.maparg("<leader>gX", "n", false, true).desc]], "Clean up merged worktrees")
  H.expect_no_errors(child)
end

T["each worktree keeps its own session and cleanup removes it"] = function()
  local main, sibling = make_repo()
  -- auto-session never saves/restores without a UI unless told it's a test
  child.setup({ cwd = main, env = { AUTOSESSION_UNIT_TESTING = "1" } })
  local function current() return child.api.nvim_buf_get_name(0) end

  child.cmd "edit a.txt"
  -- no session for the sibling yet, so the open file is reopened there
  child.cmd "Worktree sibling"
  eq(child.fn.getcwd(), sibling)
  eq(current(), sibling .. "/a.txt")

  child.cmd "edit sub/b.txt"
  child.cmd "Worktree main"
  eq(child.fn.getcwd(), main)
  eq(current(), main .. "/a.txt")

  -- the sibling's session comes back (mirroring would have opened a.txt)
  child.cmd "Worktree sibling"
  eq(H.wait(child, ("vim.api.nvim_buf_get_name(0) == %q"):format(sibling .. "/sub/b.txt")), true)

  -- Cleaning up the merged sibling switches back to main and deletes its saved session
  local session_file = child.lua(
    [[
    local as = require("auto-session")
    local lib = require("auto-session.lib")
    return as.get_root_dir() .. lib.escape_session_name(...) .. ".vim"
  ]],
    { sibling }
  )
  eq(vim.fn.filereadable(session_file), 1)
  child.cmd "Worktree! cleanup"
  eq(child.fn.getcwd(), main)
  eq(vim.uv.fs_stat(sibling), nil)
  eq(vim.fn.filereadable(session_file), 0)
  H.expect_no_errors(child)

  child.cmd "AutoSession delete"
end

return T
