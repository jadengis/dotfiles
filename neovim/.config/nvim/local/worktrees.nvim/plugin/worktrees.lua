if vim.g.loaded_worktrees then
  return
end
vim.g.loaded_worktrees = true

-- :Worktree [switch|tab|diff|remove|cleanup] [target|base]
-- With no worktree given, pick one with vim.ui.select (or clean up merged worktrees).
vim.api.nvim_create_user_command("Worktree", function(args)
  local worktrees = require "worktrees"
  local action, target = "switch", args.fargs[1]
  if vim.tbl_contains(worktrees.actions, args.fargs[1]) then
    action, target = args.fargs[1], args.fargs[2]
  end
  if action == "cleanup" then
    worktrees.cleanup { base = target, confirm = not args.bang }
  elseif action == "remove" then
    if target then
      worktrees.remove(target, { force = args.bang })
    else
      worktrees.pick("remove", { force = args.bang })
    end
  elseif target then
    worktrees[action](target)
  else
    worktrees.pick(action)
  end
end, {
  nargs = "*",
  bang = true,
  complete = function(...)
    return require("worktrees").complete(...)
  end,
  desc = "Switch to, open, diff, remove or clean up git worktrees",
})
