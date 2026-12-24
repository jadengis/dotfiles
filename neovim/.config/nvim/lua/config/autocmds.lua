local group = vim.api.nvim_create_augroup("UserConfig", { clear = true })

-- Briefly highlight yanked text
vim.api.nvim_create_autocmd("TextYankPost", {
  group = group,
  callback = function()
    vim.hl.hl_op()
  end,
})

-- Don't continue comments on new lines. This has to run on FileType because
-- ftplugins reset 'formatoptions' after init.lua runs.
vim.api.nvim_create_autocmd("FileType", {
  group = group,
  callback = function()
    vim.opt_local.formatoptions:remove { "c", "r", "o" }
  end,
})
