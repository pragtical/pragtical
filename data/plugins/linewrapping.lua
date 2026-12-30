-- mod-version:3 --priority:10
local core = require "core"
local common = require "core.common"
local DocView = require "core.docview"
local Doc = require "core.doc"
local style = require "core.style"
local config = require "core.config"
local command = require "core.command"
local keymap = require "core.keymap"
local translate = require "core.doc.translate"

local RESIZE_REBUILD_DEBOUNCE_SECONDS = 0.15

local function get_font(default_font, type, indent_size)
  local font = style.syntax_fonts[type] or default_font
  if font ~= default_font then font:set_tab_size(indent_size) end
  return font
end

local function get_width(font, text, tab_offset)
  return font:get_width(text, { tab_offset = tab_offset })
end

---Configuration options for `linewrapping` plugin.
---@class config.plugins.linewrapping
---The type of wrapping to perform. Can be "letter" or "word".
---@field mode "letter" | "word"
---Limit automatic wrapping to config.line_limit columns, or the viewport if narrower.
---@field wrap_at_line_limit boolean
---Override the automatic pixel width with a number or a function of the DocView.
---@field width_override? number | fun(view:core.docview):number
---Whether or not to draw a guide
---@field guide boolean
---Whether or not we should indent ourselves like the first line of a wrapped block.
---@field indent boolean
---Whether or not to enable wrapping by default when opening files.
---@field enable_by_default boolean
---Requires tokenization
---@field require_tokenization boolean
config.plugins.linewrapping = common.merge({
  -- The type of wrapping to perform. Can be "letter" or "word".
  mode = "letter",
  -- Use the shared column limit unless the viewport is narrower.
  wrap_at_line_limit = true,
  -- Override the automatic pixel width. Can be a function of the DocView.
  width_override = nil,
  -- Whether or not to draw a guide
  guide = true,
  -- Whether or not we should indent ourselves like the first line of a wrapped block.
  indent = true,
  -- Whether or not to enable wrapping by default when opening files.
  enable_by_default = false,
  -- Requires tokenization
  require_tokenization = false,
  -- The config specification used by gui generators
  config_spec = {
    name = "Line Wrapping",
    {
      label = "Mode",
      description = "The type of wrapping to perform.",
      path = "mode",
      type = "selection",
      default = "letter",
      values = {
        {"Letters", "letter"},
        {"Words", "word"}
      }
    },
    {
      label = "Wrap at Line Limit",
      description = "Limit wrapping to the Line Limit configured under Core > Editor, or the viewport if narrower.",
      path = "wrap_at_line_limit",
      type = "toggle",
      default = true
    },
    {
      label = "Draw Wrapping Guide",
      description = "Draw a guide at the current wrapping boundary.",
      path = "guide",
      type = "toggle",
      default = true
    },
    {
      label = "Indent",
      description = "Whether or not to follow the indentation of wrapped line.",
      path = "indent",
      type = "toggle",
      default = true
    },
    {
      label = "Enable by Default",
      description = "Whether or not to enable wrapping by default when opening files.",
      path = "enable_by_default",
      type = "toggle",
      default = false
    },
    {
      label = "Require Tokenization",
      description = "Use tokenization when applying wrapping.",
      path = "require_tokenization",
      type = "toggle",
      default = false
    }
  }
}, config.plugins.linewrapping)

---@class plugins.linewrapping
local LineWrapping = {}

-- Keep color-only token boundaries out of the layout. The highlighter can
-- split its temporary "incomplete" tail differently on each pass.
local LONG_LINE = 4096

