local core = require "core"
local common = require "core.common"
local config = require "core.config"
local Object = require "core.object"

---@class core.project.fileinfo : system.fileinfo
---@field filename string Project-relative for get_file_info, absolute for files.

---@class core.project.fileoptions
---@field fresh? boolean Rescan the project and replace the cache on completion.
---@field path_batches? boolean Yield read-only batches of relative paths instead of file info.
---@field on_progress? fun():boolean?

---Core projects class.
---@class core.project : core.object
---@overload fun(path:string):core.project
---@field path string
---@field name string
---@field compiled core.ignore_file_rule[]
---@field file_scan_id? integer
---@field file_cache? { files: string[], time: number, key: string }
local Project = Object:extend()


---Capture the editor's scan settings for use in a worker's Lua state.
local function scan_options()
  local rules = core.get_ignore_file_rules()
  return {
    -- thread.create cannot copy empty tables between Lua states.
    ignore_rules = #rules > 0 and rules or nil,
    file_size_limit = config.file_size_limit,
    follow_symlinks = config.follow_symlinks
  }
end

---@param path string
function Project:new(path)
  self.path = path
  self.name = common.basename(path)
  self:compile_ignore_files()
end


---Inspect config.ignore_files patterns and prepare ready to use entries.
function Project:compile_ignore_files()
  self.compiled = core.get_ignore_file_rules()
  self:clear_file_cache()
end


