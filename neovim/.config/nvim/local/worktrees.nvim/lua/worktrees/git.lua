-- Git plumbing for worktrees.nvim: listing worktrees and mapping paths to them.
local M = {}

---@class worktrees.Worktree
---@field path string Absolute path (resolved through symlinks unless prunable)
---@field head? string Commit the worktree has checked out
---@field ref? string Full branch ref, e.g. refs/heads/main
---@field branch? string Branch name without refs/heads/
---@field detached boolean
---@field bare boolean
---@field locked? string|true Lock reason, or true when locked without one
---@field prunable? string|true Prune reason; the directory is gone
---@field main boolean The repository's main worktree (always listed first)
---@field current? boolean Contains the current working directory
---@field tag? string Label from the `tags` option (e.g. "claude")
---@field age? string Relative date of the HEAD commit, e.g. "2 hours ago"

--- Run git and return its stdout, or nil and the error message.
---@param args string[]
---@param cwd? string
---@return string? stdout, string? err
function M.run(args, cwd)
  local ok, res = pcall(function()
    return vim.system(vim.list_extend({ "git" }, args), { cwd = cwd, text = true }):wait()
  end)
  if not ok then
    return nil, tostring(res)
  end
  if res.code ~= 0 then
    return nil, vim.trim(res.stderr or "")
  end
  return res.stdout or ""
end

--- Resolve symlinks (e.g. /var -> /private/var on macOS) so paths compare equal.
---@param path string
---@return string
function M.realpath(path)
  return vim.uv.fs_realpath(path) or vim.fs.normalize(path)
end

--- Parse `git worktree list --porcelain -z`: NUL-terminated attributes, with an
--- empty attribute between worktrees.
---@param out string
---@return worktrees.Worktree[]
function M.parse(out)
  local list, cur = {}, nil
  local function finish()
    if cur then
      cur.main = #list == 0
      table.insert(list, cur)
      cur = nil
    end
  end
  for _, field in ipairs(vim.split(out, "\0", { plain = true })) do
    if field == "" then
      finish()
    else
      local key, value = field:match "^(%S+) ?(.*)$"
      if key == "worktree" then
        finish()
        cur = { path = value, detached = false, bare = false, main = false }
      elseif cur then
        if key == "HEAD" then
          cur.head = value
        elseif key == "branch" then
          cur.ref = value
          cur.branch = (value:gsub("^refs/heads/", ""))
        elseif key == "detached" then
          cur.detached = true
        elseif key == "bare" then
          cur.bare = true
        elseif key == "locked" then
          cur.locked = value ~= "" and value or true
        elseif key == "prunable" then
          cur.prunable = value ~= "" and value or true
        end
      end
    end
  end
  finish()
  return list
end

--- All worktrees of the repository that contains `cwd`.
---@param cwd string
---@return worktrees.Worktree[]? list, string? err
function M.list(cwd)
  local out, err = M.run({ "worktree", "list", "--porcelain", "-z" }, cwd)
  if not out then
    return nil, err
  end
  local list = M.parse(out)
  for _, wt in ipairs(list) do
    if not wt.prunable then
      wt.path = M.realpath(wt.path)
    end
  end
  return list
end

--- Fill in `age` (relative commit date) for each worktree, in one git call.
---@param list worktrees.Worktree[]
---@param cwd string
function M.add_ages(list, cwd)
  local heads = {}
  for _, wt in ipairs(list) do
    if wt.head then
      table.insert(heads, wt.head)
    end
  end
  if #heads == 0 then
    return
  end
  local args = { "log", "--no-walk=unsorted", "--ignore-missing", "--format=%H %cr" }
  local out = M.run(vim.list_extend(args, heads), cwd)
  if not out then
    return
  end
  local ages = {}
  for line in out:gmatch "[^\n]+" do
    local sha, age = line:match "^(%x+) (.+)$"
    if sha then
      ages[sha] = age
    end
  end
  for _, wt in ipairs(list) do
    wt.age = wt.head and ages[wt.head] or nil
  end
end

--- Path of `path` relative to `root`, or nil when it is outside `root`.
---@param root string
---@param path string
---@return string?
function M.relpath(root, path)
  if path == root then
    return ""
  end
  if vim.startswith(path, root .. "/") then
    return path:sub(#root + 2)
  end
end

--- The worktree that contains `path`. Worktrees can be nested (e.g. Claude
--- Code's .claude/worktrees/ inside the main checkout), so the deepest wins.
---@param path string Resolved absolute path
---@param list worktrees.Worktree[]
---@return worktrees.Worktree?
function M.owner(path, list)
  local best
  for _, wt in ipairs(list) do
    if not wt.bare and not wt.prunable and M.relpath(wt.path, path) then
      if not best or #wt.path > #best.path then
        best = wt
      end
    end
  end
  return best
end

return M
