if vim.g.loaded_worktrees then
  return
end
vim.g.loaded_worktrees = true

-- :Worktree [switch|tab|diff] [path|branch|dir name]
-- With no worktree given, pick one with vim.ui.select.
vim.api.nvim_create_user_command("Worktree", function(args)
  local worktrees = require "worktrees"
  local action, target = "switch", args.fargs[1]
  if vim.tbl_contains(worktrees.actions, args.fargs[1]) then
    action, target = args.fargs[1], args.fargs[2]
  end
  if target then
    worktrees[action](target)
  else
    worktrees.pick(action)
  end
end, {
  nargs = "*",
  complete = function(...)
    return require("worktrees").complete(...)
  end,
  desc = "Switch to, open or diff against a git worktree",
})
