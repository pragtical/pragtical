local common = require "core.common"

---Configuration options.
---@class core.config
local config = {}

---Saved renderer preference managed by Settings through USERDIR/renderer.
---Requires closing and reopening Pragtical; assigning this field alone does not
---switch backends. "default" uses the compiled-in default backend.
---@type "default" | "surface" | "sdlgpu" | "sdlrenderer"
config.renderer = "default"

---Visibility of the responsive application menu bar.
---
---Defaults to true.
---@type boolean
config.show_menubar = true

---Keep the maximum FPS locked to current display refresh rate.
---
---Defaults to true.
---@type boolean
config.auto_fps = true

---The maximum frame rate of Pragtical.
---Note that setting this value to the screen's refresh rate
---does not necessarily eliminates screen tearing.
---
---Defaults to current display refresh rate or 60.
---@type number
config.fps = 60

---Draw the current FPS, the average frame time, and the maximum time that
---coroutines have to run per frame without affecting the rendering process
---plus the total amount of running coroutines. If set to 'uncapped' the system
---will draw at the maximum speed per second for benchmarking purposes.
---
---Defaults to false.
---@type boolean | "uncapped"
config.draw_stats = false

---The type of background drawn behind the images.
---
---Defaults to "grid".
---@type "grid" | "solid" | "none"
config.images_background_mode = "grid"

---@alias config.markdownpreviewmode
---| "right"
---| "newtab"
---| "bottom"
---| "top"
---| "left"

---How markdown previews opened by `markdown-view:preview` should be placed
---relative to the current document.
---
---Defaults to "right".
---@type config.markdownpreviewmode
config.markdown_preview_mode = "right"

---The color used for the background of transparent images when the
---background mode is set to solid.
---
---Defaults to "#ffffff".
---@type renderer.color
config.images_background_color = { common.color "#ffffff" }

---Defaults for new audio player tabs. Directory scans do not start playback.
---@type table
config.audio_player = {
  ---Show the waveform and level meters.
  ---@type boolean
  visualization = false,
  ---Repeat the playlist after the last track.
  ---@type boolean
  repeat_all = false,
  ---Play tracks in random order.
  ---@type boolean
  shuffle = false,
  ---Music directory to scan when opening an empty player.
  ---@type string
  directory = ""
}

---Maximum number of log items that will be stored.
---When the number of log items exceed this value, old items will be discarded.
---
---Defaults to 800.
---@type number
config.max_log_items = 800

---Temporarily replace status bar items with the latest notification.
---
---Defaults to false.
---@type boolean
config.inline_messages = false

---The timeout, in seconds, before a status notification disappears.
---
---Defaults to 5.
---@type number
config.message_timeout = 5

---The number of pixels scrolled per-step.
---
---Defaults to 70 * SCALE.
---@type number
config.mouse_wheel_scroll = 70 * SCALE

---Enables/disables transitions when scrolling with the scrollbar.
---When enabled, the scrollbar will have inertia and slowly move towards the cursor.
---Otherwise, the scrollbar will immediately follow the cursor.
---
---Defaults to false.
---@type boolean
config.animate_drag_scroll = false

---Enables/disables scrolling past the end of a document.
---
---Defaults to true.
---@type boolean
config.scroll_past_end = true

---@alias config.scrollbartype
---| "expanded" # A thicker scrollbar is shown at all times.
---| "contracted" # A thinner scrollbar is shown at all times.
---| false # The scrollbar expands when the cursor hovers over it.

---Controls whether the DocView scrollbar is always shown or hidden.
---This option does not affect other View's scrollbars.
---
---Defaults to false.
---@type config.scrollbartype
config.force_scrollbar_status = false

---The file size limit, in megabytes.
---Files larger than this size will not be shown in the file picker.
---
---Defaults to 10.
---@type number
config.file_size_limit = 10

---Reuse completed project scans for faster file lookups.
---Project Search and Replace request a fresh list and update the cache.
---@type boolean
config.project_files_cache = false

---Minutes before a cached project file list expires.
---@type number
config.project_files_cache_expiration = 60

---Follow directory symlinks when indexing and searching project files.
---Links to individual files and explicitly opened folders are unaffected.
---
---Defaults to false.
---@type boolean
config.follow_symlinks = false

---A list of files and directories to ignore.
---Each element is a Lua pattern, where patterns ending with a forward slash
---are recognized as directories while patterns ending with an anchor ("$") are
---recognized as files.
---@type string[]
config.ignore_files = {
  -- folders
  "^%.svn/",        "^%.git/",   "^%.hg/",        "^CVS/", "^%.Trash/", "^%.Trash%-.*/",
  "^node_modules/", "^%.cache/", "^__pycache__/",
  -- files
  "%.pyc$",         "%.pyo$",       "%.exe$",        "%.dll$",   "%.obj$", "%.o$",
  "%.a$",           "%.lib$",       "%.so$",         "%.dylib$", "%.ncb$", "%.sdf$",
  "%.suo$",         "%.pdb$",       "%.idb$",        "%.class$", "%.psd$", "%.db$",
  "^desktop%.ini$", "^%.DS_Store$", "^%.directory$",
}

