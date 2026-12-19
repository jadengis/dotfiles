-- Git worktree switcher. A local plugin kept self-contained in
-- local/worktrees.nvim so it can move to its own repo: swap `dir` for the
-- GitHub name then. auto-session gives each worktree its own session.
local M = {
  dir = vim.fn.stdpath("config") .. "/local/worktrees.nvim",
  name = "worktrees.nvim",
  main = "worktrees",
  cmd = "Worktree",
  keys = {
    { "<leader>gw", function() require("worktrees").pick() end, desc = "Switch worktree" },
    { "<leader>gW", function() require("worktrees").pick("tab") end, desc = "Open worktree in tab" },
    { "<leader>gD", function() require("worktrees").pick("diff") end, desc = "Diff file against worktree" },
  },
  opts = {
    -- Save the session of the worktree being left, and restore the one being
    -- entered if it has one (otherwise the open files are reopened there).
    on_leave = function()
      require("auto-session").auto_save_session()
    end,
    on_enter = function()
      return require("auto-session").auto_restore_session()
    end,
  },
}

return M
