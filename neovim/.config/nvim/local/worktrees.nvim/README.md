# worktrees.nvim

Jump between the git worktrees of a repository, such as the ones Claude Code,
Cursor, Antigravity, Gemini CLI or other agents create per session.

- **switch**: re-root the editor in another worktree. Open files of the current
  worktree are closed and reopened at the same paths in the new one, the cursor
  stays put, the cwd keeps the same subdirectory, and language servers left
  without buffers in the old worktree are stopped. Refuses while any of those
  files has unsaved changes.
- **tab**: open another worktree in a new tab with a tab-local cwd (`:tcd`),
  showing the current file's copy there. Nothing else changes.
- **diff**: `:vertical diffsplit` the current file against its copy in another
  worktree.

Worktrees are listed with `git worktree list --porcelain -z` (git 2.36+), so
nested worktrees (`.claude/worktrees/…`), sibling directories, detached,
locked and prunable entries all work. Picking goes through `vim.ui.select`,
so whichever picker replaces it (snacks, telescope, fzf-lua) is used.

## Install (lazy.nvim)

```lua
{
  "you/worktrees.nvim",
  cmd = "Worktree",
  keys = {
    { "<leader>gw", function() require("worktrees").pick() end, desc = "Switch worktree" },
    { "<leader>gW", function() require("worktrees").pick("tab") end, desc = "Open worktree in tab" },
    { "<leader>gD", function() require("worktrees").pick("diff") end, desc = "Diff file against worktree" },
  },
  opts = {},
}
```

## Commands

```
:Worktree                      pick a worktree and switch to it
:Worktree {target}             switch to {target}
:Worktree tab [{target}]       open {target} (or pick one) in a new tab
:Worktree diff [{target}]      diff the current file against {target}
```

`{target}` is a path, a branch name, a full ref or the worktree's directory
name, and completes with `<Tab>`.

## Lua API

```lua
local worktrees = require("worktrees")
worktrees.pick(action?)   -- "switch" (default), "tab" or "diff"
worktrees.switch(target)  -- target: path, branch, dir name or a list() entry
worktrees.tab(target)
worktrees.diff(target)
worktrees.list()          -- entries with path, branch, head, current, tag, …
```

## Options

```lua
require("worktrees").setup({
  -- Label worktrees whose path matches a Lua pattern.
  tags = {
    { pattern = "/%.claude/worktrees/", name = "claude" },
    { pattern = "/%.cursor/worktrees/", name = "cursor" },
    { pattern = "/%.gemini/antigravity/worktrees/", name = "antigravity" },
    { pattern = "/%.gemini/worktrees/", name = "gemini" },
    { pattern = "/%.grok/", name = "grok" },
  },
  -- Stop language servers rooted in the old worktree once they have no buffers.
  lsp_cleanup = true,
  -- Called before the old worktree's buffers are closed (cwd is still the old one).
  on_leave = nil, -- fun(ev: { from, to, dir, files })
  -- Called after the cd. Return true if you restored the editor yourself
  -- (e.g. a session), so the open files are not reopened.
  on_enter = nil, -- fun(ev): boolean?
})
```

Per-worktree sessions with [auto-session](https://github.com/rmagatti/auto-session):

```lua
opts = {
  on_leave = function() require("auto-session").auto_save_session() end,
  on_enter = function() return require("auto-session").auto_restore_session() end,
}
```

## Tests

[mini.test](https://github.com/nvim-mini/mini.test), run from a Neovim that
has mini.test set up:

```lua
MiniTest.run({ collect = { find_files = function() return { "tests/test_worktrees.lua" } end } })
```
