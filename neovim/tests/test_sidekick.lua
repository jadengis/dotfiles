-- sidekick.nvim AI CLI integration (plugins/sidekick.lua).
local H = require "tests.helpers"
local eq = H.eq

local child = H.new_child()
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      H.wait(child, [[package.loaded["sidekick"] ~= nil]])
    end,
    post_once = child.stop,
  },
})

T["only Claude Code and Antigravity are offered"] = function()
  local tools = child.lua [[
    local names = vim.tbl_keys(require("sidekick.config").tools())
    table.sort(names)
    return names
  ]]
  eq(tools, { "antigravity", "claude" })
  eq(child.lua_get [[require("sidekick.config").get_tool("antigravity").cmd]], { "agy" })
  H.expect_no_errors(child)
end

T["custom prompts are registered"] = function()
  local prompts = child.lua_get [[require("sidekick.config").cli.prompts]]
  for _, name in ipairs({ "overview", "trace", "risks", "explain" }) do
    eq(type(prompts[name]), "string")
  end
end

-- Stub the input box and the CLI so nothing is started; returns what <leader>aq sent.
local function ask(keys)
  local dir = H.tmpdir({ ["src/a.lua"] = "local x = 1\nlocal y = 2\nlocal z = 3\nreturn x" })
  child.cmd("cd " .. dir)
  child.cmd "edit src/a.lua"
  child.lua [[
    vim.ui.input = function(_, cb) cb("why is this here?") end
    require("sidekick.cli").send = function(opts)
      _G.sent = { name = opts.name, submit = opts.submit, text = require("sidekick.text").to_string(opts.text) }
    end
  ]]
  child.type_keys(unpack(keys))
  eq(H.wait(child, "_G.sent ~= nil"), true)
  return child.lua_get "_G.sent"
end

T["<leader>aq asks about the visual selection"] = function()
  local sent = ask({ "2G", "Vj", " aq" })
  eq(sent.submit, true)
  eq(sent.text, "@src/a.lua :L2-L3\nwhy is this here?")
  H.expect_no_errors(child)
end

T["<leader>aQ asks Claude about the cursor position"] = function()
  local sent = ask({ "3G", " aQ" })
  eq(sent.name, "claude")
  eq(sent.text:match "^@src/a%.lua :L3:C%d+\nwhy is this here%?$" ~= nil, true)
end

return T