local function measure_line(doc, line, text, font, width, indent_size)
  local fits = #text < LONG_LINE
  if not config.plugins.linewrapping.require_tokenization then
    return nil, fits and get_width(font, text, 0) <= width
  end

  local tokens = doc.highlighter:get_line(line).tokens
  local runs, previous, col, x = nil, font, 1, 0
  for i = 1, #tokens, 2 do
    local current = get_font(font, tokens[i], indent_size)
    if current ~= previous then
      runs = runs or { { col = 1, font = font } }
      runs[#runs + 1] = { col = col, font = current }
      previous = current
    end
    local token = tokens[i + 1]
    if fits then
      x = x + get_width(current, token, x)
      fits = x <= width
    end
    col = col + #token
  end
  return runs, fits
end

-- Each row starts with only the continuation indent. Re-evaluate the word
-- that moved to this row, including tabs whose width depends on the new X.
local function wrap_rows(text, font, runs, width, mode, first_text, indent, layout, previous, edit_col)
  local starts = { 1 }
  local old, next_row, delta, changed_end
  if layout and previous and edit_col and edit_col > first_text
    and previous.indent == indent and previous.tab == layout.tab
    and previous.font == font and previous.size == layout.size
    and previous.width == width and previous.mode == mode then
    old = previous.starts
    -- Back up past the edited grapheme and any word that could move
    -- between the previous row and this one.
    local row = #old
    while row > 1 and old[row] >= edit_col do row = row - 1 end
    row = math.max(1, row - 2)
    for i = 2, row do starts[i] = old[i] end
    next_row = row + 1
    delta = #text - previous.len
    changed_end = edit_col + math.max(delta, 0)
  end

  local advances, run = {}, 1
  local function advance(pos, char, x)
    if runs then
      while runs[run].col > pos do run = run - 1 end
      while runs[run + 1] and runs[run + 1].col <= pos do run = run + 1 end
      return get_width(runs[run].font, char, x)
    end
    if char == "\t" or #char > 1 then return get_width(font, char, x) end
    local w = advances[char]
    if not w then
      w = get_width(font, char, 0)
      advances[char] = w
    end
    return w
  end

  -- Between ASCII bytes the next grapheme boundary is known, except for
  -- CRLF. Let the Unicode iterator handle combining marks and emoji.
  local indices, cursor
  local function next_col(i)
    local byte, following = text:byte(i, i + 1)
    if byte < 128 and byte ~= 13 and (following or 0) < 128 then return i + 1 end
    if cursor ~= i then indices = utf8extra.grapheme_indices(text, i) end
    local _, last = indices()
    cursor = last + 1
    return cursor
  end

  -- Stop at the first overflow, even for a megabyte-long unbroken word.
  local function word_fits(start)
    local x, i = indent, start
    while i <= #text do
      local after = next_col(i)
      local char = text:sub(i, after - 1)
      if char:find("%s") then return true end
      x = x + advance(i, char, x)
      if x > width then return false end
      i = after
    end
    return true
  end

  local function next_break(start)
    local x = start == 1 and 0 or indent
    local word, i = nil, start
    while i <= #text do
      local after = next_col(i)
      local char = text:sub(i, after - 1)
      x = x + advance(i, char, x)
      -- Keep leading indentation with the first character of the first word.
      if i > start and (mode ~= "word" or i > first_text) then
        if x > width then
          if word and word_fits(word) then return word end
          return i
        end
        if mode == "word" and char == " " then word = after end
      end
      i = after
    end
  end

  while true do
    local split = next_break(starts[#starts])
    if not split then break end
    starts[#starts + 1] = split
    -- A matching boundary past the edit starts with the same indent and
    -- the same remaining text. No need to measure the rest of the line.
    if old and split > changed_end then
      while old[next_row] and old[next_row] + delta < split do next_row = next_row + 1 end
      if old[next_row] and old[next_row] + delta == split then
        for j = next_row + 1, #old do starts[#starts + 1] = old[j] + delta end
        break
      end
    end
  end
  return starts
end

-- Return the byte columns of row starts and the continuation indent.
function LineWrapping.compute_line_breaks(doc, font, line, width, mode, previous, edit_col)
  local text = doc:get_utf8_line(line)
  local _, indent_size = doc:get_indent_info()
  if not config.plugins.linewrapping.require_tokenization then
    font = style.syntax_fonts.normal or font
  end
  font:set_tab_size(indent_size)
  local runs, fits = measure_line(doc, line, text, font, width, indent_size)
  local first_text = text:find("%S") or #text + 1
  local indent = 0
  if config.plugins.linewrapping.indent and first_text > 1 then
    local first_font = runs and runs[2].col == 1 and runs[2].font or font
    indent = get_width(first_font, text:sub(1, first_text - 1), 0)
  end
  if fits then return { 1 }, indent end

  -- A change in syntax can affect fonts far from the edit. Reuse row
  -- boundaries only for single-font lines with unchanged metrics.
  local layout
  if not runs and #text >= LONG_LINE and not doc.binary then
    layout = { len = #text, indent = indent, tab = indent_size,
      font = font, size = font:get_size(), width = width, mode = mode }
  end
  local starts = wrap_rows(text, font, runs, width, mode, first_text, indent, layout, previous, edit_col)
  if layout then layout.starts = starts end
  return starts, indent, layout
end

local function rebuild_line_to_idx(docview)
  local line_to_idx = {}
  local last_line = nil
  for i = 1, #docview.wrapped_lines, 2 do
    local line = docview.wrapped_lines[i]
    if line ~= last_line then
      line_to_idx[line] = (i + 1) / 2
      last_line = line
    end
  end
  docview.wrapped_line_to_idx = line_to_idx
end

local function append_line_rows(view, line, rows, edit_col)
  local settings = view.wrapped_settings
  local breaks, indent, layout = LineWrapping.compute_line_breaks(
    view.doc, settings.font, line, settings.width,
    config.plugins.linewrapping.mode, settings.layouts[line], edit_col
  )
  settings.layouts[line] = layout
  local highlighting = view.doc.highlighter.lines[line]
  settings.pending[line] = config.plugins.linewrapping.require_tokenization
    and highlighting and highlighting.resume and true or nil
  for i = 1, #breaks do
    rows[#rows + 1] = line
    rows[#rows + 1] = breaks[i]
  end
  return indent
end

local function clear_pending_resize(docview)
  docview.wrapped_pending_width = nil
  docview.wrapped_pending_font = nil
  docview.wrapped_rebuild_at = nil
end

-- breaks are held in a single table that contains n*2 elements, where n is the
-- amount of line breaks. Each element represents line and column of the break.
function LineWrapping.reconstruct_breaks(docview, default_font, width)
  clear_pending_resize(docview)
  if width ~= math.huge then
    local doc = docview.doc
    -- two elements per wrapped line; first maps to original line number, second to column number.
    docview.wrapped_lines = { }
    -- one element per actual line; maps to the first index of in wrapped_lines for this line
    docview.wrapped_line_to_idx = { }
    -- one element per actual line; gives the indent width for the acutal line
    docview.wrapped_line_offsets = { }
    docview.wrapped_settings = { width = width, font = default_font, layouts = {}, pending = {} }
    for line = 1, #doc.lines do
      docview.wrapped_line_offsets[line] = append_line_rows(docview, line, docview.wrapped_lines)
    end
    rebuild_line_to_idx(docview)
  else
    docview.wrapped_lines = nil
    docview.wrapped_line_to_idx = nil
    docview.wrapped_line_offsets = nil
    docview.wrapped_settings = nil
  end
  docview:invalidate_visual_lines()
end

-- Single-line edits keep their prefix and any unchanged suffix. Structural
-- edits shift later line numbers, including pending highlighter results.
function LineWrapping.update_breaks(view, old_line1, old_line2, net_lines, edit_col)
  local settings = view.wrapped_settings
  if not settings or not view.wrapped_lines or not view.wrapped_line_to_idx
    or not view.wrapped_line_offsets then
    LineWrapping.update_docview_breaks(view)
    return
  end
  clear_pending_resize(view)
  if net_lines ~= 0 then
    for _, key in ipairs { "layouts", "pending" } do
      local shifted = {}
      for line, value in pairs(settings[key]) do
        if line < old_line1 then shifted[line] = value
        elseif line > old_line2 then shifted[line + net_lines] = value end
      end
      settings[key] = shifted
    end
    edit_col = nil
  end

  local rows, offsets = {}, {}
  for line = old_line1, math.min(old_line2 + net_lines, #view.doc.lines) do
    offsets[#offsets + 1] = append_line_rows(view, line, rows, edit_col)
  end
  local current = view.wrapped_lines
  local indices = view.wrapped_line_to_idx
  local first = indices[old_line1] or (#current / 2 + 1)
  local after = indices[old_line2 + 1] or (#current / 2 + 1)
  local pos, removed = first * 2 - 1, (after - first) * 2
  if removed == #current then
    current = rows
    view.wrapped_lines = rows
  else
    common.splice(current, pos, removed, rows)
  end
  common.splice(view.wrapped_line_offsets, old_line1, old_line2 - old_line1 + 1, offsets)
  if net_lines ~= 0 then
    for i = pos + #rows, #current, 2 do current[i] = current[i] + net_lines end
  end
  if net_lines ~= 0 or removed ~= #rows then rebuild_line_to_idx(view) end
  view:invalidate_visual_lines(old_line1)
end

---Resolve a custom width or fit automatic wrapping to the viewport and column limit.
---@param docview core.docview
---@return number width Text width in pixels
local function get_wrap_width(docview)
  local width_override = config.plugins.linewrapping.width_override
  if width_override then
    return (type(width_override) == "function" and width_override(docview)) or width_override
  end
  local scrollbar_width = docview.v_scrollbar.expanded_size or style.expanded_scrollbar_size
  local width = docview.size.x - docview:get_gutter_width() - scrollbar_width
  if config.plugins.linewrapping.wrap_at_line_limit then
    width = math.min(width, config.line_limit * docview:get_font():get_width("n"))
  end
  return math.max(1, width)
end

local function schedule_resize_rebuild(docview, width)
  local now = system.get_time()
  if docview.wrapped_pending_width ~= width then
    docview.wrapped_pending_width = width
    docview.wrapped_pending_font = docview:get_font()
    docview.wrapped_rebuild_at = now + RESIZE_REBUILD_DEBOUNCE_SECONDS
  end
  core.redraw = true
  return docview.wrapped_rebuild_at and now >= docview.wrapped_rebuild_at
end

function LineWrapping.update_docview_breaks(docview)
  local width = get_wrap_width(docview)
  if width == math.huge then
    if docview.wrapped_settings then
      LineWrapping.reconstruct_breaks(docview, docview:get_font(), width)
    end
    return
  end

  if not docview.wrapped_settings or docview.wrapped_settings.width == nil then
    docview.scroll.to.x = 0
    LineWrapping.reconstruct_breaks(docview, docview:get_font(), width)
    return
  end

  -- Only a change in fonts can invalidate a provisional single-font layout.
  local settings = docview.wrapped_settings
  for line in pairs(settings.pending) do
    local result = docview.doc.highlighter.lines[line]
    if result and not result.resume then
      settings.pending[line] = nil
      local text = docview.doc:get_utf8_line(line)
      local _, tab = docview.doc:get_indent_info()
      if not settings.layouts[line] or measure_line(docview.doc, line, text, settings.font, width, tab) then
        LineWrapping.update_breaks(docview, line, line, 0)
      end
    end
  end

  if width ~= docview.wrapped_settings.width then
    docview.scroll.to.x = 0
    if not docview.wrapped_lines then
      LineWrapping.reconstruct_breaks(docview, docview:get_font(), width)
    elseif schedule_resize_rebuild(docview, width) then
      LineWrapping.reconstruct_breaks(
        docview,
        docview.wrapped_pending_font or docview:get_font(),
        width
      )
    end
    return
  end

  if docview.wrapped_pending_width then
    clear_pending_resize(docview)
  end
end

-- Draws a guide if applicable to show where wrapping is occurring.
function LineWrapping.draw_guide(docview)
  if config.plugins.linewrapping.guide and docview.wrapped_settings.width ~= math.huge then
    local x, y = docview:get_content_offset()
    local gw = docview:get_gutter_width()
    local width = docview.wrapped_pending_width or docview.wrapped_settings.width
    renderer.draw_rect(x + gw + width, y, 1, core.root_view.size.y, style.selection)
  end
end

local function get_idx_line_col(docview, idx)
  local doc = docview.doc
  if not docview.wrapped_settings then
    if idx > #doc.lines then return #doc.lines, #doc.lines[#doc.lines] + 1 end
    return idx, 1
  end
  if idx < 1 then return 1, 1 end
  local offset = (idx - 1) * 2 + 1
  if offset > #docview.wrapped_lines then return #doc.lines, #doc.lines[#doc.lines] + 1 end
  return docview.wrapped_lines[offset], docview.wrapped_lines[offset + 1]
end

local function get_idx_line_length(docview, idx)
  local doc = docview.doc
  if not docview.wrapped_settings then
    if idx > #doc.lines then return #doc.lines[#doc.lines] + 1 end
    return #doc.lines[idx]
  end
  local offset = (idx - 1) * 2 + 1
  local start = docview.wrapped_lines[offset + 1]
  if docview.wrapped_lines[offset + 2] and docview.wrapped_lines[offset + 2] == docview.wrapped_lines[offset] then
    return docview.wrapped_lines[offset + 3] - docview.wrapped_lines[offset + 1]
  else
    return #doc.lines[docview.wrapped_lines[offset]] - docview.wrapped_lines[offset + 1] + 1
  end
end

local function get_total_wrapped_lines(docview)
  if not docview.wrapped_settings then return docview.doc and #docview.doc.lines end
  return #docview.wrapped_lines / 2
end

-- If line end, gives the end of an index line, rather than the first character of the next line.
local function get_line_idx_col_count(docview, line, col, line_end)
  local doc = docview.doc
  if not docview.wrapped_settings then return common.clamp(line, 1, #doc.lines), col, 1, 1 end
  if line > #doc.lines then return get_line_idx_col_count(docview, #doc.lines, #doc.lines[#doc.lines] + 1) end
  line = math.max(line, 1)
  local first = docview.wrapped_line_to_idx[line] or 1
  local after = docview.wrapped_line_to_idx[line + 1] or (get_total_wrapped_lines(docview) + 1)
  if not col then return first, 1, after - first, 1 end
  -- A single logical line can contain thousands of visual rows.
  local low, high = first, after - 1
  while low < high do
    local mid = math.ceil((low + high) / 2)
    local start = docview.wrapped_lines[mid * 2]
    if start > col or (line_end and col == start) then
      high = mid - 1
    else
      low = mid
    end
  end
  local start = docview.wrapped_lines[low * 2] or 1
  return low, col - start + 1, after - first, start
end

local get_line_col_from_index_and_x

local old_get_line_wraps = DocView.get_line_wraps
function DocView:get_line_wraps(line)
  if not self.wrapped_settings then
    return old_get_line_wraps(self, line)
  end
  local idx = self.wrapped_line_to_idx[line]
  if not idx then return nil end
  local next_idx = self.wrapped_line_to_idx[line + 1] or (get_total_wrapped_lines(self) + 1)
  local starts = {}
  for i = idx, next_idx - 1 do
    local _, col = get_idx_line_col(self, i)
    starts[#starts + 1] = col
  end
  return starts
end

local old_has_variable_visual_lines = DocView.has_variable_visual_lines
function DocView:has_variable_visual_lines()
  return self.wrapped_settings ~= nil or old_has_variable_visual_lines(self)
end

function DocView:get_visual_line_col_from_x(row, x)
  if not self.wrapped_settings then
    return self:get_x_offset_col(self:visual_position_from_row(row), x)
  end
  -- Visual rows omit folded lines; wrapping indices still include them.
  row = common.clamp(row, 1, self:visual_line_count())
  local line = self:visual_position_from_row(row)
  local first_row = self:visual_rows_for_line(line)
  local idx = self.wrapped_line_to_idx[line] + row - first_row
  local _, col = get_line_col_from_index_and_x(self, idx, x)
  return col
end

function get_line_col_from_index_and_x(docview, idx, x)
  local doc = docview.doc
  local line, col = get_idx_line_col(docview, idx)
  if idx < 1 then return 1, 1 end
  local next_offset = idx * 2 + 1
  local row_end_col = #doc.lines[line]
  -- Only an actual following row on the same logical line is a soft wrap.
  if docview.wrapped_lines[next_offset] == line then
    local next_col = docview.wrapped_lines[next_offset + 1]
    local _, previous_col = translate.previous_char(doc, line, next_col)
    row_end_col = previous_col
  end
  local xoffset, i = (col ~= 1 and docview.wrapped_line_offsets[line] or 0), col
  if x < xoffset then return line, col end
  local default_font = docview:get_font()
  local _, indent_size = doc:get_indent_info()
  default_font:set_tab_size(indent_size)
  -- Nothing past the last possible caret position affects the hit test.
  for _, type, text in doc.highlighter:each_token(line, col, row_end_col) do
    local font = get_font(default_font, type, indent_size)
    for char in common.utf8_graphemes(text) do
      local w = get_width(font, char, xoffset)
      if xoffset + w >= x then
        local hit_col = x <= xoffset + w / 2 and i or i + #char
        return line, math.min(hit_col, row_end_col)
      end
      xoffset = xoffset + w
      i = i + #char
    end
  end
  return line, row_end_col
end


local open_files = setmetatable({ }, { __mode = "k" })

local old_doc_load = Doc.load
function Doc:load(...)
  local result = old_doc_load(self, ...)
  for _, docview in ipairs(open_files[self] or {}) do
    if docview.wrapping_enabled then
      LineWrapping.reconstruct_breaks(docview, docview:get_font(), get_wrap_width(docview))
    end
  end
  return result
end

local old_doc_insert = Doc.raw_insert
function Doc:raw_insert(line, col, text, undo_stack, time)
  local old_lines = #self.lines
  old_doc_insert(self, line, col, text, undo_stack, time)
  if open_files[self] then
    for i,docview in ipairs(open_files[self]) do
      if docview.wrapped_settings then
        local lines = #self.lines - old_lines
        LineWrapping.update_breaks(docview, line, line, lines, col)
      end
    end
  end
end

local old_doc_remove = Doc.raw_remove
function Doc:raw_remove(line1, col1, line2, col2, undo_stack, time)
  local old_lines = #self.lines
  old_doc_remove(self, line1, col1, line2, col2, undo_stack, time)
  if open_files[self] then
    for i,docview in ipairs(open_files[self]) do
      if docview.wrapped_settings then
        local lines = #self.lines - old_lines
        LineWrapping.update_breaks(docview, line1, line2, lines, col1)
      end
    end
  end
end

local old_doc_on_close = Doc.on_close
function Doc:on_close()
  old_doc_on_close(self)
  if open_files[self] then open_files[self] = nil end
end

local old_doc_update = DocView.update
function DocView:update()
  old_doc_update(self)
  if self.wrapped_settings and self.size.x > 0 then
    LineWrapping.update_docview_breaks(self)
  end
end

local old_get_h_scrollable_size = DocView.get_h_scrollable_size
function DocView:get_h_scrollable_size(...)
  if self.wrapping_enabled then return 0 end
  return old_get_h_scrollable_size(self, ...)
end

local old_new = DocView.new
function DocView:new(doc)
  old_new(self, doc)
  if not open_files[doc] then open_files[doc] = {} end
  table.insert(open_files[doc], self)
  if config.plugins.linewrapping.enable_by_default then
    self.wrapping_enabled = true
    LineWrapping.update_docview_breaks(self)
  else
    self.wrapping_enabled = false
  end
end

local old_scroll_to_line = DocView.scroll_to_line
function DocView:scroll_to_line(...)
  if self.wrapping_enabled then LineWrapping.update_docview_breaks(self) end
  old_scroll_to_line(self, ...)
end

local old_scroll_to_make_visible = DocView.scroll_to_make_visible
function DocView:scroll_to_make_visible(line, col, instant)
  if self.wrapping_enabled then LineWrapping.update_docview_breaks(self) end
  old_scroll_to_make_visible(self, line, col, instant)
  if self.wrapped_settings then self.scroll.to.x = 0 end
end

local old_get_visible_cols_range = DocView.get_visible_cols_range
function DocView:get_visible_cols_range(line, extra_cols)
  if not self.wrapped_settings then
    return old_get_visible_cols_range(self, line, extra_cols)
  end
  extra_cols = extra_cols or 100

  local first_line_idx = self.wrapped_line_to_idx[line]
  if not first_line_idx then return 0, 0, 0, 0 end

  local _, y, _, y2 = self:get_content_bounds()
  local lh = self:get_line_height()
  local first_visible_idx = math.max(1, math.floor(y / lh))
  local last_visible_idx = math.min(get_total_wrapped_lines(self), math.floor(y2 / lh) + 1)
  local next_line_idx = self.wrapped_line_to_idx[line + 1] or (get_total_wrapped_lines(self) + 1)
  local first_idx = math.max(first_visible_idx, first_line_idx)
  local last_idx = math.min(last_visible_idx, next_line_idx - 1)
  if first_idx > last_idx then return 0, 0, 0, 0 end

  local text = self.doc:get_utf8_line(line)
  local line_len = #text
  local _, col1 = get_idx_line_col(self, first_idx)
  local next_line, next_col = get_idx_line_col(self, last_idx + 1)
  local col2 = next_line == line and next_col - 1 or line_len

  col1 = math.max(1, col1 - extra_cols)
  col2 = math.min(line_len, col2 + extra_cols)

  local ucol1, ucol2 = col1, col2
  local cache = self.doc.cache.ulen
  local ulen = cache[line]
  if not ulen then
    ulen = text:ulen(nil, nil, true)
    cache[line] = ulen
  end
  if ulen < line_len then
    ucol1 = text:ulen(1, col1, true)
    ucol2 = text:ulen(1, col2, true)
    col1 = text:ucharpos(ucol1)
    col2 = text:ucharpos(ucol2)
  end

  return col1, col2, ucol1, ucol2
end

local old_get_x_offset_col = DocView.get_x_offset_col
function DocView:get_x_offset_col(line, x)
  if not self.wrapped_settings then return old_get_x_offset_col(self, line, x) end
  local idx = get_line_idx_col_count(self, line)
  local _, col = get_line_col_from_index_and_x(self, idx, x)
  return col
end

-- If line end is true, returns the end of the previous line, in a multi-line break.
local old_get_col_x_offset = DocView.get_col_x_offset
function DocView:get_col_x_offset(line, col, line_end)
  if not self.wrapped_settings then return old_get_col_x_offset(self, line, col) end
  if col <= #self.doc:get_utf8_line(line) then
    col = self.doc:get_grapheme_bounds(line, col)
  end
  local _, _, _, scol = get_line_idx_col_count(self, line, col, line_end)
  local xoffset = scol ~= 1 and self.wrapped_line_offsets[line] or 0
  if col == scol then return xoffset end
  local default_font = self:get_font()
  local _, indent_size = self.doc:get_indent_info()
  default_font:set_tab_size(indent_size)
  for _, type, text in self.doc.highlighter:each_token(line, scol, col) do
    local font = get_font(default_font, type, indent_size)
    for char in common.utf8_graphemes(text) do
      xoffset = xoffset + get_width(font, char, xoffset)
    end
  end
  return xoffset
end

local old_draw_line_text = DocView.draw_line_text
local function get_search_selections(view, line)
  local selections = {}
  for _, line1, col1, line2, col2 in view:get_draw_selections(true) do
    if line == line1 and line <= line2
      and view.doc:is_search_selection(line1, col1, line2, col2)
    then
      selections[#selections + 1] = { start = col1, stop = col2 }
    end
  end
  return selections
end

local function is_search_selected(selections, col)
  for _, selection in ipairs(selections) do
    if col >= selection.start and col < selection.stop then
      return true
    end
  end
  return false
end

-- Use the actual drawing origin, including fold/diff offsets and sticky
-- headers. Keep an extra row at either edge for partially visible glyphs.
local function visible_rows(view, y, lh, idx, count)
  local top = view.position.y - y
  return idx + math.max(0, math.floor(top / lh) - 1),
    idx + math.min(count - 1, math.ceil((top + view.size.y) / lh))
end

function DocView:draw_line_text(line, x, y)
  if not self.wrapped_settings then return old_draw_line_text(self, line, x, y) end
  local default_font = self:get_font()
  local tx, ty, begin_width = x, y + self:get_line_text_y_offset(), self.wrapped_line_offsets[line]
  local lh = self:get_line_height()
  local first, _, count = get_line_idx_col_count(self, line)
  local idx, last = visible_rows(self, y, lh, first, count)
  if idx > last then return lh * count end
  local total_offset = self.wrapped_lines[idx * 2]
  -- A single token can span the entire file. Slice only the visible rows.
  local end_col
  if last < first + count - 1 then end_col = self.wrapped_lines[(last + 1) * 2] end
  if idx > first then
    tx, ty = x + begin_width, ty + (idx - first) * lh
  end
  local _, indent_size = self.doc:get_indent_info()
  local search_selections = get_search_selections(self, line)
  default_font:set_tab_size(indent_size)
  for _, type, text in self.doc.highlighter:each_token(line, total_offset, end_col) do
    local color = style.syntax[type] or style.syntax["normal"]
    local font = get_font(default_font, type, indent_size)
    if text:sub(-1) == "\n" then text = text:sub(1, -2) end
    local token_offset = 1
    -- Split tokens if we're at the end of the document.
    while text ~= nil and token_offset <= #text do
      local next_line, next_line_start_col = get_idx_line_col(self, idx + 1)
      if next_line ~= line then
        next_line_start_col = #self.doc.lines[line] + 1
      end
      local max_length = next_line_start_col - total_offset
      local rendered_text = text:sub(token_offset, token_offset + max_length - 1)
      if #search_selections == 0 then
        tx = renderer.draw_text(font, rendered_text, tx, ty, color, { tab_offset = tx - x })
      else
        local i = 1
        local rendered_col = total_offset
        while i <= #rendered_text do
          local chunk_start = i
          local selected = is_search_selected(search_selections, rendered_col)
          while i <= #rendered_text
            and is_search_selected(search_selections, rendered_col) == selected
          do
            i = i + 1
            rendered_col = rendered_col + 1
          end
          local chunk = rendered_text:sub(chunk_start, i - 1)
          local chunk_color = selected and (style.search_selection_text or style.background) or color
          tx = renderer.draw_text(font, chunk, tx, ty, chunk_color, { tab_offset = tx - x })
        end
      end
      total_offset = total_offset + #rendered_text
      if total_offset ~= next_line_start_col or max_length == 0 then break end
      token_offset = token_offset + #rendered_text
      idx = idx + 1
      if idx > last then return lh * count end
      tx, ty = x + begin_width, ty + lh
    end
  end
  return lh * count
end

local old_draw_line_body = DocView.draw_line_body
function DocView:draw_line_body(line, x, y)
  if not self.wrapped_settings then return old_draw_line_body(self, line, x, y) end
  local lh = self:get_line_height()
  local idx0, _, count = get_line_idx_col_count(self, line)
  local first, last = visible_rows(self, y, lh, idx0, count)
  for lidx, line1, col1, line2, col2 in self:get_draw_selections(true) do
    if line >= line1 and line <= line2 then
      local selection_color = style.selection
      if self.doc:is_search_selection(line1, col1, line2, col2) then
        selection_color = style.search_selection or style.caret
      end
      if line1 ~= line then col1 = 1 end
      if line2 ~= line then col2 = #self.doc.lines[line] + 1 end
      if col1 ~= col2 then
        local idx1 = get_line_idx_col_count(self, line, col1)
        local idx2 = get_line_idx_col_count(self, line, col2, true)
        for i = math.max(first, idx1), math.min(last, idx2) do
          local row_line, row_col = get_idx_line_col(self, i)
          if row_line ~= line then goto continue end

          local next_line, next_col = get_idx_line_col(self, i + 1)
          local row_end_col = next_line == line and next_col or #self.doc.lines[line] + 1
          local start_col = math.max(col1, row_col)
          local end_col = math.min(col2, row_end_col)
          if start_col < end_col then
            local x1 = x + self:get_col_x_offset(line, start_col)
            local x2 = x + self:get_col_x_offset(line, end_col, end_col == row_end_col)
            renderer.draw_rect(x1, y + (i - idx0) * lh, x2 - x1, lh, selection_color)
          elseif start_col == end_col and col1 == col2 then
            local x1 = x + self:get_col_x_offset(line, start_col)
            renderer.draw_rect(x1, y + (i - idx0) * lh, 0, lh, selection_color)
          end
          ::continue::
        end
      end
    end
  end
  local draw_highlight = nil
  for lidx, line1, col1, line2, col2 in self:get_draw_selections(true) do
    -- draw line highlight if caret is on this line
    if draw_highlight ~= false and config.highlight_current_line
    and line1 == line and core.active_view == self then
      draw_highlight = (line1 == line2 and col1 == col2)
    end
  end
  if draw_highlight then
    for i = first, last do
      self:draw_line_highlight(x + self.scroll.x, y + lh * (i - idx0))
    end
  end
  -- draw line's text
  return self:draw_line_text(line, x, y)
end

local old_draw = DocView.draw
function DocView:draw()
  old_draw(self)
  if self.wrapped_settings then
    LineWrapping.draw_guide(self)
  end
end

local old_draw_line_gutter = DocView.draw_line_gutter
function DocView:draw_line_gutter(line, x, y, width)
  local lh = self:get_line_height()
  local _, _, count = get_line_idx_col_count(self, line)
  return (old_draw_line_gutter(self, line, x, y, width) or lh) * count
end

local old_translate_end_of_line = translate.end_of_line
function translate.end_of_line(doc, line, col)
  if not core.active_view or core.active_view.doc ~= doc or not core.active_view.wrapped_settings then
    return old_translate_end_of_line(doc, line, col)
  end
  local idx, ncol = get_line_idx_col_count(core.active_view, line, col)
  local nline, ncol2 = get_idx_line_col(core.active_view, idx + 1)
  if nline ~= line then return line, math.huge end
  return line, ncol2 - 1
end

local old_translate_start_of_line = translate.start_of_line
function translate.start_of_line(doc, line, col)
  if not core.active_view or core.active_view.doc ~= doc or not core.active_view.wrapped_settings then
    return old_translate_start_of_line(doc, line, col)
  end
  local idx, ncol = get_line_idx_col_count(core.active_view, line, col)
  local nline, ncol2 = get_idx_line_col(core.active_view, idx - 1)
  if nline ~= line then return line, 1 end
  return line, ncol2 + 1
end

---Enable or disable wrapping for a document view.
---@param docview core.docview
---@param enabled boolean
function LineWrapping.set_enabled(docview, enabled)
  if not docview or not docview.doc then return end
  docview.wrapping_enabled = enabled
  if enabled then
    LineWrapping.update_docview_breaks(docview)
  else
    LineWrapping.reconstruct_breaks(docview, docview:get_font(), math.huge)
  end
end

local function each_command_view(fn)
  local view = core.active_view
  if not view or not view.doc then return end
  local parent = view.diff_view_parent
  if parent then
    fn(parent.doc_view_a)
    fn(parent.doc_view_b)
  else
    fn(view)
  end
end

command.add(nil, {
  ["line-wrapping:enable"] = function()
    each_command_view(function(view) LineWrapping.set_enabled(view, true) end)
  end,
  ["line-wrapping:disable"] = function()
    each_command_view(function(view) LineWrapping.set_enabled(view, false) end)
  end,
  ["line-wrapping:toggle"] = function()
    local view = core.active_view
    if not view or not view.doc then return end
    local parent = view.diff_view_parent
    local enabled
    if parent then
      enabled = parent.doc_view_a.wrapping_enabled
        and parent.doc_view_b.wrapping_enabled
    else
      enabled = view.wrapping_enabled
    end
    each_command_view(function(item) LineWrapping.set_enabled(item, not enabled) end)
  end
})

keymap.add {
  ["f10"] = "line-wrapping:toggle",
}

core.menu_view:register({ "view" }, {
  {
    id = "word-wrap",
    text = "Word Wrap",
    command = "line-wrapping:toggle",
    ---Reflect wrapping in the active document, requiring both panes for a diff view.
    ---@return boolean? checked Whether wrapping is enabled for the active editor
    checked = function()
      local view = core.active_view
      if not view or not view.doc then return false end
      local parent = view.diff_view_parent
      if parent then
        return parent.doc_view_a.wrapping_enabled
          and parent.doc_view_b.wrapping_enabled
      end
      return view.wrapping_enabled
    end
  }
}, "linewrapping")

return LineWrapping
