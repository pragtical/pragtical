-- mod-version:3
local core = require "core"
local config = require "core.config"
local common = require "core.common"
local command = require "core.command"
local keymap = require "core.keymap"
local style = require "core.style"
local StatusView = require "core.statusview"
local DocView = require "core.docview"

---Configuration options for `findfile` plugin.
---@class config.plugins.findfile
---Show the latest visited files.
---@field show_recent boolean
config.plugins.findfile = common.merge({
  show_recent = true,
  -- The config specification used by gui generators
  config_spec = {
    name = "Find File",
    {
      label = "Show Recent Files",
      description = "Show the latest visited files.",
      path = "show_recent",
      type = "toggle",
      default = true
    }
  }
}, config.plugins.findfile)

local project_files = {}
local matching_files = 0
local line_number = nil
local project_total_files = 0
local multiple_projects = false
local loading_text = ""
local coroutine_running = false
local active_find_file_label = "Open File From Project"
local saved_state, saved_projects, saved_label

local function collect_file_lists()
  -- A cycle already in progress may have marked the results before closing.
  -- Finish it and run a fresh cycle in small steps, even if the editor is idle.
  for _ = 1, 2 do
    while not collectgarbage("step", 256) do coroutine.yield() end
  end
end

local function release_files()
  -- A prompt reopened during indexing can still use the running scan.
  if coroutine_running then return end
  project_files = {}
  core.add_thread(collect_file_lists, collect_file_lists)
end

local function update_suggestions()
  if
    core.active_view == core.command_view
    and
    core.command_view.label == active_find_file_label .. ": "
  then
    -- Indexing can reorder results without changing the user's query.
    local snapshot = core.command_view:save_state()
    local saved = core.command_view.state and core.command_view.state.restore_state
    if saved and not snapshot.suggestion_id and snapshot.query == saved.query then
      snapshot = saved
    end
    core.command_view:restore_state(snapshot)
  elseif not coroutine_running then
    release_files()
  end
end

local function update_loading_text(init)
  if init then
    loading_text = "[-]"
    return
  elseif type(init) == "boolean" then
    loading_text = "Matches:"
    return
  end

  if loading_text == "[-]" then
    loading_text = "[\\]"
  elseif loading_text == "[\\]" then
    loading_text = "[|]"
  elseif loading_text == "[|]" then
    loading_text = "[/]"
  elseif loading_text == "[/]" then
    loading_text = "[-]"
  end

  core.redraw = true
end

