---Provides the base in-place search functionality for documents.
---@class core.doc.search
local search = {}

---Options used when performing a search.
---@class core.doc.searchoptions
---If the end of document is reached start again from the start.
---@field wrap? boolean
---Perform case insensitive matches (ignored with lua patterns).
---@field no_case? boolean
---Only match whole words.
---@field whole_word? boolean
---The text to find is a Lua pattern.
---@field pattern? boolean
---The text to find is a Regular expression.
---@field regex? boolean
---Execute the search backward instead of forward.
---@field reverse? boolean
---Called periodically during long searches. Return false to cancel.
---@field on_progress? fun(line: integer): boolean?

---@type core.doc.searchoptions
local default_opt = {}

-- Navigation, match counting and replacement share the current query.
local last_pattern, compiled_pattern

---@param text string
---@return utf8extra.pattern
function search.compile_pattern(text)
  if text ~= last_pattern then
    compiled_pattern = utf8extra.compile(text)
    last_pattern = text
  end
  return compiled_pattern
end

---Helper to initialize search.find() parameters to sane defaults.
---@param doc core.doc
---@param line integer
---@param col integer
---@param text string
---@param opt core.doc.searchoptions
---@return core.doc doc
---@return integer line
---@return integer col
---@return string text
---@return core.doc.searchoptions opt
local function init_args(doc, line, col, text, opt)
  opt = opt or default_opt
  line, col = doc:sanitize_position(line, col)

  if opt.no_case and not opt.pattern and not opt.regex then
    text = text:ulower()
  end

  return doc, line, col, text, opt
end

---This function is needed to uniform the behavior of
---`regex:cmatch` and `string.find`.
---@param text string
---@param re regex
---@param index integer
---@return integer? s
---@return integer? e
local function regex_func(text, re, index, _)
  local s, e = re:find(text, index)
  return s, e
end

local function is_word_char(text, byte, binary)
  if binary or text:byte(byte) < 128 then
    return text:find("^[%w_]", byte)
  end
  -- The byte before a match may be the end of a multibyte character.
  return text:ufind_offsets("^[%w_]", text:uoffset(0, byte))
end

---Check the characters adjacent to an inclusive byte range.
function search.is_whole_match(text, first, last, binary)
  return (first == 1 or not is_word_char(text, first - 1, binary))
    and (last >= #text or not is_word_char(text, last + 1, binary))
end

---Perform a reverse/backward search.
---@param func fun(s:string, pattern:string|regex|utf8extra.pattern, init:integer, plain:boolean)
---@param text string
---@param pattern string|regex|utf8extra.pattern
---@param index integer
---@param plain boolean
local function rfind(func, text, pattern, index, plain)
  if index < 0 then index = #text + index + 1 end
  local s, e = func(text, pattern, 1, plain)
  -- handles lua pattern full line matches
  if e and e == #text and s == 1 and e - 1 <= index then
    return s, e - 1
  end
  local last_s, last_e
  while e and e <= index and e >= s do
    last_s, last_e = s, e
    s, e = func(text, pattern, e + 1, plain)
  end
  return last_s, last_e
end

---Perform a search on a document with the given options.
---@param doc core.doc
---@param line integer
---@param col integer
---@param text string
---@param opt core.doc.searchoptions
function search.find(doc, line, col, text, opt)
  doc, line, col, text, opt = init_args(doc, line, col, text, opt)
  local plain = not opt.pattern
  local pattern = text
  local search_func = string.find
  if opt.regex then
    pattern = regex.compile(text, opt.no_case and "i" or "")
    search_func = regex_func
  elseif opt.pattern and not doc.binary then
    pattern = search.compile_pattern(text)
    search_func = string.ufind_offsets
  end
  local start, finish, step = line, #doc.lines, 1
  if opt.reverse then
    start, finish, step = line, 1, -1
  end
  for line = start, finish, step do
    if opt.on_progress and opt.on_progress(line) == false then
      return
    end
    local line_text = doc.lines[line]
    local line_len = #line_text
    if opt.no_case and not opt.regex and not opt.pattern then
      line_text = line_text:ulower()
    end
    local index = col
    while true do
      local s, e
      if opt.reverse then
        s, e = rfind(search_func, line_text, pattern, index - 1, plain)
      else
        s, e = search_func(line_text, pattern, index, plain)
      end
      if not s or e < s or s == line_len then break end
      if not opt.whole_word or search.is_whole_match(line_text, s, e, doc.binary) then
        local col2 = e == line_len and e or e + 1
        doc:add_search_selection(line, s, line, col2)
        return line, s, line, col2
      end
      index = opt.reverse and s or e + 1
    end
    col = opt.reverse and -1 or 1
  end

  if opt.wrap then
    opt.wrap = false -- wrap a single time, otherwise this would never end :P
    if opt.reverse then
      return search.find(doc, #doc.lines, #doc.lines[#doc.lines], text, opt)
    else
      return search.find(doc, 1, 1, text, opt)
    end
  end
end


return search
