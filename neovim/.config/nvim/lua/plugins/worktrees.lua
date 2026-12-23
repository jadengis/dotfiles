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
    { "<leader>gx", function() require("worktrees").pick("remove") end, desc = "Remove worktree" },
    { "<leader>gX", function() require("worktrees").cleanup() end, desc = "Clean up merged worktrees" },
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
    on_remove = function(wt)
      local as = require("auto-session")
      local lib = require("auto-session.lib")
      local path = as.get_root_dir() .. lib.escape_session_name(wt.path) .. ".vim"
      if vim.fn.filereadable(path) == 1 then
        as.delete_session(wt.path)
      end
    end,
  },
}

return M
