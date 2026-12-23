-- worktrees.nvim: jump between and clean up the git worktrees of a repository.
--
--   switch:  re-root the whole editor in another worktree, reopening your files there
--   tab:     open another worktree in a new tab (:tcd), leaving everything else alone
--   diff:    diff the current file against its copy in another worktree
--   remove:  remove a worktree (switching away first if it is current)
--   cleanup: remove worktrees already merged into the default/base branch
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
---@field lsp_cleanup boolean After a switch or removal, stop language servers rooted in the old worktree that have no buffers left
---@field base_branch? string Branch/ref to check merges against in cleanup() (nil auto-detects the default branch)
---@field delete_branch boolean Delete a worktree's local branch when removing/cleaning it up
---@field on_leave? fun(ev: worktrees.SwitchEvent) Called before the old worktree's buffers are closed (cwd is still the old one)
---@field on_enter? fun(ev: worktrees.SwitchEvent): boolean? Called after the cd. Return true if you restored the editor yourself (e.g. a session), so the open files are not reopened
---@field on_remove? fun(wt: worktrees.Worktree) Called after a worktree has been removed
M.config = {
  tags = {
    { pattern = "/%.claude/worktrees/", name = "claude" },
    { pattern = "/%.cursor/worktrees/", name = "cursor" },
    { pattern = "/%.gemini/antigravity/worktrees/", name = "antigravity" },
    { pattern = "/%.gemini/worktrees/", name = "gemini" },
    { pattern = "/%.grok/", name = "grok" },
  },
  lsp_cleanup = true,
  base_branch = nil,
  delete_branch = true,
  on_leave = nil,
  on_enter = nil,
  on_remove = nil,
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

--- Resolve `target` to a worktree, or notify why not.
---@param target string|worktrees.Worktree
---@param allow_prunable? boolean
---@return worktrees.Context?, worktrees.Worktree?
local function target_of(target, allow_prunable)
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
  if to.prunable and not allow_prunable then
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

--- Listed buffers belonging to `wt`, separated into all buffers and modified relative paths.
---@param wt worktrees.Worktree
---@param list worktrees.Worktree[]
---@return integer[] bufs, string[] modified
local function worktree_buffers(wt, list)
  local bufs, modified = {}, {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local path = vim.bo[buf].buflisted and buf_path(buf)
    if path and git.owner(path, list) == wt then
      table.insert(bufs, buf)
      if vim.bo[buf].modified then
        table.insert(modified, assert(git.relpath(wt.path, path)))
      end
    end
  end
  return bufs, modified
end

--- Pick a surviving worktree not in `excluding`, preferring the main worktree.
---@param list worktrees.Worktree[]
---@param excluding table<string, boolean>
---@return worktrees.Worktree?
local function fallback_worktree(list, excluding)
  local alt
  for _, wt in ipairs(list) do
    if not wt.bare and not wt.prunable and not excluding[wt.path] then
      if wt.main then
        return wt
      end
      alt = alt or wt
    end
  end
  return alt
end

--- Directory from which to run git worktree commands while removing `excluding`.
---@param list worktrees.Worktree[]
---@param excluding table<string, boolean>
---@param default_cwd string
---@return string
local function repo_cwd(list, excluding, default_cwd)
  local fb = fallback_worktree(list, excluding)
  if fb then
    return fb.path
  end
  for _, wt in ipairs(list) do
    if wt.bare and not excluding[wt.path] then
      return wt.path
    end
  end
  return default_cwd
end

--- Detach tabs, buffers, and idle LSP clients from `wt` before removing it.
---@param wt worktrees.Worktree
---@param list worktrees.Worktree[]
---@param fallback? worktrees.Worktree
local function detach_worktree(wt, list, fallback)
  if fallback then
    for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
      local tabnr = vim.api.nvim_tabpage_get_number(tab)
      local tcwd = git.realpath(vim.fn.getcwd(-1, tabnr))
      if git.owner(tcwd, list) == wt then
        vim.api.nvim_win_call(vim.api.nvim_tabpage_get_win(tab), function()
          vim.cmd.tcd(vim.fn.fnameescape(fallback.path))
        end)
      end
    end
  end
  local bufs = worktree_buffers(wt, list)
  for _, buf in ipairs(bufs) do
    if not vim.bo[buf].modified then
      pcall(vim.api.nvim_buf_delete, buf, {})
    end
  end
  if M.config.lsp_cleanup then
    vim.schedule(function()
      stop_idle_clients(wt, list)
    end)
  end
end

--- Remove a single resolved worktree without prompting or notifying.
---@param wt worktrees.Worktree
---@param ctx worktrees.Context
---@param opts { force?: boolean, delete_branch?: boolean, force_branch?: boolean, excluding?: table<string, boolean> }
---@return boolean ok, string? err, { branch_deleted: boolean, branch_err?: string }? info
local function remove_one(wt, ctx, opts)
  if wt.bare or wt.main then
    return false, "Cannot remove the main worktree"
  end
  if wt.locked and not opts.force then
    return false, "Worktree is locked"
  end
  if not wt.prunable then
    local _, modified = worktree_buffers(wt, ctx.list)
    if #modified > 0 then
      return false, "Unsaved changes: " .. table.concat(modified, ", ")
    end
  end

  local excluding = opts.excluding or { [wt.path] = true }
  local fallback = fallback_worktree(ctx.list, excluding)
  if wt.current then
    if not fallback then
      return false, "No other worktree to switch to"
    end
    if not M.switch(fallback) then
      return false, "Could not switch away from " .. display(wt)
    end
    wt.current = false
  end

  if not wt.prunable then
    detach_worktree(wt, ctx.list, fallback)
  end

  local cwd = repo_cwd(ctx.list, excluding, ctx.cwd)
  local ok, err
  if wt.prunable then
    ok, err = git.prune(cwd)
  else
    ok, err = git.remove(wt.path, opts.force, wt.locked ~= nil, cwd)
  end
  if not ok then
    return false, err or "Failed to remove worktree"
  end

  local branch_deleted, branch_err = false, nil
  if wt.branch and opts.delete_branch then
    branch_deleted, branch_err = git.delete_branch(wt.branch, opts.force or opts.force_branch, cwd)
  end

  if M.config.on_remove then
    local hook_ok, hook_err = pcall(M.config.on_remove, wt)
    if not hook_ok then
      notify("on_remove failed: " .. tostring(hook_err), vim.log.levels.ERROR)
    end
  end

  return true, nil, { branch_deleted = branch_deleted, branch_err = branch_err }
end

---@class worktrees.RemoveOpts
---@field force? boolean Force removal even if dirty or locked, and force-delete the branch
---@field delete_branch? boolean Delete the local branch after removing the worktree (defaults to config.delete_branch)
---@field force_branch? boolean Use `git branch -D` when deleting the branch
---@field confirm? boolean Ask for confirmation before removing (default false)

--- Remove a worktree (and optionally its local branch). Switches to the main
--- worktree first if `target` is the current worktree.
---@param target string|worktrees.Worktree Path, branch or directory name
---@param opts? worktrees.RemoveOpts
---@return boolean removed
function M.remove(target, opts)
  opts = opts or {}
  local ctx, to = target_of(target, true)
  if not ctx or not to then
    return false
  end
  if to.main then
    notify("Cannot remove the main worktree", vim.log.levels.WARN)
    return false
  end
  if to.locked and not opts.force then
    notify(("%s is locked (use force to remove)"):format(display(to)), vim.log.levels.WARN)
    return false
  end
  if not to.prunable then
    local _, modified = worktree_buffers(to, ctx.list)
    if #modified > 0 then
      notify("Unsaved changes, not removing:\n  " .. table.concat(modified, "\n  "), vim.log.levels.WARN)
      return false
    end
  end
  if opts.confirm then
    local label = display(to)
    local path = vim.fn.fnamemodify(to.path, ":~")
    local verb = to.prunable and "Prune" or (opts.force and "Force remove" or "Remove")
    local msg = ("%s worktree %s (%s)?"):format(verb, label, path)
    if vim.fn.confirm(msg, "&Remove\n&Cancel", 2) ~= 1 then
      return false
    end
  end

  local delete_branch = opts.delete_branch
  if delete_branch == nil then
    delete_branch = M.config.delete_branch
  end

  local ok, err, info = remove_one(to, ctx, {
    force = opts.force,
    delete_branch = delete_branch,
    force_branch = opts.force_branch,
  })
  if not ok then
    notify(("Failed to remove %s: %s"):format(display(to), err or "unknown error"), vim.log.levels.WARN)
    return false
  end

  local label = display(to)
  if to.prunable then
    if info and info.branch_deleted then
      notify(("Pruned worktree %s and deleted branch %s"):format(label, to.branch))
    else
      notify("Pruned worktree " .. label)
    end
  elseif info and info.branch_deleted then
    notify(("Removed worktree %s and branch %s"):format(label, to.branch))
  elseif to.branch and delete_branch then
    notify(("Removed worktree %s (kept unmerged branch %s)"):format(label, to.branch))
  else
    notify("Removed worktree " .. label)
  end
  return true
end

---@class worktrees.MergedResult
---@field base string Display name of the base branch/ref used
---@field removable worktrees.Worktree[] Clean merged or prunable worktrees safe to remove
---@field skipped { worktree: worktrees.Worktree, reason: string }[] Merged worktrees skipped for safety

--- Inspect non-main worktrees and classify which are merged (or prunable) and
--- safe to remove versus skipped (locked, dirty, or unsaved buffers).
---@param opts? { base?: string }
---@return worktrees.MergedResult?
function M.merged(opts)
  opts = opts or {}
  local ctx = context()
  if not ctx then
    return nil
  end
  local base, err = git.resolve_base(opts.base or M.config.base_branch, ctx.list, ctx.cwd)
  if not base then
    notify(err or "Could not determine base branch", vim.log.levels.WARN)
    return nil
  end

  local base_branch = (base.name:gsub("^origin/", ""))
  local removable, skipped = {}, {}
  for _, wt in ipairs(ctx.list) do
    if not wt.bare and not wt.main and wt.branch ~= base.name and wt.branch ~= base_branch then
      if wt.prunable then
        wt.merged = git.merge_status(wt.head, base.refs, ctx.cwd)
        table.insert(removable, wt)
      else
        local status = git.merge_status(wt.head, base.refs, ctx.cwd)
        if status then
          wt.merged = status
          if wt.locked then
            table.insert(skipped, { worktree = wt, reason = "locked" })
          elseif #select(2, worktree_buffers(wt, ctx.list)) > 0 then
            table.insert(skipped, { worktree = wt, reason = "unsaved buffers" })
          elseif git.is_dirty(wt.path) then
            table.insert(skipped, { worktree = wt, reason = "uncommitted changes" })
          else
            table.insert(removable, wt)
          end
        end
      end
    end
  end
  git.add_ages(removable, ctx.cwd)
  return { base = base.name, removable = removable, skipped = skipped }
end

---@class worktrees.CleanupOpts
---@field base? string Base branch/ref to check merges against (defaults to config.base_branch or default branch)
---@field confirm? boolean Ask before removing (default true)
---@field delete_branch? boolean Delete merged local branches (defaults to config.delete_branch)

---@class worktrees.CleanupResult
---@field removed worktrees.Worktree[]
---@field skipped { worktree: worktrees.Worktree, reason: string }[]
---@field failed { worktree: worktrees.Worktree, err: string }[]

--- Clean up worktrees that are already merged into the base branch (and any
--- prunable worktrees whose directories are already gone).
---@param opts? worktrees.CleanupOpts
---@return worktrees.CleanupResult?
function M.cleanup(opts)
  opts = opts or {}
  local scan = M.merged { base = opts.base }
  if not scan then
    return nil
  end
  local removable, skipped = scan.removable, scan.skipped

  local function skipped_summary()
    return table.concat(
      vim.tbl_map(function(s)
        return ("%s (%s)"):format(display(s.worktree), s.reason)
      end, skipped),
      ", "
    )
  end

  if #removable == 0 then
    if #skipped > 0 then
      notify(
        ("No clean merged worktrees to remove (base: %s). Skipped: %s"):format(scan.base, skipped_summary()),
        vim.log.levels.INFO
      )
    else
      notify(("No merged worktrees to clean up (base: %s)"):format(scan.base), vim.log.levels.INFO)
    end
    return { removed = {}, skipped = skipped, failed = {} }
  end

  local delete_branch = opts.delete_branch
  if delete_branch == nil then
    delete_branch = M.config.delete_branch
  end

  local function execute(targets)
    local ctx = context()
    if not ctx then
      return { removed = {}, skipped = skipped, failed = {} }
    end
    local excluding = {}
    for _, wt in ipairs(targets) do
      excluding[wt.path] = true
    end
    local removed, failed = {}, {}
    for _, wt in ipairs(targets) do
      local live = resolve(wt, ctx.list) or wt
      live.merged = wt.merged
      local ok, err = remove_one(live, ctx, {
        delete_branch = delete_branch and live.branch ~= nil and live.merged ~= nil,
        force_branch = live.merged ~= nil,
        excluding = excluding,
      })
      if ok then
        table.insert(removed, live)
      else
        table.insert(failed, { worktree = live, err = err or "unknown error" })
      end
    end

    local lines = {}
    if #removed > 0 then
      local names = vim.tbl_map(display, removed)
      table.insert(
        lines,
        ("Cleaned up %d worktree%s: %s"):format(#removed, #removed == 1 and "" or "s", table.concat(names, ", "))
      )
    end
    if #skipped > 0 then
      table.insert(lines, "Skipped: " .. skipped_summary())
    end
    if #failed > 0 then
      local errs = vim.tbl_map(function(f)
        return ("%s (%s)"):format(display(f.worktree), f.err)
      end, failed)
      table.insert(lines, "Failed: " .. table.concat(errs, ", "))
    end
    if #lines > 0 then
      notify(table.concat(lines, "\n"), #failed > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
    end
    return { removed = removed, skipped = skipped, failed = failed }
  end

  if opts.confirm == false then
    return execute(removable)
  end

  local fmt = M.formatter(removable)
  local lines = {
    ("Clean up %d merged worktree%s (base: %s)?"):format(
      #removable,
      #removable == 1 and "" or "s",
      scan.base
    ),
  }
  for _, wt in ipairs(removable) do
    table.insert(lines, "  " .. fmt(wt))
  end
  if #skipped > 0 then
    table.insert(lines, ("Skipped %d: %s"):format(#skipped, skipped_summary()))
  end
  local msg = table.concat(lines, "\n")

  if #removable == 1 then
    if vim.fn.confirm(msg, "&Remove\n&Cancel", 2) == 1 then
      return execute(removable)
    end
    return { removed = {}, skipped = skipped, failed = {} }
  end

  local choice = vim.fn.confirm(msg, "&Remove all\n&Pick\n&Cancel", 3)
  if choice == 1 then
    return execute(removable)
  elseif choice == 2 then
    vim.ui.select(removable, {
      prompt = ("Remove merged worktree (base: %s)"):format(scan.base),
      kind = "worktree",
      format_item = fmt,
    }, function(wt)
      if wt then
        execute { wt }
      end
    end)
    return nil
  end
  return { removed = {}, skipped = skipped, failed = {} }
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
    if wt.merged then
      table.insert(parts, "[" .. wt.merged .. "]")
    end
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
  remove = "Remove worktree",
}

--- Pick a worktree with vim.ui.select and run an action on it.
---@param action? "switch"|"tab"|"diff"|"remove" (default "switch")
---@param opts? table Options forwarded to the action (e.g. `{ force = true }` for `"remove"`)
function M.pick(action, opts)
  action = action or "switch"
  assert(prompts[action], "unknown action: " .. tostring(action))
  local ctx = context()
  if not ctx then
    return
  end
  local items = vim.tbl_filter(function(wt)
    return not wt.bare and not (action == "remove" and wt.main)
  end, ctx.list)
  if #items == 0 then
    notify(action == "remove" and "No removable worktrees" or "No worktrees found", vim.log.levels.INFO)
    return
  end
  git.add_ages(items, ctx.cwd)
  vim.ui.select(items, {
    prompt = prompts[action],
    kind = "worktree",
    format_item = M.formatter(items),
  }, function(wt)
    if wt then
      if action == "remove" then
        M.remove(wt, vim.tbl_extend("keep", opts or {}, { confirm = true }))
      else
        M[action](wt)
      end
    end
  end)
end

M.actions = { "cleanup", "diff", "remove", "switch", "tab" }

--- Completion for :Worktree: actions first, then branches and directory names.
---@param arglead string
---@param cmdline string
---@param cursorpos integer
---@return string[]
function M.complete(arglead, cmdline, cursorpos)
  local before = vim.split(vim.trim(cmdline:sub(1, cursorpos - #arglead)), "%s+")
  local candidates = {}
  local action = before[2]
  if #before == 1 then
    vim.list_extend(candidates, M.actions)
  elseif not (#before == 2 and vim.tbl_contains(M.actions, action)) then
    return {}
  end
  local ctx = context()
  if #before == 2 and action == "cleanup" then
    if ctx then
      vim.list_extend(candidates, git.branches(ctx.cwd))
    end
  else
    for _, wt in ipairs(ctx and ctx.list or {}) do
      if not wt.bare and not (action == "remove" and wt.main) then
        if wt.branch then
          table.insert(candidates, wt.branch)
        end
        table.insert(candidates, vim.fs.basename(wt.path))
      end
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
