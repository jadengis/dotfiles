local opts = { silent = true }

-- Shorten function name
local keymap = vim.keymap.set

-- Remap space as leader key (Normal and Visual only, not Select mode)
keymap({ "n", "x" }, "<Space>", "<Nop>", opts)
vim.g.mapleader = " "
vim.g.maplocalleader = " "

-- Modes
--   normal_mode = "n",
--   insert_mode = "i",
--   visual_mode = "v",
--   visual_block_mode = "x",
--   term_mode = "t",
--   command_mode = "c",

-- Normal --
-- Respect soft wraps when moving around
keymap("n", "j", "gj", opts)
keymap("n", "k", "gk", opts)

-- Search & multicursor: <Esc> clears search highlights and active multicursors
keymap(
  "n",
  "<Esc>",
  '<cmd>nohlsearch|call nvim_buf_clear_namespace(0, nvim_create_namespace("nvim.multicursor"), 0, -1)<cr><Esc>',
  opts
)

-- Navigate buffers
keymap("n", "<S-l>", ":bnext<CR>", opts)
keymap("n", "<S-h>", ":bprevious<CR>", opts)

-- Nagivate tabs
keymap("n", "<S-Right>", ":tabnext<CR>", opts)
keymap("n", "<S-Left>", ":tabprevious<CR>", opts)

-- Move text up and down
keymap("n", "<A-j>", "<Esc>:m .+1<CR>==gi", opts)
keymap("n", "<A-k>", "<Esc>:m .-2<CR>==gi", opts)

-- Insert --
-- Press jk fast to enter
-- keymap("i", "jk", "<ESC>", opts)
keymap("i", "<Down>", "<C-o>gj", opts)
keymap("i", "<Up>", "<C-o>gk", opts)

-- Visual ("x" excludes Select mode so snippet placeholders can be typed over) --
-- Respect soft wraps when moving around
keymap("x", "j", "gj", opts)
keymap("x", "k", "gk", opts)

-- Stay in indent mode
keymap("x", "<", "<gv", opts)
keymap("x", ">", ">gv", opts)

-- Paste without overwriting the default register
keymap("x", "p", '"_dP', opts)

-- Move text up and down
keymap("x", "J", ":move '>+1<CR>gv-gv", opts)
keymap("x", "K", ":move '<-2<CR>gv-gv", opts)
keymap("x", "<A-j>", ":move '>+1<CR>gv-gv", opts)
keymap("x", "<A-k>", ":move '<-2<CR>gv-gv", opts)

-- Quick Fix
keymap("n", "<leader>co", "<cmd>copen<cr>", { silent = true, desc = "Open quickfix" })
keymap("n", "<leader>cc", "<cmd>cclose<cr>", { silent = true, desc = "Close quickfix" })

-- Only load the following keymaps if not in vscode.
if not vim.g.vscode then
  -- Better window navigation
  keymap("n", "<C-h>", "<C-w>h", opts)
  keymap("n", "<C-j>", "<C-w>j", opts)
  keymap("n", "<C-k>", "<C-w>k", opts)
  keymap("n", "<C-l>", "<C-w>l", opts)

  -- Resize with arrows
  keymap("n", "<C-Up>", ":resize -2<CR>", opts)
  keymap("n", "<C-Down>", ":resize +2<CR>", opts)
  keymap("n", "<C-Left>", ":vertical resize -2<CR>", opts)
  keymap("n", "<C-Right>", ":vertical resize +2<CR>", opts)

  -- Buffers
  -- <C-q> (close buffer, keep window) lives in plugins/snacks.lua
  keymap("n", "<C-S-q>", "<cmd>qa<cr>", { silent = true, desc = "Quit all" })
else
  keymap("n", "<leader><Space>", "<cmd>nohlsearch<cr>", opts)

  -- Better window navigation
  keymap("n", "<C-A-h>", "<C-w>h", opts)
  keymap("n", "<C-A-j>", "<C-w>j", opts)
  keymap("n", "<C-A-k>", "<C-w>k", opts)
  keymap("n", "<C-A-l>", "<C-w>l", opts)

  -- Resize with arrows
  keymap("n", "<C-A-Up>", ":resize -2<CR>", opts)
  keymap("n", "<C-A-Down>", ":resize +2<CR>", opts)
  keymap("n", "<C-A-Left>", ":vertical resize -2<CR>", opts)
  keymap("n", "<C-A-Right>", ":vertical resize +2<CR>", opts)
end