local function index_files(fresh)
  project_files = {}
  project_total_files = 0
  coroutine_running = true
  update_loading_text(true)
  core.add_thread(function()
    local last_time = system.get_time()
    local function progress()
      local now = system.get_time()
      if now - last_time >= 0.2 then
        last_time = now
        update_loading_text()
      end
    end

    local ok, err = pcall(function()
      local projects = { table.unpack(core.projects) }
      for _, project in ipairs(projects) do
        local prefix = multiple_projects and project.name .. PATHSEP
        for batch in project:files {
          fresh = fresh, path_batches = true, on_progress = progress
        } do
          for _, file in ipairs(batch) do
            project_files[#project_files + 1] = prefix and prefix .. file or file
          end
          local first = project_total_files == 0
          project_total_files = #project_files
          if first then update_suggestions() end
        end
      end
    end)
    if not ok then
      project_files = {}
      project_total_files = 0
      core.error("Could not index project files: %s", err)
    end
    coroutine_running = false
    update_loading_text(false)
    update_suggestions()
    core.redraw = true
  end)
end

local function is_file(file_path)
  local file_info = system.get_file_info(file_path)
  if file_info and file_info.type == "file" then
    return true
  end
  return false
end

local function file_in_project(project, path)
  local filename = project:absolute_path(
    common.home_expand(path)
  )
  if is_file(filename) then
    return filename
  end
end

local function open_file_in_project(project, path, line)
  local filename = file_in_project(project, path)
  if filename then
    local line_num = line or 1
    local view = core.open_file(filename)

    if view:is(DocView) then
      local doc = view.doc
      local line = math.min(line_num, math.max(1, #doc.lines))
      doc:set_selection(line_num, 1, line_num, 1)
      view:scroll_to_line(line_num, true, true)
    end
  end
end

local function get_visited_files()
  local files = {}
  for _, file in ipairs(core.visited_files) do
    if is_file(file) then
      local project = core.find_project(file)
      local entry_name
      if project then
        entry_name = common.relative_path(project.path, file)
        if multiple_projects then
          entry_name = project.name .. PATHSEP .. entry_name
        end
      else
        entry_name = common.home_encode(file)
      end
      table.insert(files, {text = entry_name, info = "recent file"})
    end
  end
  return files
end

local function parse_line_number(text)
  local path, line = text:match("^(.-):(%d*)$")
  if path then
    return path, tonumber(line)
  end
  return text, nil
end

local function filter_files(files, text, cache)
  if cache.files ~= files then
    cache.files, cache.items = files, {}
    cache.count = nil
  end
  if cache.count == #files and cache.text == text then
    return cache.results
  end

  -- The index only grows by appending. Reuse its positions instead of
  -- building a second lookup table keyed by every path in the project.
  local candidates
  if cache.count == #files and cache.text and text:sub(1, #cache.text) == cache.text then
    candidates = cache.matches
  end
  local results, matches, scores, buckets = {}, {}, {}, {}
  local needle = PLATFORM == "Windows" and text:gsub("/", PATHSEP) or text
  for i = 1, candidates and #candidates or #files do
    local index = candidates and candidates[i] or i
    local file = files[index]
    local score = text == "" and 0 or system.fuzzy_match(file, needle, true)
    if score then
      local item = cache.items[index]
      if not item then
        item = {text = file}
        cache.items[index] = item
      end
      if text ~= "" then
        matches[#matches + 1] = index
        local bucket = buckets[score]
        if not bucket then
          bucket = {}
          buckets[score] = bucket
          scores[#scores + 1] = score
        end
        bucket[#bucket + 1] = item
      end
    end
  end
  -- Native fuzzy scores are integers; sort score groups, not every file.
  table.sort(scores)
  for i = #scores, 1, -1 do
    for _, item in ipairs(buckets[scores[i]]) do
      results[#results + 1] = item
    end
  end
  cache.count, cache.text = #files, text
  cache.matches = text ~= "" and matches or nil
  cache.results = text == "" and cache.items or results
  return cache.results
end

local function submit_project_file(text, selection_callback, selected_line)
  local parsed_line
  text, parsed_line = parse_line_number(text)
  selected_line = parsed_line or selected_line
  if multiple_projects then
    local project_name, file_path = text:match(
      "^([^"..PATHSEP.."]+)"..PATHSEP.."(.*)"
    )
    if project_name then
      for _, project in ipairs(core.projects) do
        if project_name == common.basename(project.path) then
          if selection_callback then
            local filename = file_in_project(project, file_path)
            if filename then selection_callback(filename, selected_line) end
            return
          end
          return open_file_in_project(project, file_path, selected_line)
        end
      end
    end
  end

  local project = core.projects[1]
  if selection_callback then
    local filename = file_in_project(project, text)
    if filename then selection_callback(filename, selected_line) end
    return
  end
  open_file_in_project(project, text, selected_line)
end

command.add(nil, {
  ["core:find-file"] = function(label, selection_callback)
    if core.command_view:is_open() then return end
    if not coroutine_running then
      multiple_projects = #core.projects > 1
    end

    -- Keep prompt state separate for different project sets and link policies.
    local current_projects = config.follow_symlinks and "links\0" or ""
    for _, project in ipairs(core.projects) do
      current_projects = current_projects .. project.path .. "\0"
    end

    if not coroutine_running then index_files() end

    local filter_cache = {}
    local function close_prompt()
      -- LuaJIT traces can keep the suggestion callback alive after closing.
      filter_cache = nil
      release_files()
    end

    active_find_file_label = label or "Open File From Project"
    if saved_projects ~= current_projects or saved_label ~= active_find_file_label then
      saved_state = nil
    end
    saved_projects, saved_label = current_projects, active_find_file_label
    core.command_view:enter(active_find_file_label, {
      restore_state = not selection_callback and saved_state or nil,
      on_save_state = not selection_callback and function(snapshot, submitted)
        saved_state = not submitted and snapshot or nil
      end or nil,
      get_suggestion_id = function(item) return item.text end,
      cancel = close_prompt,
      submit = function(text, suggestion)
        close_prompt()
        if not suggestion then
          if text == "" then return end
          return submit_project_file(text, selection_callback)
        end
        submit_project_file(suggestion.text, selection_callback, line_number)
      end,
      suggest = function(text)
        -- Remove line number from path and store for later use (e.g., "filename.lua:42" becomes "filename.lua")
        text, line_number = parse_line_number(text)

        local results = filter_files(project_files, text, filter_cache)
        if config.plugins.findfile.show_recent and text == "" then
          local recents = get_visited_files()
          if #recents > 0 then
            table.insert(recents, table.remove(recents, 1))
            for _, item in ipairs(results) do recents[#recents + 1] = item end
            results = recents
          end
        end
        matching_files = #results
        return results
      end
    })
  end
})

command.add(
  function()
    if not coroutine_running and config.project_files_cache then
      for _, project in ipairs(core.projects) do
        if project.file_cache then return true end
      end
    end
    return false
  end, {
  ["core:find-file-clear-cache"] = function()
    if core.command_view:is_open() and core.command_view.label == active_find_file_label .. ": " then
      index_files(true)
    else
      for _, project in ipairs(core.projects) do project:clear_file_cache() end
      project_files = {}
    end
    core.collect_garbage = true
  end
})

keymap.add({
  [PLATFORM == "Mac OS X" and "cmd+p" or "ctrl+p"] = "core:find-file"
})

core.menu_view:register({ "search" }, {
  { id = "findfile", text = "Find File…", command = "core:find-file" }
}, "findfile")


core.status_view:add_item({
  predicate = function()
    return core.active_view == core.command_view
      and core.command_view.label == active_find_file_label .. ": "
  end,
  name = "command:find-file-matches",
  alignment = StatusView.Item.LEFT,
  get_item = function()
    return {
      style.text, style.font, loading_text
        .. " "
        .. tostring(matching_files)
        .. "/"
        .. tostring(project_total_files)
    }
  end,
  position = 1
})

core.status_view:add_item({
  predicate = function()
    return core.active_view == core.command_view
      and core.command_view.label == active_find_file_label .. ": "
      and not coroutine_running
      and config.project_files_cache
      and #project_files > 0
  end,
  name = "command:find-file-clear-cache",
  alignment = StatusView.Item.LEFT,
  get_item = function()
    return {
      style.text, style.font, "Refresh Files List"
    }
  end,
  position = 2,
  separator = StatusView.separator2,
  command = function()
    command.perform "core:find-file-clear-cache"
  end
})