---Lua pattern used to find symbols when advanced syntax highlighting
---is not available.
---This pattern is also used for navigation, e.g. move to next word.
---
---The default pattern matches all letters, followed by any number
---of letters and digits.
---@type string
config.symbol_pattern = "[%a_][%w_]*"

---Enable the native tokenizer when available.
---
---Defaults to true.
---@type boolean
config.native_tokenizer = true

---A list of characters that delimits a word.
---
---The default is ``" \t\n/\\()\"':,.;<>~!@#$%^&*|+=[]{}`?-"``
---@type string
config.non_word_chars = " \t\n/\\()\"':,.;<>~!@#$%^&*|+=[]{}`?-"

---The timeout, in seconds, before several consecutive actions
---are merged as a single undo step.
---
---The default is 0.3 seconds.
---@type number
config.undo_merge_timeout = 0.3

---The maximum number of undo steps per-document.
---
---The default is 10000.
---@type number
config.max_undos = 10000

---The maximum number of tabs shown at a time.
---
---The default is 8.
---@type number
config.max_tabs = 8

---The maximum number of entries shown at a time in the command palette.
---
---The default is 10.
---@type integer
config.max_visible_commands = 10

---Placement of command prompts and the command palette.
---Changes apply the next time a prompt opens. Bottom and top reserve an input
---bar; center floats the input and suggestions without resizing editor panes.
---
---The default is "bottom".
---@type "bottom" | "top" | "center"
config.commandview_position = "bottom"

---The maximum amount of recent files to keep on history.
---
---The default is 5.
---@type integer
config.max_visited_files = 5

---Always hide tabs even if multiple documents are open.
---
---The default is false.
---@type boolean
config.hide_tabs = false

---Shows/hides the tab bar when there is only one tab open.
---
---The tab bar is always shown by default.
---@type boolean
config.always_show_tabs = true

---@alias config.highlightlinetype
---| true # Always highlight the current line.
---| false # Never highlight the current line.
---| "no_selection" # Highlight the current line if no text is selected.

---Highlights the current line.
---
---The default is "no_selection".
---@type config.highlightlinetype
config.highlight_current_line = "no_selection"

---Perform case insensitive next word selection.
---
---The default is false.
---@type boolean
config.select_add_next_no_case = false

---The spacing between each line of text.
---
---The default is 120% of the height of the text (1.2).
---@type number
config.line_height = 1.2

---Minimum number of lines to keep visible above and below the cursor
---when scrolling the document.
---
---The default is 1
---@type integer
config.scroll_context_lines = 1

---Show or hide the line numbers.
---
---The default is true
---@type boolean
config.show_line_numbers = true

---The extension assigned to new untitled documents for syntax detection and
---as the suggested filename when saving. A leading period is optional. An
---empty string disables the configured extension, but "current" mode can
---still inherit an extension from the active document.
---
---Defaults to an empty string.
---@type string
config.new_file_extension = ""

---@alias config.newfileextensionmode
---| "configured" # Always use `config.new_file_extension`.
---| "current" # Follow the active document, falling back to the configured extension.

---How the extension for new untitled documents is selected.
---
---Defaults to "configured".
---@type config.newfileextensionmode
config.new_file_extension_mode = "configured"

---The number of spaces each level of indentation represents.
---
---The default is 2.
---@type number
config.indent_size = 2

---The type of indentation.
---
---The default is "soft" (spaces).
---@type "soft" | "hard"
config.tab_type = "soft"

---Do not remove whitespaces when advancing to the next line.
---
---Defaults to false.
---@type boolean
config.keep_newline_whitespace = false

---Default line endings for new files.
---
---Defaults to `crlf` (`\r\n`) on Windows and `lf` (`\n`) on everything else.
---@type "crlf" | "lf"
config.line_endings = PLATFORM == "Windows" and "crlf" or "lf"

---Column limit used by line guides and optional soft wrapping.
---
---Defaults to 80.
---@type number
config.line_limit = 80

---Enables/disables all transitions.
---
---Defaults to true.
---@type boolean
config.transitions = true

---Enable/disable individual transitions.
---These values are overriden by `config.transitions`.
config.disabled_transitions = {
  ---Disables floating view slides.
  floating = false,
  ---Disables scrolling transitions.
  scroll = false,
  ---Disables transitions for CommandView's suggestions list.
  commandview = false,
  ---Disables transitions for showing/hiding the context menu.
  contextmenu = false,
  ---Disables transitions when clicking on log items in LogView.
  logview = false,
  ---Disables transitions for showing/hiding the menu bar.
  menubar = false,
  ---Disables transitions for showing/hiding the Nagbar.
  nagbar = false,
  ---Disables transitions when scrolling the tab bar.
  tabs = false,
  ---Disables transitions when a tab is being dragged.
  tab_drag = false,
  ---Disables transitions when a notification is shown.
  statusbar = false,
}

