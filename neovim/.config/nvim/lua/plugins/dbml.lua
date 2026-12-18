-- DBML (dbml.org) filetype detection and syntax; nvim-treesitter has no dbml parser.
-- lazy.nvim sources ftdetect/ for ft-lazy plugins, so *.dbml still triggers the load.
local M = {
  "jidn/vim-dbml",
  ft = "dbml",
}

return M
