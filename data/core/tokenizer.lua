local core = require "core"
local config = require "core.config"
local syntax = require "core.syntax"
local native_tokenizer = require "tokenizer"

---Functionality to tokenize source code using syntax definitions.
---
---This module can switch between the Lua tokenizer implementation and the
---native tokenizer implementation at runtime.
---@class core.tokenizer
local tokenizer = {}

local bad_patterns = {}
local ordinary_pattern_cache = setmetatable({}, { __mode = "k" })
local compiled_patterns = setmetatable({}, { __mode = "k" })
local disabled_opening_pattern = { disabled = true }

-- Preserve array indices for the byte-string state. A disabled placeholder
-- skips first-line openers using find_text's existing disabled-rule check.
local function opening_patterns(syn, first_line)
  if first_line then return syn.patterns end
  local patterns = ordinary_pattern_cache[syn]
  if not patterns then
    patterns = syn.patterns
    for _, pattern in ipairs(patterns) do
      if pattern.first_line then
        patterns = {}
        for i, p in ipairs(syn.patterns) do
          patterns[i] = p.first_line and disabled_opening_pattern or p
        end
        break
      end
    end
    ordinary_pattern_cache[syn] = patterns
  end
  return patterns
end


local function push_token(t, type, text)
  if not text or #text == 0 then return end
  type = type or "normal"
  local prev_type = t[#t-1]
  local prev_text = t[#t]
  if prev_type and (prev_type == type or (prev_text:ufind("^%s*$") and type ~= "incomplete")) then
    t[#t-1] = type
    t[#t] = prev_text .. text
  else
    table.insert(t, type)
    table.insert(t, text)
  end
end

local function push_tokens(t, syn, pattern, full_text, find_results)
  if #find_results > 2 then
    -- We do some manipulation with find_results so that it's arranged
    -- like this:
    -- { start, end, i_1, i_2, i_3, …, i_last }
    -- Each position spans characters from i_n to ((i_n+1) - 1), to form
    -- consecutive spans of text.
    --
    -- Insert the start index at i_1 to make iterating easier
    table.insert(find_results, 3, find_results[1])
    -- Copy the ending index to the end of the table, so that an ending index
    -- always follows a starting index after position 3 in the table.
    table.insert(find_results, find_results[2] + 1)
    -- Then, we just iterate over our modified table.
    for i = 3, #find_results - 1 do
      local start = find_results[i]
      local fin = find_results[i + 1] - 1
      local type = pattern.type[i - 2]
        -- ↑ (i - 2) to convert from [3; n] to [1; n]
      if fin >= start then
        local text = full_text:usub(start, fin)
        push_token(t, syn.symbols[text] or type, text)
      end
    end
  else
    local start, fin = find_results[1], find_results[2]
    local text = full_text:usub(start, fin)
    local type = type(pattern.type) == "table" and pattern.type[1] or pattern.type
    push_token(t, syn.symbols[text] or type, text)
  end
end

-- State is a string of bytes, where the count of bytes represents the depth
-- of the subsyntax we are currently in. Each individual byte represents the
-- index of the pattern for the current subsyntax in relation to its parent
-- syntax. Using a string of bytes allows us to have as many subsyntaxes as
-- bytes can be stored on a string while keeping some level of performance in
-- comparison to a Lua table. The only limitation is that a syntax would not
-- be able to contain more than 255 patterns.
--
-- Lets say a state contains 2 bytes byte #1 with value `3` and byte #2 with
-- a value of `5`. This would mean that on the parent syntax at index `3` a
-- pattern subsyntax that matched current text was found, then inside that
-- subsyntax another subsyntax pattern at index `5` that matched current text
-- was also found.

-- Calling `push_subsyntax` appends the current subsyntax pattern index to the
-- state and increases the stack depth. Calling `pop_subsyntax` clears the
-- last appended subsyntax and decreases the stack.

local function retrieve_syntax_state(incoming_syntax, state)
  local current_syntax, subsyntax_info, current_pattern_idx, current_level =
    incoming_syntax, nil, (state and state:byte(1)) or 0, 1
  if
    current_pattern_idx > 0
    and
    current_syntax.patterns[current_pattern_idx]
  then
    -- If the state is not empty we iterate over each byte, and find which
    -- syntax we're using. Rather than walking the bytes, and calling into
    -- `syntax` each time, we could probably cache this in a single table.
    for i = 1, #state do
      local target = state:byte(i)
      if target ~= 0 then
        if current_syntax.patterns[target].syntax then
          subsyntax_info = current_syntax.patterns[target]
          current_syntax = type(subsyntax_info.syntax) == "table" and
            subsyntax_info.syntax or syntax.get(subsyntax_info.syntax)
          current_pattern_idx = 0
          current_level = i+1
        else
          current_pattern_idx = target
          break
        end
      else
        break
      end
    end
  end
  return current_syntax, subsyntax_info, current_pattern_idx, current_level
end

---Return the list of syntaxes used in the specified state.
---@param base_syntax core.syntax.syntax @The initial base syntax (the syntax of the file)
---@param state string @The state of the tokenizer to extract from
---@return core.syntax.syntax[] @Array of syntaxes starting from the innermost one
local function lua_extract_subsyntaxes(base_syntax, state)
  local current_syntax
  local t = {}
  repeat
    current_syntax = retrieve_syntax_state(base_syntax, state)
    table.insert(t, current_syntax)
    state = string.sub(state or "", 2)
  until #state == 0
  return t
end

local function report_bad_pattern(log_fn, syntax, pattern_idx, msg, ...)
  if not bad_patterns[syntax] then
    bad_patterns[syntax] = { }
  end
  if bad_patterns[syntax][pattern_idx] then return end
  bad_patterns[syntax][pattern_idx] = true
  log_fn("Malformed pattern #%d <%s> in %s language plugin.\n" .. msg,
            pattern_idx,
            syntax.patterns[pattern_idx].pattern or syntax.patterns[pattern_idx].regex,
            syntax.name or "unnamed", ...)
end

-- Should be used to set the state variable. Don't modify it directly.
local function set_subsyntax_pattern_idx(state, current_level, pattern_idx)
  local state_len = #state
  if current_level > state_len then
    return state .. string.char(pattern_idx)
  elseif state_len == 1 then
    return string.char(pattern_idx)
  else
    return ("%s%s%s"):format(
      state:sub(1, current_level - 1),
      string.char(pattern_idx),
      state:sub(current_level + 1)
    )
  end
end

local function push_subsyntax(incoming_syntax, current_level, state, entering_syntax, pattern_idx)
  state = set_subsyntax_pattern_idx(state, current_level, pattern_idx)
  current_level = current_level + 1
  local subsyntax_info = entering_syntax
  local current_syntax = type(entering_syntax.syntax) == "table"
    and entering_syntax.syntax or syntax.get(entering_syntax.syntax)
  local current_pattern_idx = 0
  return current_syntax, subsyntax_info, current_pattern_idx, current_level, state
end

local function pop_subsyntax(incoming_syntax, state, current_level)
  current_level = current_level - 1
  state = string.sub(state, 1, current_level)
  state = set_subsyntax_pattern_idx(state, current_level, 0)
  local current_syntax, subsyntax_info, current_pattern_idx, current_level2 =
    retrieve_syntax_state(incoming_syntax, state)
  return current_syntax, subsyntax_info, current_pattern_idx, current_level2, state
end

local function find_text(text, p, offset, at_start, close)
  -- Disabled first-line placeholders should not allocate match results.
  if p.disabled then return end
  local target, res = p.pattern or p.regex, { 1, offset - 1 }
  local p_idx = close and 2 or 1
  local code = type(target) == "table" and target[p_idx] or target

  if p.whole_line == nil then p.whole_line = {} end
  if p.whole_line[p_idx] == nil then
    -- Match patterns that start with '^'
    p.whole_line[p_idx] = code:umatch("^%^") and true or false
    if p.whole_line[p_idx] then
      -- Remove '^' from the beginning of the pattern
      if type(target) == "table" then
        target[p_idx] = code:usub(2)
        code = target[p_idx]
      else
        p.pattern = p.pattern and code:usub(2)
        p.regex = p.regex and code:usub(2)
        code = p.pattern or p.regex
      end
    end
  end

  local anchored = at_start or p.whole_line[p_idx]
  if p.pattern then
    -- Openers and closers can each be searched or anchored at a position.
    local cache = compiled_patterns[p]
    if not cache then
      cache = {}
      compiled_patterns[p] = cache
    end
    local slot = anchored and p_idx + 2 or p_idx
    if not cache[slot] then
      cache[slot] = string.ucompile(anchored and "^" .. code or code)
    end
    code = cache[slot]
  elseif type(p.regex) ~= "table" then
    p._regex = p._regex or regex.compile(p.regex)
    code = p._regex
  end

  repeat
    local next = res[2] + 1
    -- If the pattern contained '^', allow matching only the whole line
    if p.whole_line[p_idx] and next > 1 then
      return
    end
    -- ucharpos returns nil past the last character; regex.find would restart
    -- at the beginning instead of testing the end-of-line position.
    res = p.pattern and { text:ufind(code, next) }
      or { regex.find(code, text, text:ucharpos(next) or (#text + 1), anchored and regex.ANCHORED or 0) }
    if p.regex and #res > 0 then
      local char_pos_1 = res[1] > next and string.ulen(text:sub(1, res[1]), nil, nil, true) or next
      local char_pos_2 = string.ulen(text:sub(1, res[2]), nil, nil, true)
      for i = 3, #res do
        res[i] = string.ulen(text:sub(1, res[i] - 1), nil, nil, true) + 1
      end
      res[1] = char_pos_1
      res[2] = char_pos_2
    end
    if not res[1] then return end
    if res[1] and target[3] then
      -- Check to see if the escaped character is there,
      -- and if it is not itself escaped.
      local count = 0
      for i = res[1] - 1, 1, -1 do
        if text:ubyte(i) ~= target[3]:ubyte() then break end
        count = count + 1
      end
      if count % 2 == 0 then
        -- The match is not escaped, so confirm it
        break
      else
        -- The match is escaped, so avoid it
        res[1] = false
      end
    end
  until at_start or not close or not target[3]
  -- Let callers reuse the capture table instead of unpacking and rebuilding it.
  if res[1] then return res end
end

---@param incoming_syntax core.syntax.syntax
---@param text string
---@param state? string
---@param options? core.tokenizer.options|table
local function lua_tokenize(incoming_syntax, text, state, options)
  local resume = options and (options.res and options or options.resume)
  local first_line = resume and resume.first_line or false
  if options and options.first_line ~= nil then
    first_line = options.first_line
  end
  local res
  local i = 1

  state = state or string.char(0)

  if #incoming_syntax.patterns == 0 then
    return { "normal", text }, state
  end

  if resume then
    res = resume.res
    -- Remove "incomplete" tokens
    while res[#res - 1] == "incomplete" do
      table.remove(res)
      table.remove(res)
    end
    i = resume.i
    state = resume.state
  end

  res = res or {}

  -- incoming_syntax    : the parent syntax of the file.
  -- state              : a string of bytes representing syntax state (see above)

  -- current_syntax     : the syntax we're currently in.
  -- subsyntax_info     : info about the delimiters of this subsyntax.
  -- current_pattern_idx: the index of the pattern we're on for this syntax.
  -- current_level      : how many subsyntaxes deep we are.
  local current_syntax, subsyntax_info, current_pattern_idx, current_level =
    retrieve_syntax_state(incoming_syntax, state)
  local patterns = opening_patterns(current_syntax, first_line)

  local text_len = text:ulen(nil, nil, true)
  local start_time = system.get_time()
  local starting_i = i
  local max_time = math.floor(10000 * (core.co_max_time / 2)) / 10000
  while i <= text_len do
    -- Every 200 chars, check if we're out of time
    if text_len > 200 or i - starting_i > 200 then
      starting_i = i
      if system.get_time() - start_time > max_time then
        -- We're out of time
        push_token(res, "incomplete", string.usub(text, i))
        return res, string.char(0), {
          res = res,
          i = i,
          state = state,
          first_line = first_line
        }
      end
    end
    -- continue trying to match the end pattern of a pair if we have a state set
    if current_pattern_idx > 0 then
      local p = current_syntax.patterns[current_pattern_idx]
      local find_results = find_text(text, p, i, false, true)
      local s, e = find_results and find_results[1], find_results and find_results[2]
      -- Use the first token type specified in the type table for the "middle"
      -- part of the subsyntax.
      local token_type = type(p.type) == "table" and p.type[1] or p.type

      local cont = true
      -- If we're in subsyntax mode, always check to see if we end our syntax
      -- first, before the found delimeter, as ending the subsyntax takes
      -- precedence over ending the delimiter in the subsyntax. This check
      -- is perform if we are not inside a child subsyntax to prevent the
      -- parent subsyntax from prematurely ending the child.
      if subsyntax_info and not s then
        local subsyntax_end = find_text(text, subsyntax_info, i, false, true)
        local ss = subsyntax_end and subsyntax_end[1]
        -- If we find that we end the subsyntax before the
        -- delimiter, push the token, and signal we shouldn't
        -- treat the bit after as a token to be normally parsed
        -- (as it's the syntax delimiter).
        if ss then
          push_token(res, token_type, text:usub(i, ss - 1))
          i = ss
          cont = false
        end
      end
      -- If we don't have any concerns about syntax delimiters,
      -- continue on as normal.
      if cont then
        if s then
          -- Push remaining token before the end delimiter
          if s > i then
            push_token(res, token_type, text:usub(i, s - 1))
          end
          -- Push the end delimiter
          push_tokens(res, current_syntax, p, text, find_results)
          current_pattern_idx = 0
          state = set_subsyntax_pattern_idx(state, current_level, 0)
          i = e + 1
        else
          push_token(res, token_type, text:usub(i))
          break
        end
      end
    end
    -- General end of syntax check. Applies in the case where
    -- we're ending early in the middle of a delimiter, or
    -- just normally, upon finding a token.
    while subsyntax_info do
      local find_results = find_text(text, subsyntax_info, i, true, true)
      local s, e = find_results and find_results[1], find_results and find_results[2]
      if s then
        push_tokens(res, current_syntax, subsyntax_info, text, find_results)
        -- On finding unescaped delimiter, pop it.
        current_syntax, subsyntax_info, current_pattern_idx, current_level, state =
          pop_subsyntax(incoming_syntax, state, current_level)
        patterns = opening_patterns(current_syntax, first_line)
        i = e + 1
      else
        break
      end
    end

    -- find matching pattern
    local matched = false
    for n, p in ipairs(patterns) do
      local find_results = find_text(text, p, i, true, false)
      if find_results then
        -- Check for patterns successfully matching nothing but allows
        -- those that delegate the result to a subsyntax
        if find_results[1] > find_results[2] and not p.syntax then
          report_bad_pattern(core.warn, current_syntax, n,
            "Pattern successfully matched, but nothing was captured.")
        -- Check for patterns with mismatching number of `types`
        else
          local type_is_table = type(p.type) == "table"
          local n_types = type_is_table and #p.type or 1
          if #find_results == 2 and type_is_table then
            report_bad_pattern(core.warn, current_syntax, n,
              "Token type is a table, but a string was expected.")
            p.type = p.type[1]
          elseif #find_results - 1 > n_types then
            report_bad_pattern(core.error, current_syntax, n,
              "Not enough token types: got %d needed %d.", n_types, #find_results - 1)
          elseif #find_results - 1 < n_types then
            report_bad_pattern(core.warn, current_syntax, n,
              "Too many token types: got %d needed %d.", n_types, #find_results - 1)
          end

          -- matched pattern; make and add tokens
          push_tokens(res, current_syntax, p, text, find_results)
          -- update state if this was a start|end pattern pair
          if type(p.pattern or p.regex) == "table" then
            -- If we have a subsyntax, push that onto the subsyntax stack.
            if p.syntax then
              current_syntax, subsyntax_info, current_pattern_idx, current_level, state =
                push_subsyntax(incoming_syntax, current_level, state, p, n)
              patterns = opening_patterns(current_syntax, first_line)
            else
              current_pattern_idx = n
              state = set_subsyntax_pattern_idx(state, current_level, n)
            end
          end
          -- move cursor past this token
          i = find_results[2] + 1
          matched = true
          break
        end
      end
    end

    -- consume character if we didn't match
    if not matched then
      push_token(res, "normal", text:usub(i, i))
      i = i + 1
    end
  end

  return res, state
end

local lua_tokenizer = {
  tokenize = lua_tokenize,
  extract_subsyntaxes = lua_extract_subsyntaxes,
}

local native_cache_field = "_tokenizer_native_cache"

local function clear_native_cache_from_syntax(syn, visited)
  if type(syn) ~= "table" or visited[syn] then return end
  visited[syn] = true
  syn[native_cache_field] = nil
  for _, pattern in ipairs(syn.patterns or {}) do
    if type(pattern.syntax) == "table" then
      clear_native_cache_from_syntax(pattern.syntax, visited)
    end
  end
end


local active_tokenizer = lua_tokenizer
local using_native = false

---Enable or disable the native tokenizer backend.
---
---When enabled, tokenization is delegated to the native module. When disabled,
---the pure Lua implementation in this file is used instead.
---
---@param enabled boolean
---@return boolean enabled True when the native backend is active after the call.
function tokenizer.set_use_native(enabled)
  if enabled then
    active_tokenizer = native_tokenizer
    using_native = true
    return true
  end

  active_tokenizer = lua_tokenizer
  using_native = false
  tokenizer._tokenizer_native_arena = nil
  return false
end


---Check whether tokenization is currently using the native backend.
---
---@return boolean enabled True when the native tokenizer is active.
function tokenizer.is_using_native()
  return using_native
end


---Clear cached native syntax userdata and Lua opening-rule lists.
---
---This should be called when switching tokenizer backends so syntax tables are
---reimported on their next use. Also call it after changing syntax rules.
---
---@param root_syntax? core.syntax.syntax Optional syntax table to clear before clearing the global syntax registries.
function tokenizer.clear_native_cache(root_syntax)
  ordinary_pattern_cache = setmetatable({}, { __mode = "k" })
  compiled_patterns = setmetatable({}, { __mode = "k" })
  local visited = {}
  clear_native_cache_from_syntax(root_syntax, visited)
  clear_native_cache_from_syntax(syntax.plain_text_syntax, visited)
  for _, syn in ipairs(syntax.items) do
    clear_native_cache_from_syntax(syn, visited)
  end
  for _, doc in ipairs(core.docs or {}) do
    clear_native_cache_from_syntax(doc.syntax, visited)
  end
end


---@class core.tokenizer.options
---@field first_line? boolean Whether this is the first line of the input document.
---@field resume? table Resume information from an incomplete call on the same line.

---Tokenize a single line of text for the given syntax and state.
---
---Returns tokens in the form `{ type, text, ... }`. When the tokenizer runs
---out of time, a third return value is included with resume information that
---can be passed back into this function to continue tokenizing the same line.
---The fourth argument accepts either options or a legacy raw resume table.
---First-line context defaults to false, or to the saved context when resuming;
---an explicit options.first_line overrides it. Nested syntaxes share this context.
---
---@param incoming_syntax core.syntax.syntax The syntax to tokenize against.
---@param text string The line text to tokenize.
---@param state? string Current tokenizer state.
---@param options? core.tokenizer.options|table Options or a legacy raw resume table.
---@return string[] tokens Tokens in the form `{ type, text, ... }`.
---@return string state Updated tokenizer state.
---@return table? resume Resume data when tokenization yields before finishing.
function tokenizer.tokenize(incoming_syntax, text, state, options)
  return active_tokenizer.tokenize(incoming_syntax, text, state, options)
end


---Return the list of syntaxes active for a tokenizer state.
---
---@param base_syntax core.syntax.syntax The base syntax of the document.
---@param state string Tokenizer state previously returned by `tokenize`.
---@return core.syntax.syntax[] syntaxes Array of syntaxes starting from the innermost one.
function tokenizer.extract_subsyntaxes(base_syntax, state)
  return active_tokenizer.extract_subsyntaxes(base_syntax, state)
end

---Return native tokenizer compilation and runtime counters for a syntax.
---
---The pure Lua backend has no compiled representation, so this returns nil
---unless the native backend is active.
---@param syntax core.syntax.syntax
---@return table?
function tokenizer.get_syntax_stats(syntax)
  if not using_native or not native_tokenizer.get_syntax_stats then return nil end
  return native_tokenizer.get_syntax_stats(syntax)
end


local function token_iter(state, i)
  i = i + 2
  if i > state.tcount then return nil end
  local type, text = state.t[i], state.t[i + 1]
  if state.remaining then
    if state.remaining <= 0 then return nil end
    local first = state.col or 1
    if first > 1 or #text > state.remaining then
      text = string.sub(text, first, first + state.remaining - 1)
    end
    state.remaining = state.remaining - #text
    state.col = nil
  elseif state.col then
    text = string.sub(text, state.col)
    state.col = nil
  end
  return i, type, text
end

-- Record one byte offset per 256 token pairs as we visit them. A new
-- highlighter result owns a new index, even when a resume reuses its array.
local TOKEN_STRIDE = 512

---Find the token containing a byte column and its starting column.
---@param t string[]
---@param col integer
---@param offsets? integer[]
---@return integer index
---@return integer first
function tokenizer.find_token(t, col, offsets)
  local start, first = 1, 1
  if offsets and #offsets > 0 then
    local low, high = 1, #offsets
    while low < high do
      local mid = math.ceil((low + high) / 2)
      if offsets[mid] > col then high = mid - 1 else low = mid end
    end
    start, first = (low - 1) * TOKEN_STRIDE + 1, offsets[low]
  end
  for i = start, #t, 2 do
    if offsets and i % TOKEN_STRIDE == 1 then
      offsets[(i - 1) / TOKEN_STRIDE + 1] = first
    end
    local after = first + #t[i + 1]
    if col < after then return i, first end
    first = after
  end
  return #t + 1, first
end

---Iterator for a sequence of tokens in the form {type, token, ...},
---returning each pair of token type and token string.
---@param t string[] List of tokens in the form {type, token, ...}
---@param scol? integer First byte column in the combined tokens (inclusive).
---@param ecol? integer End byte column in the combined tokens (exclusive).
---@param offsets? integer[] Sparse byte offsets for this token list.
---@return fun(state,idx):integer,string,string iterator
---@return table state
---@return integer idx
function tokenizer.each_token(t, scol, ecol, offsets)
  local start, col = 1, nil
  if scol then
    local first
    start, first = tokenizer.find_token(t, scol, offsets)
    col = scol - first + 1
  end
  local state = {t = t, tcount = #t, col = col}
  if ecol then state.remaining = ecol - (scol or 1) end
  return token_iter, state, start - 2
end


tokenizer.set_use_native(config.native_tokenizer)


return tokenizer