---@alias config.animationtype
---| "constant" # Time based constant velocity with acceleration support.
---| "lerp" # Linear Interpolation, starts fast ends slow.

---The type of algorithm employed on general transitions.
---
---Defaults to "constant".
---@type config.animationtype
config.animation_type = "constant"

---The type of algorithm employed on the code editor scroll transition.
---
---Defaults to "constant".
---@type config.animationtype
config.scroll_animation_type = "constant"

---The rate of all transitions.
---
---Defaults to 1.
---@type number
config.animation_rate = 1.0

---The caret's blinking period, in seconds.
---
---Defaults to 1.2.
---@type number
config.blink_period = 1.2

---Disables caret blinking.
---
---Defaults to false.
---@type boolean
config.disable_blink = false

---Draws whitespaces as dots.
---This option is deprecated.
---Please use the drawwhitespace plugin instead.
---@deprecated
config.draw_whitespace = false

---Disables system-drawn window borders.
---
---When set to true, Pragtical draws its own window decorations,
---which can be useful for certain setups.
---
---Defaults to true.
---@type boolean
config.borderless = true

---Draws an outline around restored borderless windows on all platforms.
---Hidden when maximized or fullscreen. Defaults to true.
---@type boolean
config.borderless_outline = true

---Borderless outline color while the application has keyboard focus.
---Leave unset to use the current theme's style.caret color.
---@type renderer.color?
config.outline_focused = nil

---Borderless outline color while the application is unfocused.
---Leave unset to use the current theme's style.dim color.
---@type renderer.color?
config.outline_unfocused = nil

---Overlay covering the built-in title bar while the application is unfocused.
---The fourth component sets opacity from 0 to 255; use 0 to disable it.
---@type renderer.color
config.borderless_unfocused_overlay = { 0, 0, 0, 64 }

---Shows/hides the close buttons on tabs.
---When hidden, users can close tabs via keyboard shortcuts or commands.
---
---Defaults to true.
---@type boolean
config.tab_close_button = true

---Maximum number of clicks recognized by Pragtical.
---
---Defaults to 3.
---@type number
config.max_clicks = 3

---Disables plugin version checking.
---Do not change this unless you know what you are doing.
---
---Defaults to false.
---@type boolean
config.skip_plugins_version = false

---Quiet logging of threads that are taking longer than the maximum time
---allowed on a per frame iteration basis. Enable only when troubleshooting
---performance issues, since enabling this may degrade performance.
---
---Defaults to false.
---@type boolean
config.log_slow_threads = false

---Increases the performance of the editor and its user.
---Do not change this unless you know what you are doing.
---
---Defaults to true.
---@type boolean | { font: renderer.font, icon: string } | nil
config.stonks = true

---Specifies the dirmonitor backend to be used or nil
---to use the first available one.
---
---Defaults to nil
config.dirmonitor_backend = nil

---Use the system file picker instead of the command palette
---when opening files.
---
---Defaults to false if no sandbox is detected.
---@type boolean
config.use_system_file_picker = system.get_sandbox() ~= "none"

---Controls how the caret column is displayed in the status bar.
---
---When set to `"char"`, the column is based on the number of characters
---from the start of the line (UTF-8 aware).
---When set to `"byte"`, the column is based on the raw byte offset.
---
---Defaults to `"char"`.
---@type "char" | "byte"
config.caret_column_mode = "char"

-- holds the plugins real config table
local plugins_config = {}

---A table containing configuration for all the plugins.
---
---This is a metatable that automaticaly creates a minimal
---configuration when a plugin is initially configured.
---Each plugins will then call `common.merge()` to get the finalized
---plugin config.
---Do not use raw operations on this table.
---@type table
config.plugins = {}

-- allows virtual access to the plugins config table
setmetatable(config.plugins, {
  __index = function(_, k)
    if not plugins_config[k] then
      plugins_config[k] = { enabled = true, config = {} }
    end
    if plugins_config[k].enabled ~= false then
      return plugins_config[k].config
    end
    return false
  end,
  __newindex = function(_, k, v)
    if not plugins_config[k] then
      plugins_config[k] = { enabled = nil, config = {} }
    end
    if v == false and package.loaded["plugins."..k] then
      local core = require "core"
      core.warn("[%s] is already enabled, restart the editor for the change to take effect", k)
      return
    elseif plugins_config[k].enabled == false and v ~= false then
      plugins_config[k].enabled = true
    end
    if v == false then
      plugins_config[k].enabled = false
    elseif type(v) == "table" then
      plugins_config[k].enabled = true
      plugins_config[k].config = common.merge(plugins_config[k].config, v)
    end
  end,
  __pairs = function()
    return coroutine.wrap(function()
      for name, status in pairs(plugins_config) do
        coroutine.yield(name, status.config)
      end
    end)
  end
})


return config
