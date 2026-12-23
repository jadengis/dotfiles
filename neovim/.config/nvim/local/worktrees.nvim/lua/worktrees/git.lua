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
---@field merged? "merged"|"squashed" Merge status against the base branch (set by merged()/cleanup())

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

---@param ref string
---@param cwd string
---@return boolean
local function has_commit(ref, cwd)
  return M.run({ "rev-parse", "--verify", "--quiet", ref .. "^{commit}" }, cwd) ~= nil
end

--- Resolve the base branch/ref(s) to check merges against.
--- When `base` is given, only that ref is checked. Otherwise auto-detects the
--- default branch (origin/HEAD, main, master, main worktree's branch, or HEAD)
--- and checks both the local branch and its origin tracking ref when present.
---@param base? string
---@param list worktrees.Worktree[]
---@param cwd string
---@return { name: string, refs: string[] }? resolved, string? err
function M.resolve_base(base, list, cwd)
  if base and base ~= "" then
    if not has_commit(base, cwd) then
      return nil, ("Base ref %q does not exist"):format(base)
    end
    return { name = base, refs = { base } }
  end

  local function pair(name)
    local refs = {}
    if has_commit("refs/heads/" .. name, cwd) then
      table.insert(refs, name)
    end
    if has_commit("refs/remotes/origin/" .. name, cwd) then
      table.insert(refs, "origin/" .. name)
    end
    if #refs > 0 then
      return { name = refs[1], refs = refs }
    end
  end

  local origin_head = M.run({ "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD" }, cwd)
  if origin_head then
    local remote = vim.trim(origin_head)
    local local_name = (remote:gsub("^origin/", ""))
    local resolved = pair(local_name)
    if resolved then
      return resolved
    end
    if has_commit(remote, cwd) then
      return { name = remote, refs = { remote } }
    end
  end

  for _, name in ipairs { "main", "master" } do
    local resolved = pair(name)
    if resolved then
      return resolved
    end
  end

  for _, wt in ipairs(list) do
    if wt.main and not wt.bare and wt.branch then
      local resolved = pair(wt.branch)
      if resolved then
        return resolved
      end
    end
  end

  if has_commit("HEAD", cwd) then
    return { name = "HEAD", refs = { "HEAD" } }
  end
  return nil, "Could not determine base branch"
end

--- Check whether `head` is already merged into any ref in `bases`.
--- Detects regular/fast-forward merges (`merge-base --is-ancestor`), rebased
--- commits (`git cherry`), and squash merges (`commit-tree` + `git cherry`).
---@param head? string
---@param bases string[]
---@param cwd string
---@return "merged"|"squashed"|nil
function M.merge_status(head, bases, cwd)
  if not head or head == "" then
    return nil
  end
  for _, base in ipairs(bases) do
    if M.run({ "merge-base", "--is-ancestor", head, base }, cwd) ~= nil then
      return "merged"
    end
  end
  for _, base in ipairs(bases) do
    local cherry = M.run({ "cherry", base, head }, cwd)
    if cherry and cherry ~= "" then
      local all_applied, any = true, false
      for line in cherry:gmatch "[^\n]+" do
        any = true
        if not vim.startswith(line, "- ") then
          all_applied = false
          break
        end
      end
      if any and all_applied then
        return "merged"
      end
    end
    local mb = M.run({ "merge-base", base, head }, cwd)
    mb = mb and vim.trim(mb)
    if mb and mb ~= "" then
      local tree = M.run({ "rev-parse", "--verify", "--quiet", head .. "^{tree}" }, cwd)
      tree = tree and vim.trim(tree)
      if tree and tree ~= "" then
        local tmp = M.run({
          "-c",
          "user.name=worktrees",
          "-c",
          "user.email=worktrees@localhost",
          "-c",
          "commit.gpgsign=false",
          "commit-tree",
          tree,
          "-p",
          mb,
          "-m",
          "_",
        }, cwd)
        tmp = tmp and vim.trim(tmp)
        if tmp and tmp ~= "" then
          local sq = M.run({ "cherry", base, tmp }, cwd)
          if sq and vim.startswith(sq, "- ") then
            return "squashed"
          end
        end
      end
    end
  end
  return nil
end

--- Whether a worktree has modified, staged or untracked files.
--- Fails safe (returns true) if `git status` errors.
---@param path string
---@return boolean
function M.is_dirty(path)
  local out = M.run({ "status", "--porcelain" }, path)
  if out == nil then
    return true
  end
  return vim.trim(out) ~= ""
end

--- Remove a worktree directory and its admin entry.
---@param path string
---@param force? boolean
---@param locked? boolean
---@param cwd string
---@return boolean ok, string? err
function M.remove(path, force, locked, cwd)
  local args = { "worktree", "remove" }
  if force then
    table.insert(args, "--force")
    if locked then
      table.insert(args, "--force")
    end
  end
  table.insert(args, "--")
  table.insert(args, path)
  local out, err = M.run(args, cwd)
  return out ~= nil, err
end

--- Prune stale worktree admin entries whose directories no longer exist.
---@param cwd string
---@return boolean ok, string? err
function M.prune(cwd)
  local out, err = M.run({ "worktree", "prune" }, cwd)
  return out ~= nil, err
end

--- Delete a local branch.
---@param branch string
---@param force? boolean Use -D instead of -d
---@param cwd string
---@return boolean ok, string? err
function M.delete_branch(branch, force, cwd)
  local out, err = M.run({ "branch", force and "-D" or "-d", "--", branch }, cwd)
  return out ~= nil, err
end

--- All local branch names.
---@param cwd string
---@return string[]
function M.branches(cwd)
  local out = M.run({ "for-each-ref", "--format=%(refname:short)", "refs/heads" }, cwd)
  if not out or out == "" then
    return {}
  end
  return vim.tbl_filter(function(b)
    return b ~= ""
  end, vim.split(out, "\n", { plain = true }))
end

return M
