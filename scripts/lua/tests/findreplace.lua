local test = require "core.test"
local core = require "core"
local command = require "core.command"
local config = require "core.config"
local Doc = require "core.doc"
local DocView = require "core.docview"
require "core.commands.findreplace"

test.describe("select all occurrences", function()
  test.before_each(function(ctx)
    ctx.previous_view = core.active_view
    ctx.previous_no_case = config.select_add_next_no_case
    config.select_add_next_no_case = false
    ctx.doc = Doc(nil, nil, true)
    core.active_view = DocView(ctx.doc)
  end)

  test.after_each(function(ctx)
    core.active_view = ctx.previous_view
    config.select_add_next_no_case = ctx.previous_no_case
    ctx.doc:on_close()
  end)

  test.test("keeps existing directions and the wrapped active selection", function(ctx)
    local doc = ctx.doc
    doc.lines = { "xx yy xx\n", "xx xx\n" }
    doc:set_selection(1, 7, 1, 9)
    doc:add_selection(2, 6, 2, 4)

    for _ = 1, 2 do
      test.ok(command.perform("find-replace:select-add-all"))
      test.same(doc.selections, {
        1, 3, 1, 1,  1, 7, 1, 9,
        2, 3, 2, 1,  2, 6, 2, 4
      })
      test.equal(doc.last_selection, 3)
    end
  end)

  test.test("skips matches that overlap the original selection", function(ctx)
    local doc = ctx.doc
    doc.lines = { "xxxxx\n" }
    doc:set_selection(1, 4, 1, 2)
    test.ok(command.perform("find-replace:select-add-all"))
    test.same(doc.selections, { 1, 4, 1, 2,  1, 6, 1, 4 })
    test.equal(doc.last_selection, 2)
  end)

  test.test("selects adjacent matches without rescanning selections per hit", function(ctx)
    local doc = ctx.doc
    config.select_add_next_no_case = true
    for i = 1, 500 do doc.lines[i] = "SQLITEsqLite\n" end
    doc:set_selection(1, 7, 1, 1)
    local scans = 0
    function doc:get_selections(...)
      scans = scans + 1
      return Doc.get_selections(self, ...)
    end

    test.ok(command.perform("find-replace:select-add-all"))
    test.ok(scans < 10)
    test.equal(#doc.selections / 4, 1000)
    test.equal(doc.last_selection, 1000)
    test.same({ doc:get_selection() }, { 500, 13, 500, 7 })
    test.ok(doc:is_search_selection(500, 7, 500, 13))
  end)
end)
