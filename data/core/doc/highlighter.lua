local core = require "core"
local common = require "core.common"
local tokenizer = require "core.tokenizer"
local Object = require "core.object"


local Highlighter = Object:extend()

function Highlighter:__tostring() return "Highlighter" end

function Highlighter:new(doc)
  self.doc = doc
  self.running = false
  self:reset()
end

-- init incremental syntax highlighting
function Highlighter:start()
  if self.running then return end
  self.running = true
  core.add_thread(function()
    local views = #core.get_views_referencing_doc(self.doc)
    while self.first_invalid_line <= self.max_wanted_line do
      if not self.doc then return end
      -- Check the budget between lines. Long lines can also yield a resume.
      local deadline = system.get_time() + math.min(core.co_max_time / 2, 0.002)
      local last, line
      local retokenized_from
      for i = self.first_invalid_line, self.max_wanted_line do
        last = i
        local state = (i > 1) and self.lines[i - 1].state
        line = self.lines[i]
        if line and line.resume and (
          line.first_line ~= (i == 1) or line.init_state ~= state
          or line.text ~= self.doc:get_utf8_line(i)
        ) then
          -- Reset the progress if no longer valid
          line.resume = nil
        end
        if not (
          line and line.first_line == (i == 1) and line.init_state == state
          and line.text == self.doc:get_utf8_line(i) and not line.resume
        ) then
          -- Only previously requested lines can have provisional colors on screen.
          if line then core.redraw = true end
          local resume = line and line.resume
          line = self:tokenize_line(i, state, resume)
          self.lines[i] = line
          -- Notify plugins only on the first and last pass over a long line.
          if not resume or not line.resume then
            retokenized_from = retokenized_from or i
          end
          if line.resume then break end
        elseif retokenized_from then
          self:update_notify(retokenized_from, i - retokenized_from - 1)
          retokenized_from = nil
        end
        if system.get_time() >= deadline then break end
      end

      self.first_invalid_line = line.resume and last or last + 1
      if retokenized_from then
        self:update_notify(retokenized_from, last - retokenized_from)
      end
      if self.first_invalid_line > self.max_wanted_line then break end
      coroutine.yield(0)
      -- Threads run before event dispatch. Give queued input a turn first.
      if system.has_pending_events() then coroutine.yield(0) end

      -- stop tokenizer if the doc was originally referenced by a docview
      -- but it was closed, helps when closing files that have huge lines
      -- and tokenization is taking a long time
      if views > 0 and #core.get_views_referencing_doc(self.doc) == 0 then
        break
      end
    end
    core.redraw = true
    self.max_wanted_line = 0
    self.running = false
  end, self)
end

local function set_max_wanted_lines(self, amount)
  self.max_wanted_line = amount
  if self.first_invalid_line <= self.max_wanted_line then
    self:start()
  end
end


function Highlighter:reset()
  self.lines = {}
  self:soft_reset()
end

function Highlighter:soft_reset()
  for i=1,#self.lines do
    self.lines[i] = false
  end
  self.first_invalid_line = 1
  self.max_wanted_line = 0
end

function Highlighter:invalidate(idx)
  self.first_invalid_line = math.min(self.first_invalid_line, idx)
  set_max_wanted_lines(self, math.min(self.max_wanted_line, #self.doc.lines))
end

function Highlighter:insert_notify(line, n)
  self:invalidate(line)
  if n == 0 then return end
  local blanks = { }
  for i = 1, n do
    blanks[i] = false
  end
  common.splice(self.lines, line, 0, blanks)
end

function Highlighter:remove_notify(line, n)
  self:invalidate(line)
  if n == 0 then return end
  common.splice(self.lines, line, n)
end

function Highlighter:update_notify(line, n)
  -- plugins can hook here to be notified that lines have been retokenized
  -- Grapheme boundaries depend on text, not syntax tokens or their fonts.
  self.doc:clear_cache(line, n, true)
end


function Highlighter:tokenize_line(idx, state, resume)
  local text = self.doc:get_utf8_line(idx)
  local tokens, next_state, next_resume = tokenizer.tokenize(
    self.doc.syntax, text, state,
    resume or (idx == 1 and { first_line = true } or nil)
  )
  return {
    init_state = state, first_line = idx == 1, text = text,
    tokens = tokens, state = next_state, resume = next_resume
  }
end


function Highlighter:get_line(idx)
  if not self.doc then return {text="", tokens={"normal", ""}} end
  local line = self.lines[idx]
  if not line or line.first_line ~= (idx == 1)
    or line.text ~= self.doc:get_utf8_line(idx) then
    local prev = self.lines[idx - 1]
    line = self:tokenize_line(idx, prev and prev.state)
    self.lines[idx] = line
    self:update_notify(idx, 0)
  end
  set_max_wanted_lines(self, math.max(self.max_wanted_line, idx))
  return line
end


local function token_offsets(line, col)
  if not col or col <= 256 or #line.tokens <= 512 then return end
  -- Plugins may replace the token list on an existing line.
  if not line.token_offsets or line.token_offsets.tokens ~= line.tokens then
    line.token_offsets = { 1, tokens = line.tokens }
  end
  return line.token_offsets
end


---Locate a token for sequential scanning in either direction.
---@param idx integer Line number
---@param col integer Byte column
---@return integer index Type index in the token array, or one past the end
---@return integer first Starting byte column
---@return string[] tokens
function Highlighter:get_token_position(idx, col)
  local line = self:get_line(idx)
  local i, first = tokenizer.find_token(line.tokens, col, token_offsets(line, col))
  return i, first, line.tokens
end


function Highlighter:each_token(idx, scol, ecol)
  local line = self:get_line(idx)
  return tokenizer.each_token(line.tokens, scol, ecol, token_offsets(line, scol))
end

return Highlighter