local function cache_key(options)
  local key = { tostring(options.follow_symlinks), options.file_size_limit }
  for _, rule in ipairs(options.ignore_rules or {}) do key[#key + 1] = rule.pattern end
  return table.concat(key, "\0")
end

function Project:clear_file_cache()
  self.file_cache = nil
  self.file_scan_id = nil
end


---The method works like system.absolute_path except it doesn't fail if the
---file does not exist. We consider that the current dir is core.project_dir
---so relative filename are considered to be in core.project_dir.
---
---Please note that .. or . in the filename are not taken into account.
---This function should get only filenames normalized using
---common.normalize_path function.
---@param filename string
---@return string|nil
function Project:absolute_path(filename)
  if common.is_absolute_path(filename) then
    return common.normalize_path(filename)
  elseif not self or not self.path then
    local cwd = system.absolute_path(".")
    return cwd .. PATHSEP .. common.normalize_path(filename)
  else
    return self.path .. PATHSEP .. filename
  end
end


---Same as common.normalize_path() with the addition of making the filename
---relative when it belongs to the project.
---@param filename string|nil
---@return string|nil
function Project:normalize_path(filename)
  filename = common.normalize_path(filename)
  if common.path_belongs_to(filename or "", self.path) then
    filename = common.relative_path(self.path, filename or "")
  end
  return filename
end


---Checks if the given path belongs to the project.
---@param path string
---@return boolean
function Project:path_belongs_to(path)
  if not common.is_absolute_path(path) then
    path = common.normalize_path(self.path .. PATHSEP .. path)
    if not path or not system.get_file_info(path) then
      return false
    end
    return true
  end
  if common.path_belongs_to(path, self.path) then
    return true
  end
  return false
end


---Return the file info used by the project tree, including its relative path.
---@param path string
---@return core.project.fileinfo|false
function Project:get_file_info(path)
  return common.filter_project_file(system.get_file_info(path),
    common.relative_path(self.path, path), nil, self.compiled, config.file_size_limit)
end


-- Native workers have their own Lua state. Only the scan settings and the
-- root path cross that boundary. The project and its cache stay in the editor.
local function scan_files(name, root, options, paths_only, group_size)
  local output = thread.get_channel(name)
  local control = thread.get_channel(name .. "-control")
  local ok, err = pcall(function()
    local common = require "core.common"
    local directories = {""}
    local followed = options.follow_symlinks and {}
    local batch, sent, count = {}, 0, 0
    local function flush()
      if control:first() == "stop" then return false end
      if #batch > 0 then
        assert(output:push(batch))
        batch = {}
        sent = sent + 1
        -- Bound memory when a consumer does expensive work between files.
        if sent % group_size == 0 then
          local message = control:wait()
          control:pop()
          if message == "stop" then return false end
        end
      end
      return true
    end

    for index, directory in ipairs(directories) do
      -- Release visited paths without shifting the queue or creating holes.
      directories[index] = false
      local dir = directory == "" and root or root .. PATHSEP .. directory
      local prefix = directory == "" and "" or directory .. PATHSEP
      for _, filename in ipairs(system.list_dir(dir) or {}) do
        count = count + 1
        if count % 1024 == 0 and not flush() then return end
        local path = dir .. PATHSEP .. filename
        local relative = prefix .. filename
        local info = common.filter_project_file(system.get_file_info(path),
          relative, filename, options.ignore_rules, options.file_size_limit)
        if info then
          if info.type == "file" then
            batch[#batch + 1] = paths_only and relative or info
          elseif info.type == "dir"
            and (not info.symlink or common.follow_symlink(path, followed))
          then
            directories[#directories + 1] = relative
          end
        end
      end
      -- Deliver root files immediately and check cancellation in sparse trees.
      if (index == 1 and #batch > 0 or index % 64 == 0) and not flush() then return end
    end
    flush()
  end)
  -- A closed channel must propagate session shutdown outside the pcall.
  output:push(ok and "finished" or { error = tostring(err) })
end


local FileScan = Object:extend()
local scan_id = 0
local group_size = 8

function FileScan:new(root, options, paths_only)
  scan_id = scan_id + 1
  local name = "project-files-" .. scan_id
  self.output = thread.get_channel(name)
  self.control = thread.get_channel(name .. "-control")
  assert(thread.create(name, scan_files, name, root, options, paths_only, group_size))
  self.id = scan_id
  self.received = 0
end

-- An iterator can be abandoned by breaking out of a generic for loop.
function FileScan:__gc()
  if self.control then pcall(self.control.push, self.control, "stop") end
end

function FileScan:next_batch(on_progress)
  while self.control do
    if on_progress and on_progress() == false then
      self.control:push("stop")
      self.control = nil
      return
    end
    local batch = self.output:first()
    if not batch and not coroutine.isyieldable() then batch = self.output:wait() end
    if batch then
      self.output:pop()
      if batch == "finished" or batch.error then
        self.control = nil
        if batch.error then error(batch.error, 0) end
        return nil, true
      end
      self.received = self.received + 1
      -- Let the producer continue once half of each group has been read.
      if self.received % group_size == group_size / 2 then
        self.control:push("continue")
      end
      return batch
    end
    coroutine.yield()
  end
end


local function cached_files(project, files, options, limit)
  if options.path_batches then
    return function()
      local batch = files
      files = nil
      if batch and #batch > 0 and (not options.on_progress or options.on_progress() ~= false) then
        return batch
      end
    end
  end

  -- Only names are cached. Recheck metadata for callers that need it.
  local index, deadline = 0, system.get_time() + 0.002
  return function()
    while index < #files do
      if index % 256 == 0 then
        if options.on_progress and options.on_progress() == false then return end
        if coroutine.isyieldable() and system.get_time() >= deadline then
          coroutine.yield()
          deadline = system.get_time() + 0.002
        end
      end
      index = index + 1
      local relative = files[index]
      local path = project.path .. PATHSEP .. relative
      local info = system.get_file_info(path)
      if info and info.type == "file" and info.size <= limit then
        info.filename = path
        return project, info, relative
      end
    end
  end
end


---Scan files on a worker, yielding to the editor while waiting in a coroutine.
---By default the iterator returns the project, current file info (absolute
---filename), and relative path. Set path_batches to iterate arrays of relative
---paths without transferring metadata. Return false from on_progress to stop.
---@overload fun(self:core.project, options:{path_batches:true, fresh?:boolean, on_progress?:fun():boolean?}):fun():string[]
---@param options? core.project.fileoptions
---@return fun():core.project,core.project.fileinfo,string
function Project:files(options)
  options = options or {}
  local scan = scan_options()
  local key = config.project_files_cache and cache_key(scan)
  local cache = self.file_cache
  if cache and (cache.key ~= key
      or system.get_time() - cache.time >= config.project_files_cache_expiration * 60) then
    self.file_cache, cache = nil, nil
  end

  if cache and not options.fresh then
    return cached_files(self, cache.files, options, scan.file_size_limit * 1e6)
  end

  local worker = FileScan(self.path, scan, options.path_batches or false)
  local paths = key and {}
  -- A newer scan or an explicit clear supersedes this one.
  self.file_scan_id = worker.id
  local function next_batch()
    local batch, complete = worker:next_batch(options.on_progress)
    if paths and batch then
      for _, item in ipairs(batch) do
        paths[#paths + 1] = options.path_batches and item or item.filename
      end
    elseif paths and complete and self.file_scan_id == worker.id and config.project_files_cache then
      self.file_cache = { files = paths, time = system.get_time(), key = key }
    end
    return batch
  end

  if options.path_batches then return next_batch end
  local batch, index = {}, 0
  return function()
    if not batch then return end
    if index == #batch then
      batch, index = next_batch(), 0
      if not batch then return end
    end
    index = index + 1
    local info = batch[index]
    local relative = info.filename
    info.filename = self.path .. PATHSEP .. relative
    return self, info, relative
  end
end


return Project
