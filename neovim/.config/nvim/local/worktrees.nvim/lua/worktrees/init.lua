-- worktrees.nvim: jump between the git worktrees of a repository.
--
--   switch: re-root the whole editor in another worktree, reopening your files there
--   tab:    open another worktree in a new tab (:tcd), leaving everything else alone
--   diff:   diff the current file against its copy in another worktree
--
-- Worktrees are picked with vim.ui.select, so any picker that replaces it works.
local git = require "worktrees.git"

local M = {}

---@class worktrees.SwitchEvent
---@field from? worktrees.Worktree Worktree being left (nil when the cwd was outside the repo)
---@field to worktrees.Worktree Worktree being entered
---@field dir string Directory the editor is changing to
---@field files string[] Open files of `from`, relative to its root

---@class worktrees.Config
---@field tags { pattern: string, name: string }[] Label worktrees whose path matches a Lua pattern
---@field lsp_cleanup boolean After a switch, stop language servers rooted in the old worktree that have no buffers left
---@field on_leave? fun(ev: worktrees.SwitchEvent) Called before the old worktree's buffers are closed (cwd is still the old one)
---@field on_enter? fun(ev: worktrees.SwitchEvent): boolean? Called after the cd. Return true if you restored the editor yourself (e.g. a session), so the open files are not reopened
M.config = {
  tags = {
    { pattern = "/%.claude/worktrees/", name = "claude" },
    { pattern = "/%.cursor/worktrees/", name = "cursor" },
    { pattern = "/%.gemini/antigravity/worktrees/", name = "antigravity" },
    { pattern = "/%.gemini/worktrees/", name = "gemini" },
    { pattern = "/%.grok/", name = "grok" },
  },
  lsp_cleanup = true,
  on_leave = nil,
  on_enter = nil,
}

---@param opts? worktrees.Config
function M.setup(opts)
  M.config = vim.tbl_extend("force", M.config, opts or {})
end

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "Worktrees" })
end

---@param wt worktrees.Worktree
---@return string
local function display(wt)
  return wt.branch or vim.fn.fnamemodify(wt.path, ":~")
end

---@param path string
local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

