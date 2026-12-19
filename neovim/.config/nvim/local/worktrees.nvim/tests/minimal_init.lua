-- Init for the child Neovim in the tests: only this plugin on 'runtimepath'.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.cmd.runtime "plugin/worktrees.lua"
vim.o.swapfile = false
