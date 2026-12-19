-- Next edit suggestions (NES) and AI CLI integration. NES needs the copilot
-- language server (enabled in config/lsp.lua); sign in with :LspCopilotSignIn.
--
-- CLI workflow: <leader>ac / <leader>ag open Claude Code / Antigravity in a
-- split, running in the project root with full repo access. Sessions live in
-- tmux, so they survive closing Neovim. Context is sent as `@file :L1-L9`
-- references the agent reads itself:
--   <leader>aq  ask a question about the cursor position / visual selection
--   <leader>at  paste a reference to the cursor position / selection
--   <leader>af  paste a reference to the current file
--   <leader>av  paste the selected text itself
--   <leader>ap  pick a canned prompt (explain, fix, tests, review, ...)
--   <a-a>       in any snacks picker (files, grep, explorer): send the items
-- In the CLI window: <c-.> hides it, <c-z> jumps back to the code, <c-p>
-- inserts a prompt, <c-f>/<c-b> insert files/buffers, <c-q> enters normal mode.

local function cli()
  return require("sidekick.cli")
end

--- Ask a question about the code under the cursor (or the visual selection).
--- The context is captured before the input box opens, since opening it ends
--- visual mode.
---@param name? string CLI tool to ask; nil uses the attached one (or picks)
local function ask(name)
  local ctx = require("sidekick.cli.context").get()
  vim.ui.input({ prompt = "Ask " .. (name or "AI") .. ": " }, function(question)
    if not question or vim.trim(question) == "" then
      return
    end
    local _, text = ctx:render({ msg = "{this}\n" .. question })
    if not text then
      return vim.notify("Nothing to send", vim.log.levels.WARN, { title = "Sidekick" })
    end
    cli().send({ name = name, text = text, submit = true })
  end)
end

local M = {
  "folke/sidekick.nvim",
  event = "VeryLazy", -- NES listens for edits, so load it before any key is pressed
  opts = {
    cli = {
      mux = {
        backend = "tmux",
        enabled = true,
      },
      -- Only these show up in the picker; see config() for why that needs pruning
      tools = {
        claude = {},
        antigravity = {
          cmd = { "agy" },
          is_proc = "\\<agy\\>",
          url = "https://antigravity.google",
        },
      },
      prompts = {
        overview = "Give me an overview of this codebase: what it does, how it is structured, the main entry points and how the pieces fit together.",
        trace = "Trace how {this} is used across the codebase: who calls it, what data flows through it and what side effects it has.",
        risks = "Review {file} for bugs, dead code, duplicated logic and risky patterns. List what you find, most serious first, and don't change anything yet.",
      },
    },
  },
  config = function(_, opts)
    require("sidekick").setup(opts)
    -- setup() deep-merges opts into the defaults, which ship a dozen CLIs
    -- (cursor, codex, gemini, ...). Drop every tool not configured above.
    local tools = require("sidekick.config").cli.tools
    for name in pairs(tools) do
      if not opts.cli.tools[name] then
        tools[name] = nil
      end
    end
  end,
  -- stylua: ignore
  keys = {
    {
      "<tab>",
      function()
        -- if there is a next edit, jump to it, otherwise apply it if any
        if not require("sidekick").nes_jump_or_apply() then
          return "<Tab>" -- fallback to normal tab
        end
      end,
      expr = true,
      desc = "Goto/Apply Next Edit Suggestion",
    },
    { "<c-.>", function() cli().focus() end, mode = { "n", "x", "i", "t" }, desc = "Sidekick Switch Focus" },

    -- Open / switch CLIs
    { "<leader>aa", function() cli().toggle() end, desc = "Toggle AI CLI" },
    { "<leader>ac", function() cli().toggle({ name = "claude", focus = true }) end, desc = "Toggle Claude Code" },
    { "<leader>ag", function() cli().toggle({ name = "antigravity", focus = true }) end, desc = "Toggle Antigravity" },
    { "<leader>as", function() cli().select({ filter = { installed = true } }) end, desc = "Select AI CLI" },
    { "<leader>ax", function() cli().close() end, desc = "Close AI CLI session" },

    -- Ask about code
    { "<leader>aq", function() ask() end, mode = { "n", "x" }, desc = "Ask about this" },
    { "<leader>aQ", function() ask("claude") end, mode = { "n", "x" }, desc = "Ask Claude about this" },
    { "<leader>aG", function() ask("antigravity") end, mode = { "n", "x" }, desc = "Ask Antigravity about this" },
    { "<leader>ae", function() cli().send({ prompt = "explain", submit = true }) end, mode = { "n", "x" }, desc = "Explain this" },
    { "<leader>ad", function() cli().send({ prompt = "diagnostics", submit = true }) end, desc = "Fix file diagnostics" },
    { "<leader>ar", function() cli().send({ prompt = "changes", submit = true }) end, desc = "Review my changes" },
    { "<leader>ap", function() cli().prompt() end, mode = { "n", "x" }, desc = "Pick AI prompt" },

    -- Add context to the prompt without sending it
    { "<leader>at", function() cli().send({ msg = "{this}" }) end, mode = { "n", "x" }, desc = "Send this (position/selection)" },
    { "<leader>af", function() cli().send({ msg = "{file}" }) end, desc = "Send file" },
    { "<leader>av", function() cli().send({ msg = "{selection}" }) end, mode = { "x" }, desc = "Send selected text" },
    { "<leader>ab", function() cli().send({ msg = "{buffers}" }) end, desc = "Send open buffers" },
  },
}
return M