---@param path string
local function isdir(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

--- Resolved path of a buffer's file, or nil for buffers that aren't files.
---@param buf integer
---@return string?
local function buf_path(buf)
  if vim.bo[buf].buftype ~= "" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" then
    return nil
  end
  return git.realpath(name)
end

---@class worktrees.Context
---@field cwd string Resolved current directory
---@field list worktrees.Worktree[]
---@field current? worktrees.Worktree

--- The repository's worktrees, found from the cwd or else the current buffer.
---@return worktrees.Context?
local function context()
  local cwd = git.realpath(vim.fn.getcwd())
  local list, err = git.list(cwd)
  local file = buf_path(vim.api.nvim_get_current_buf())
  if not list and file then
    list, err = git.list(vim.fs.dirname(file))
  end
  if not list then
    notify("Not in a git repository" .. (err and err ~= "" and (": " .. err) or ""), vim.log.levels.WARN)
    return nil
  end
  local current = git.owner(cwd, list) or (file and git.owner(file, list))
  for _, wt in ipairs(list) do
    wt.current = wt == current
    for _, tag in ipairs(M.config.tags) do
      if wt.path:find(tag.pattern) then
        wt.tag = tag.name
        break
      end
    end
  end
  return { cwd = cwd, list = list, current = current }
end

--- Find a worktree by path, branch, full ref or directory name.
---@param target string|worktrees.Worktree
---@param list worktrees.Worktree[]
---@return worktrees.Worktree?
local function resolve(target, list)
  if type(target) == "table" then
    for _, wt in ipairs(list) do
      if wt.path == target.path then
        return wt
      end
    end
    return nil
  end
  local path = vim.fs.normalize(target) -- expands ~ and $VARS
  if not vim.startswith(path, "/") then
    path = vim.fn.getcwd() .. "/" .. path
  end
  path = git.realpath(vim.fs.normalize(path))
  for _, wt in ipairs(list) do
    if wt.path == path then
      return wt
    end
  end
  for _, field in ipairs { "branch", "ref" } do
    for _, wt in ipairs(list) do
      if wt[field] == target then
        return wt
      end
    end
  end
  for _, wt in ipairs(list) do
    if vim.fs.basename(wt.path) == target then
      return wt
    end
  end
end

--- Resolve `target` to a worktree other than the current one, or notify why not.
---@param target string|worktrees.Worktree
---@return worktrees.Context?, worktrees.Worktree?
local function target_of(target)
  local ctx = context()
  if not ctx then
    return nil
  end
  local to = resolve(target, ctx.list)
  if not to then
    notify(("No worktree matches %q"):format(type(target) == "table" and target.path or target), vim.log.levels.WARN)
    return nil
  end
  if to.bare then
    notify("That is the bare repository, not a worktree", vim.log.levels.WARN)
    return nil
  end
  if to.prunable then
    notify(("%s no longer exists on disk (run `git worktree prune`)"):format(to.path), vim.log.levels.WARN)
    return nil
  end
  return ctx, to
end

--- Directory to land in: the same subdirectory as now, if it exists there.
---@param ctx worktrees.Context
---@param to worktrees.Worktree
local function landing_dir(ctx, to)
  local sub = ctx.current and git.relpath(ctx.current.path, ctx.cwd)
  if sub and sub ~= "" and isdir(to.path .. "/" .. sub) then
    return to.path .. "/" .. sub
  end
  return to.path
end

--- Stop language servers rooted in `wt` that no longer have any buffers.
---@param wt worktrees.Worktree
---@param list worktrees.Worktree[]
local function stop_idle_clients(wt, list)
  for _, client in ipairs(vim.lsp.get_clients()) do
    local root = client.root_dir and git.realpath(client.root_dir)
    if root and git.owner(root, list) == wt and next(client.attached_buffers) == nil then
      client:stop()
    end
  end
end

--- Re-root the editor in another worktree. Open files of the current worktree
--- are closed and reopened at the same paths in the new one (unless `on_enter`
--- restored a session). Refuses when any of those files has unsaved changes.
---@param target string|worktrees.Worktree Path, branch or directory name
---@return boolean switched
function M.switch(target)
  local ctx, to = target_of(target)
  if not ctx or not to then
    return false
  end
  local from = ctx.current
  if from == to then
    notify("Already in " .. display(to))
    return false
  end

  -- Open files of the worktree being left (other files stay open).
  local bufs, files, modified = {}, {}, {}
  local cur_buf = vim.api.nvim_get_current_buf()
  local cur_file
  if from then
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      local path = vim.bo[buf].buflisted and buf_path(buf)
      if path and git.owner(path, ctx.list) == from then
        local rel = assert(git.relpath(from.path, path))
        table.insert(bufs, buf)
        table.insert(files, rel)
        if buf == cur_buf then
          cur_file = rel
        end
        if vim.bo[buf].modified then
          table.insert(modified, rel)
        end
      end
    end
  end
  if #modified > 0 then
    notify("Unsaved changes, not switching:\n  " .. table.concat(modified, "\n  "), vim.log.levels.WARN)
    return false
  end
  local cursor = vim.api.nvim_win_get_cursor(0)

  ---@type worktrees.SwitchEvent
  local ev = { from = from, to = to, dir = landing_dir(ctx, to), files = files }

  if M.config.on_leave then
    local ok, err = pcall(M.config.on_leave, ev)
    if not ok then
      notify("on_leave failed: " .. tostring(err), vim.log.levels.ERROR)
    end
  end

  for _, buf in ipairs(bufs) do
    pcall(vim.api.nvim_buf_delete, buf, {})
  end
  vim.cmd.cd(vim.fn.fnameescape(ev.dir))

  local restored = false
  if M.config.on_enter then
    local ok, res = pcall(M.config.on_enter, ev)
    if not ok then
      notify("on_enter failed: " .. tostring(res), vim.log.levels.ERROR)
    end
    restored = ok and res == true
  end

  if not restored then
    local missing, first = {}, nil
    for _, rel in ipairs(files) do
      local path = to.path .. "/" .. rel
      if exists(path) then
        vim.cmd.badd(vim.fn.fnameescape(path))
        first = first or path
      else
        table.insert(missing, rel)
      end
    end
    local land = cur_file and exists(to.path .. "/" .. cur_file) and (to.path .. "/" .. cur_file) or first
    if land then
      vim.cmd.edit(vim.fn.fnameescape(land))
      if land == to.path .. "/" .. (cur_file or "") then
        pcall(vim.api.nvim_win_set_cursor, 0, cursor)
      end
    end
    if #missing > 0 then
      notify(("Not in %s, closed:\n  %s"):format(display(to), table.concat(missing, "\n  ")), vim.log.levels.WARN)
    end
  end

  if from and M.config.lsp_cleanup then
    vim.schedule(function()
      stop_idle_clients(from, ctx.list)
    end)
  end
  return true
end

--- Open another worktree in a new tab with a tab-local cwd, showing the
--- current file's copy there when it exists.
---@param target string|worktrees.Worktree
---@return boolean opened
function M.tab(target)
  local ctx, to = target_of(target)
  if not ctx or not to then
    return false
  end
  local path = buf_path(vim.api.nvim_get_current_buf())
  local owner = path and git.owner(path, ctx.list)
  local rel = owner and git.relpath(owner.path, path)
  local cursor = vim.api.nvim_win_get_cursor(0)

  vim.cmd.tabnew()
  vim.cmd.tcd(vim.fn.fnameescape(landing_dir(ctx, to)))
  if rel and exists(to.path .. "/" .. rel) then
    vim.cmd.edit(vim.fn.fnameescape(to.path .. "/" .. rel))
    pcall(vim.api.nvim_win_set_cursor, 0, cursor)
  end
  return true
end

--- Diff the current file against its copy in another worktree (vertical split).
---@param target string|worktrees.Worktree
---@return boolean opened
function M.diff(target)
  local ctx, to = target_of(target)
  if not ctx or not to then
    return false
  end
  local path = buf_path(vim.api.nvim_get_current_buf())
  local owner = path and git.owner(path, ctx.list)
  if not path or not owner then
    notify("The current buffer is not a file in this repository", vim.log.levels.WARN)
    return false
  end
  if owner == to then
    notify("The current file is already in " .. display(to), vim.log.levels.WARN)
    return false
  end
  local other = to.path .. "/" .. git.relpath(owner.path, path)
  if not exists(other) then
    notify(("%s does not exist in %s"):format(git.relpath(owner.path, path), display(to)), vim.log.levels.WARN)
    return false
  end
  vim.cmd("vertical diffsplit " .. vim.fn.fnameescape(other))
  return true
end

--- The repository's worktrees (bare entries excluded), marked with `current` and `tag`.
---@return worktrees.Worktree[]
function M.list()
  local ctx = context()
  if not ctx then
    return {}
  end
  return vim.tbl_filter(function(wt)
    return not wt.bare
  end, ctx.list)
end

--- vim.ui.select label for each worktree, with the columns lined up.
---@param list worktrees.Worktree[]
---@return fun(wt: worktrees.Worktree): string
function M.formatter(list)
  local width = { tag = 0, branch = 0, age = 0 }
  local function branch(wt)
    return wt.branch or "(detached)"
  end
  for _, wt in ipairs(list) do
    width.tag = math.max(width.tag, #(wt.tag or ""))
    width.branch = math.max(width.branch, vim.fn.strdisplaywidth(branch(wt)))
    width.age = math.max(width.age, #(wt.age or ""))
  end
  local function pad(s, n)
    return s .. string.rep(" ", n - vim.fn.strdisplaywidth(s))
  end
  return function(wt)
    local parts = { wt.current and "●" or " " }
    if width.tag > 0 then
      table.insert(parts, pad(wt.tag or "", width.tag))
    end
    table.insert(parts, pad(branch(wt), width.branch))
    table.insert(parts, (wt.head or ""):sub(1, 7))
    if width.age > 0 then
      table.insert(parts, pad(wt.age or "", width.age))
    end
    table.insert(parts, vim.fn.fnamemodify(wt.path, ":~"))
    if wt.locked then
      table.insert(parts, "[locked]")
    end
    if wt.prunable then
      table.insert(parts, "[prunable]")
    end
    return table.concat(parts, "  ")
  end
end

local prompts = {
  switch = "Switch to worktree",
  tab = "Open worktree in tab",
  diff = "Diff file against worktree",
}

--- Pick a worktree with vim.ui.select and run an action on it.
---@param action? "switch"|"tab"|"diff" (default "switch")
function M.pick(action)
  action = action or "switch"
  assert(prompts[action], "unknown action: " .. tostring(action))
  local ctx = context()
  if not ctx then
    return
  end
  local items = vim.tbl_filter(function(wt)
    return not wt.bare
  end, ctx.list)
  git.add_ages(items, ctx.cwd)
  vim.ui.select(items, {
    prompt = prompts[action],
    kind = "worktree",
    format_item = M.formatter(items),
  }, function(wt)
    if wt then
      M[action](wt)
    end
  end)
end

M.actions = vim.tbl_keys(prompts)
table.sort(M.actions)

--- Completion for :Worktree: actions first, then branches and directory names.
---@param arglead string
---@param cmdline string
---@param cursorpos integer
---@return string[]
function M.complete(arglead, cmdline, cursorpos)
  local before = vim.split(vim.trim(cmdline:sub(1, cursorpos - #arglead)), "%s+")
  local candidates = {}
  if #before == 1 then
    vim.list_extend(candidates, M.actions)
  elseif not (#before == 2 and prompts[before[2]]) then
    return {}
  end
  local ctx = context()
  for _, wt in ipairs(ctx and ctx.list or {}) do
    if not wt.bare then
      if wt.branch then
        table.insert(candidates, wt.branch)
      end
      table.insert(candidates, vim.fs.basename(wt.path))
    end
  end
  local seen = {}
  return vim.tbl_filter(function(c)
    local keep = vim.startswith(c, arglead) and not seen[c]
    seen[c] = true
    return keep
  end, candidates)
end

return M
