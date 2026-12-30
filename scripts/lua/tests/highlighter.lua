local test = require "core.test"
local core = require "core"
local Doc = require "core.doc"
local tokenizer = require "core.tokenizer"

local function drain(context)
  for _, thread in ipairs(context.threads) do
    while coroutine.status(thread) ~= "dead" do
      local ok, err = coroutine.resume(thread)
      assert(ok, err)
    end
  end
end

for _, native in ipairs { false, true } do
  test.describe("highlighter first_line native=" .. tostring(native), function()
    test.before_each(function(context)
      context.native = tokenizer.is_using_native()
      context.add_thread = core.add_thread
      context.max_time = core.co_max_time
      context.redraw = core.redraw
      context.threads = {}
      core.add_thread = function(fn)
        context.threads[#context.threads + 1] = coroutine.create(fn)
      end
      tokenizer.set_use_native(native)
      local doc = Doc(nil, nil, true)
      context.doc = doc
      doc.lines = { "head\n", "head\n", "tail\n" }
      doc.syntax = { patterns = {
        { pattern = "head", first_line = true, type = "keyword" },
        { pattern = "%a+", type = "symbol" },
      }, symbols = {} }
    end)

    test.after_each(function(context)
      context.doc:on_close()
      core.add_thread = context.add_thread
      core.redraw = context.redraw
      core.co_max_time = context.max_time
      tokenizer.set_use_native(context.native)
    end)

    for _, background in ipairs { false, true } do
      test.test("insertion, deletion and undo update cached eligibility, background=" .. tostring(background), function(context)
        local doc = context.doc
        local highlighter = doc.highlighter
        for i = 1, #doc.lines do highlighter:get_line(i) end
        drain(context)
        test.equal(highlighter:get_line(1).tokens[1], "keyword")
        local later = highlighter.lines[2]

        local function refresh()
          if background then
            highlighter.max_wanted_line = #doc.lines
            highlighter:start()
            drain(context)
          end
        end

        doc:insert(1, 1, "\n")
        refresh()
        test.equal(highlighter:get_line(2).tokens[1], "symbol")
        test.equal(highlighter.lines[3], later)
        doc:undo()
        refresh()
        test.equal(highlighter:get_line(1).tokens[1], "keyword")
        doc:clear_undo_redo()
        doc:remove(1, 1, 2, 1)
        refresh()
        test.equal(highlighter:get_line(1).tokens[1], "keyword")
        doc:undo()
        refresh()
        test.equal(highlighter:get_line(2).tokens[1], "symbol")
      end)
    end

    test.test("edits between batches correct a provisional highlight", function(context)
      local doc = context.doc
      doc.syntax = { patterns = {
        { pattern = { "/%*", "%*/" }, type = "comment" },
        { pattern = "%a+", type = "symbol" },
      }, symbols = {} }
      local highlighter = doc.highlighter
      test.equal(highlighter:get_line(3).tokens[1], "symbol")
      core.co_max_time = 0 -- yield after the first short line
      assert(coroutine.resume(context.threads[1]))
      test.equal(highlighter.first_invalid_line, 2)
      doc:insert(1, 1, "/*")
      core.co_max_time = context.max_time
      drain(context)
      test.equal(highlighter:get_line(3).tokens[1], "comment")
      test.equal(highlighter.first_invalid_line, 4)
    end)

    test.test("background discards a moved first-line resume", function(context)
      local doc = context.doc
      local highlighter = doc.highlighter
      doc.lines[1] = string.rep("head", 100) .. "\n"
      -- Force both backends to yield independently of clock resolution.
      core.co_max_time = -1
      highlighter:get_line(1)
      test.type(highlighter.lines[1].resume, "table")
      core.co_max_time = context.max_time
      doc:insert(1, 1, "\n")
      highlighter.max_wanted_line = #doc.lines
      drain(context)
      test.equal(highlighter:get_line(2).tokens[1], "symbol")
      test.is_nil(highlighter.lines[2].resume)
    end)
  end)
end

test.test("token lookups seek in both directions and follow replacement tokens", function()
  local doc = Doc(nil, nil, true)
  local highlighter = doc.highlighter
  local line = { tokens = {} }
  function highlighter:get_line() return line end
  for _, word in ipairs { "é", "abc" } do
    local tokens = {}
    for i = 1, 1024 do
      tokens[2*i - 1], tokens[2*i] = tostring(i), word
    end
    line.tokens = tokens
    for _, n in ipairs { 1023, 257, 512, 1 } do
      local col = (n - 1) * #word + 1
      local index, first = highlighter:get_token_position(1, col + 1)
      test.equal(index, n * 2 - 1)
      test.equal(first, col)
      local text = ""
      for _, kind, part in highlighter:each_token(1, col, col + #word * 2) do
        text = text .. kind .. part
      end
      test.equal(text, n .. word .. (n + 1) .. word)
    end
  end
  doc:on_close()
end)
