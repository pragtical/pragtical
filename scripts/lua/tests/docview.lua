local test = require "core.test"
local core = require "core"
local config = require "core.config"
local Doc = require "core.doc"
local DocView = require "core.docview"
local command = require "core.command"
local style = require "core.style"

local function make_view(text)
  local doc = Doc(nil, nil, true)
  doc.lines = { text }
  doc.cache.col_x = {}
  doc.cache.ulen = {}
  doc.highlighter:reset()

  local view = DocView(doc)
  view.position.x = 0
  view.position.y = 0
  view.size.x = 320
  view.size.y = 200
  view.indentguide_indents = {}
  view.indentguide_indent_active = {}
  return view
end

local function make_binary_view(raw_text, clean_text)
  local view = make_view(raw_text)
  view.doc.binary = true
  view.doc.clean_lines = { clean_text }
  view.doc.highlighter:reset()
  return view
end

local function with_draw_text(fn)
  local original = renderer.draw_text
  local calls = {}
  renderer.draw_text = function(font, text, x, y, color, options)
    calls[#calls + 1] = {
      text = text,
      x = x,
      y = y,
      color = color,
      options = options
    }
    return x + font:get_width(text, options)
  end

  local ok, err = pcall(fn, calls)
  renderer.draw_text = original
  if not ok then error(err, 0) end
end

local function with_draw_rect(fn)
  local original = renderer.draw_rect
  local calls = {}
  renderer.draw_rect = function(x, y, w, h, color)
    calls[#calls + 1] = {
      x = x,
      y = y,
      w = w,
      h = h,
      color = color
    }
  end

  local ok, err = pcall(fn, calls)
  renderer.draw_rect = original
  if not ok then error(err, 0) end
end

local function scan_x_offset_col(view, line, x)
  local line_text = view.doc.lines[line]
  local line_len = #line_text
  local xo, pxo, last_col = 0, 0, 0
  for col in utf8extra.next, line_text do
    pxo = xo
    xo = view:get_col_x_offset(line, col)
    if xo >= x or col >= line_len then
      local w = xo - pxo
      return (xo - x > w / 2) and last_col or col
    end
    last_col = col
  end
  return line_len
end

test.describe("docview caret deadlines", function()
  test.before_each(function(c)
    c.active, c.redraw = core.active_view, core.redraw
    c.start, c.timer = core.blink_start, core.blink_timer
    c.threads, c.background = core.threads, core.background_threads
    c.disabled, c.period = config.disable_blink, config.blink_period
    c.clock, c.focus, c.request = system.get_time, system.window_has_focus, core.request_update
    core.threads, core.background_threads = {}, 0
    core.blink_start, core.blink_timer = 100, 100
    config.disable_blink, config.blink_period = false, 1.2
    c.focused, c.delays = true, {}
    system.get_time = function() return 100.1 end
    system.window_has_focus = function() return c.focused end
    core.request_update = function(delay) c.delays[#c.delays + 1] = delay end
    c.view = make_view("caret\n")
    c.view.last_line1, c.view.last_line2 = 1, 1
    c.view.last_col1, c.view.last_col2 = 1, 1
    core.active_view = c.view
  end)

  test.after_each(function(c)
    core.active_view, core.redraw = c.active, c.redraw
    core.blink_start, core.blink_timer = c.start, c.timer
    core.threads, core.background_threads = c.threads, c.background
    config.disable_blink, config.blink_period = c.disabled, c.period
    system.get_time, system.window_has_focus, core.request_update = c.clock, c.focus, c.request
  end)

  test.test("schedules the active caret's next blink", function(c)
    c.view:update()
    test.equal(#c.delays, 1)
    test.near(c.delays[1], 0.5, 1e-8)
  end)

  test.test("does not schedule disabled caret blinking", function(c)
    config.disable_blink = true
    c.view:update()
    test.equal(#c.delays, 0)
  end)

  test.test("does not wake for inactive, unfocused or dragged carets", function(c)
    core.active_view = c.active
    c.view:update()
    core.active_view, c.focused = c.view, false
    c.view:update()
    c.focused, c.view.mouse_selecting = true, true
    c.view:update()
    test.equal(#c.delays, 0)
  end)
end)

test.describe("docview", function()
  test.test("horizontal scrolling is bounded by visible text and shrinks after edits", function()
    local view = make_view("short\n")
    local doc = view.doc
    local text = ("\téx"):rep(40)
    doc:insert(1, 1, ("a\n"):rep(100) .. text)
    view.scroll.to.x = 100000
    view:clamp_scroll_position()
    test.equal(view.scroll.to.x, 0)

    view:scroll_to_line(101, false, true)
    view:update_scrollbar()
    local _, _, reserve = view.v_scrollbar:get_track_rect()
    local width = view:get_col_x_offset(101, #doc.lines[101])
    local limit = width + view:get_gutter_width() + style.padding.x + reserve - view.size.x
    local x, y, w, h = view.h_scrollbar:get_thumb_rect()
    test.ok(w > 0 and h > 0)
    test.ok(view:on_mouse_pressed("left", x + w / 2, y + h / 2, 1))
    view:on_mouse_moved(view.size.x, y + h / 2, view.size.x - x, 0)
    view:on_mouse_released("left", view.size.x, y + h / 2)
    test.near(view.scroll.to.x, limit)
    view.scroll.x = limit
    doc:remove(101, 1, 101, #text + 1)
    view:update_scrollbar()
    test.equal(view.scroll.x, 0)
    test.equal(view.scroll.to.x, 0)
  end)

  test.test("scrollbar sizing does not tokenize or measure an entire huge line", function()
    local text = ("W"):rep(100000)
    local view = make_view(text .. "\n")
    view.doc.highlighter.get_line = function() error("unexpected tokenization") end
    view.get_col_x_offset = function() error("unexpected measurement") end
    local width = view:get_h_scrollable_size()
    local padding = view:get_gutter_width() + style.padding.x
    test.near(width, view:get_font():get_width("W") * #text + padding)
    test.equal(view:get_h_scrollable_size(), width)
  end)

  test.test("a clipped long line refines its width without losing the end", function()
    local text = ("é"):rep(3000) .. ("W"):rep(6000) .. "\tend"
    local view = make_view(text .. "\n")
    view:update_scrollbar()
    local function draw()
      with_draw_text(function()
        view:draw_line_text(1, view:get_line_screen_position(1))
      end)
      view:update_scrollbar()
    end
    draw()
    local width = view:get_font():get_width(text)
    test.near(view:get_col_x_offset(1, #text + 1), width)
    view:scroll_to_make_visible(1, #text + 1, true)
    draw()
    test.near(view:get_h_scrollable_size(), width + view:get_gutter_width() + style.padding.x)
    local x = view:get_line_screen_position(1, #text + 1)
    test.ok(x >= view:get_gutter_width() and x < view.size.x)
    view.doc:on_close()
  end)

  test.test("an offscreen caret jump survives clamping in a narrower viewport", function()
    local view = make_view("a\n")
    view.doc:insert(1, 1, ("a\n"):rep(100) .. ("W"):rep(1000))
    view:scroll_to_make_visible(101, 950)
    for _ = 1, 100 do view:update() end
    local x, y = view:get_line_screen_position(101, 950)
    test.ok(x >= view:get_gutter_width() and x < view.size.x)
    test.ok(y >= 0 and y < view.size.y)
    view:scroll_to_line(1, false, true)
    local scroll = view.scroll.x
    view:update_scrollbar()
    test.equal(view.scroll.x, scroll)
    view.scroll.x, view.scroll.to.x = 0, 0
    view:update_scrollbar()
    test.equal(select(4, view.h_scrollbar:get_track_rect()), 0)
  end)

  test.test("visible selections keep their indices and ranges crossing the viewport", function()
    local view = make_view("a\n")
    for i = 2, 10 do view.doc.lines[i] = "b\n" end
    view.doc:set_selection(1, 1)
    view.doc:add_selection(8, 1, 3, 1)
    view.doc:add_selection(10, 1)
    view.draw_selection_iter = view:visible_selection_iterator(5, 6)
    local visible = {}
    for idx, line, _, anchor in view:get_draw_selections(true) do
      visible[#visible + 1] = { idx, line, anchor }
    end
    test.same(visible, { { 2, 3, 8 } })
    local count = 0
    function view.v_scrollbar:draw_marker(_, _, _, kind)
      if kind == "caret" then count = count + 1 end
    end
    view:draw_scrollbar_markers(view.v_scrollbar)
    test.equal(count, 3)
    view.doc:on_close()
  end)

  test.test("scrollbar markers follow wraps, folds and the active end of each selection", function()
    local view = make_view("abcdef\n")
    view.doc.lines = { "abcdef\n", "hidden\n", "tail\n" }
    function view:get_line_wraps(line) if line == 1 then return { 1, 4 } end end
    function view:get_hidden_lines() return { [2] = true } end
    view.doc:set_selection(1, 5, 1, 2)
    view.doc:add_selection(3, 1)
    local marks, lh, pad = {}, view:get_line_height(), style.padding.y
    local bar = view.v_scrollbar
    function bar:draw_marker(start, finish, color, kind)
      if kind == "caret" then test.equal(color, style.caret) end
      if kind == "selection" then test.equal(color, style.selection) end
      marks[#marks + 1] = { start, finish, kind }
    end
    view:draw_scrollbar_markers(bar)
    view:draw_line_marker(bar, 2, style.error)
    view:draw_line_marker(bar, 2, style.warn, 3)
    test.same(marks, {
      { pad, pad + 2 * lh, "selection" },
      { pad + 1.5 * lh, pad + 1.5 * lh, "caret" },
      { pad + 2.5 * lh, pad + 2.5 * lh, "caret" },
      { pad + 2 * lh, pad + 3 * lh }
    })
    view.doc:on_close()
  end)

  test.test("scrollbars merge overlapping markers per draw and clip both axes", function()
    local view = make_view("line\n")
    view.v_scrollbar:set_size(10, 20, 300, 200, 1000)
    view.h_scrollbar:set_size(10, 20, 300, 200, 1000)
    local extra = true
    function view:draw_scrollbar_markers(bar)
      bar:draw_marker(999, 1000, style.error)
      if extra then bar:draw_marker(950, 1000, style.error) end
    end
    with_draw_rect(function(calls)
      view:draw_scrollbar()
      test.equal(#calls, 4)
      test.near(calls[2].y + calls[2].h, 220)
      test.near(calls[4].x + calls[4].w, 310)
      extra = false
      view:draw_scrollbar()
      test.equal(#calls, 8)
      test.ok(calls[6].h < calls[2].h)
      test.ok(calls[8].w < calls[4].w)
    end)
    view.doc:on_close()
  end)

  test.test("caret widths and mouse hits measure complete graphemes", function()
    for _, prefix in ipairs { "", string.rep("x", 600) } do
      local view = make_view(prefix .. "☺️ ☹️ ☠️\n")
      local font = view:get_font()
      local col = #prefix + 1
      local x = font:get_width(prefix)
      for _, cluster in ipairs { "☺️", " ", "☹️", " ", "☠️" } do
        local after = col + #cluster
        local width = font:get_width(cluster, { tab_offset = x })
        test.near(view:get_col_x_offset(1, col), x)
        test.near(view:get_col_x_offset(1, after), x + width)
        if width > 0 then
          test.equal(view:get_x_offset_col(1, x + width * 0.25), col)
          test.equal(view:get_x_offset_col(1, x + width * 0.75), after)
        end
        if #cluster > 1 then
          test.near(view:get_col_x_offset(1, after - 1), x)
        end
        col, x = after, x + width
      end
      view.doc:on_close()
    end
  end)

  test.test("ensure_line_visible returns the requested line by default", function()
    local view = make_view("line\n")

    test.equal(view:ensure_line_visible(1), 1)
  end)

  test.test("plain documents use identity visual lines", function()
    local doc = Doc(nil, nil, true)
    doc.lines = {
      "one\n",
      "two\n",
      "three\n"
    }
    doc.cache.col_x = {}
    doc.cache.ulen = {}
    doc.highlighter:reset()

    local view = DocView(doc)
    view:rebuild_visual_lines()

    test.ok(view:get_visual_lines().identity)
    test.equal(view:visual_line_count(), 3)
    test.equal(view:visual_position_from_row(2), 2)
    test.equal(view:visual_row_from_position(3, 1), 3)
    local row, row_count = view:visual_rows_for_line(2)
    test.equal(row, 2)
    test.equal(row_count, 1)
    test.ok(view:is_line_visible(3))
  end)

  test.test("visual line rebuild keeps rows before invalidated line", function()
    local doc = Doc(nil, nil, true)
    doc.lines = {
      "one\n",
      "two\n",
      "three\n",
      "four\n"
    }
    doc.cache.col_x = {}
    doc.cache.ulen = {}
    doc.highlighter:reset()

    local view = DocView(doc)
    view:rebuild_visual_lines()

    local queried = {}
    view.get_line_wraps = function(_, line)
      queried[line] = true
      return nil
    end

    view:invalidate_visual_lines(3)
    view:get_visual_lines()

    test.is_nil(queried[1])
    test.is_nil(queried[2])
    test.ok(queried[3])
    test.ok(queried[4])
  end)

  test.test("vertical movement follows visual rows", function()
    local doc = Doc(nil, nil, true)
    doc.lines = {
      "one\n",
      "two wrapped\n",
      "hidden\n",
      "four\n"
    }
    doc.cache.col_x = {}
    doc.cache.ulen = {}
    doc.highlighter:reset()

    local view = DocView(doc)
    view.position.x = 0
    view.position.y = 0
    view.size.x = 320
    view.size.y = 200
    view.last_x_offset = { line = 1, col = 1, offset = 0 }
    view.get_hidden_lines = function()
      return { [3] = true }
    end
    view.get_line_wraps = function(_, line)
      return line == 2 and { 1, 5 } or nil
    end
    view.get_visual_line_col_from_x = function(_, row)
      local _, col = view:visual_position_from_row(row)
      return col
    end
    view:invalidate_visual_lines()

    local line, col = DocView.translate.next_line(doc, 1, 1, view)
    test.equal(line, 2)
    test.equal(col, 1)

    line, col = DocView.translate.next_line(doc, line, col, view)
    test.equal(line, 2)
    test.equal(col, 5)

    line, col = DocView.translate.next_line(doc, line, col, view)
    test.equal(line, 4)
    test.equal(col, 1)

    line, col = DocView.translate.previous_line(doc, line, col, view)
    test.equal(line, 2)
    test.equal(col, 5)
  end)

  test.test("draw_line_body uses search colors for search selections", function()
    local view = make_view("aaaa search\n")
    local col1 = view.doc.lines[1]:find("search", 1, true)
    local col2 = col1 + #"search"
    view.doc:set_selection(1, col1, 1, col2)
    view.doc:add_search_selection(1, col1, 1, col2)

    local x, y = view:get_line_screen_position(1)

    with_draw_text(function(text_calls)
      with_draw_rect(function(rect_calls)
        view:draw_line_body(1, x, y)

        local expected_rect_color = style.search_selection or style.caret
        local found_rect = false
        for _, call in ipairs(rect_calls) do
          if call.color == expected_rect_color then
            found_rect = true
            break
          end
        end
        test.ok(found_rect)

        local expected_text_color = style.search_selection_text or style.background
        local found_text = false
        for _, call in ipairs(text_calls) do
          if call.color == expected_text_color then
            found_text = true
            break
          end
        end
        test.ok(found_text)
      end)
    end)
  end)

  test.test("draw skips stale visual rows without backing document lines", function()
    local view = make_view("one\n")
    view.size.y = view:get_line_height() * 2
    view.visual_line_count = function() return 2 end
    view.visual_position_from_row = function(_, row)
      return row
    end

    local invalid_gutter = false
    local invalid_body = false
    view.draw_line_gutter = function(_, line)
      if line == 2 then invalid_gutter = true end
    end
    view.draw_line_body = function(_, line)
      if line == 2 then invalid_body = true end
      return view:get_line_height()
    end

    local push_clip_rect = core.push_clip_rect
    local pop_clip_rect = core.pop_clip_rect
    core.push_clip_rect = function() end
    core.pop_clip_rect = function() end

    local ok, err = pcall(function()
      with_draw_rect(function()
        view:draw()
      end)
    end)
    core.push_clip_rect = push_clip_rect
    core.pop_clip_rect = pop_clip_rect
    if not ok then error(err, 0) end

    test.equal(invalid_gutter, false)
    test.equal(invalid_body, false)
  end)

  test.test("draw_line_text slices long lines to the visible range", function()
    local line = string.rep("var a = 1; ", 2000)
    local view = make_view(line)
    local x, y = view:get_line_screen_position(1)

    with_draw_text(function(calls)
      view:draw_line_text(1, x, y)

      local bytes = 0
      for _, call in ipairs(calls) do
        bytes = bytes + #call.text
      end

      test.ok(bytes > 0)
      test.ok(bytes < #line / 2, string.format("drew too many bytes: %d of %d", bytes, #line))
      test.equal(calls[1].options.tab_offset, calls[1].x - x)
    end)
  end)

  test.test("long-line search highlights are clipped at both ends", function()
    local prefix = ("a"):rep(12000)
    local view = make_view(prefix .. "café" .. ("b"):rep(12000) .. "\n")
    local first, after = #prefix + 1, #prefix + 1 + #"café"
    view.doc:set_selection(1, first, 1, after)
    view.doc:add_search_selection(1, first, 1, after)
    view.scroll.x = view:get_col_x_offset(1, first) - 20
    local x, y = view:get_line_screen_position(1)
    with_draw_text(function(calls)
      view:draw_line_text(1, x, y)
      local bytes, hit = 0, ""
      for _, call in ipairs(calls) do
        bytes = bytes + #call.text
        if call.color == (style.search_selection_text or style.background) then
          hit = hit .. call.text
        end
      end
      test.equal(hit, "café")
      test.ok(bytes < #prefix)
    end)
    view.doc:on_close()
  end)

  test.test("draw_line_text slices from the correct syntax token", function()
    local first = string.rep("a", 2000)
    local second = string.rep("b", 8000)
    local view = make_view(first .. second)
    view.scroll.x = view:get_font():get_width(string.rep("W", 5000))
    view.doc.highlighter.get_line = function()
      return { tokens = { "keyword", first, "normal", second } }
    end
    local x, y = view:get_line_screen_position(1)

    with_draw_text(function(calls)
      view:draw_line_text(1, x, y)
      test.ok(#calls > 0)
      test.equal(calls[1].text:sub(1, 1), "b")
    end)
  end)

  test.test("draw_line_text slices binary lines using cleaned utf8 text", function()
    local clean = string.rep("a", 2500) .. "TAIL\n"
    local raw = string.rep("\255", 100) .. "\n"
    local view = make_binary_view(raw, clean)
    view.size.x = 480
    local end_x = view:get_col_x_offset(1, #clean + 1)
    view.scroll.x = math.max(0, end_x - view.size.x + view:get_gutter_width())
    local x, y = view:get_line_screen_position(1)

    with_draw_text(function(calls)
      view:draw_line_text(1, x, y)

      local rendered = {}
      for _, call in ipairs(calls) do
        rendered[#rendered + 1] = call.text
      end
      test.ok(table.concat(rendered):find("TAIL", 1, true) ~= nil)
    end)
  end)

  test.test("get_col_x_offset resumes cached long lines at token boundaries", function()
    local first = string.rep("a", 600)
    local second = string.rep("b", 600)
    local view = make_view(first .. second)
    view.doc.highlighter.get_line = function()
      return { tokens = { "keyword", first, "normal", second } }
    end

    local font = view:get_font()
    local first_width = font:get_width(first, { tab_offset = 0 })
    local expected = first_width + font:get_width(second:sub(1, 299), { tab_offset = first_width })
    view.doc.cache.col_x[1] = { [601] = first_width }

    test.equal(view:get_col_x_offset(1, 900), expected)
  end)

  test.test("long-line offsets survive edits near tabs and combining characters", function()
    local view = make_view((("x"):rep(511) .. "é\té"):rep(12) .. "\n")
    local doc, font = view.doc, view:get_font()
    local function check()
      local line = doc.lines[1]
      for _, col in ipairs { #line, 512, 1034, #line - 2 } do
        local start = doc:get_grapheme_bounds(1, col)
        local expected = font:get_width(line:sub(1, start - 1), { tab_offset = 0 })
        test.near(view:get_col_x_offset(1, col), expected)
      end
    end
    check()
    doc:insert(1, 1035, "\t")
    check()
    doc:remove(1, 300, 1, 450)
    doc.highlighter:update_notify(1, 0)
    check()
    doc:undo()
    check()
    doc:on_close()
  end)

  test.test("get_x_offset_col keeps long-line scan behavior", function()
    local line = string.rep("abc def ", 100)
    local view = make_view(line)
    local width = view:get_col_x_offset(1, #line)

    for i = 0, 10 do
      local x = width * (i / 10)
      test.equal(view:get_x_offset_col(1, x), scan_x_offset_col(view, 1, x))
    end
  end)
end)

test.describe("docview centering", function()
  local function make_tall_view(line_count)
    local doc = Doc(nil, nil, true)
    local lines = {}
    for i = 1, line_count do
      lines[i] = string.format("line %d with some text to wrap\n", i)
    end
    doc.lines = lines
    doc.cache.col_x = {}
    doc.cache.ulen = {}
    doc.highlighter:reset()

    local view = DocView(doc)
    view.position.x = 0
    view.position.y = 0
    view.size.x = 320
    view.size.y = 200
    view.indentguide_indents = {}
    view.indentguide_indent_active = {}
    return view
  end

  -- Distance in pixels between the middle of the visual row containing
  -- (line, col) and the middle of the visible area (above the h-scrollbar).
  local function center_error(view, line, col)
    local _, y = view:get_line_screen_position(line, col)
    local _, _, _, scroll_h = view.h_scrollbar:get_track_rect()
    local row_center = y + view:get_line_height() / 2
    local view_center = view.position.y + (view.size.y - scroll_h) / 2
    return math.abs(row_center - view_center)
  end

  test.test("scroll_to_line centers the middle of the line", function()
    local view = make_tall_view(200)
    view.size.x = 120
    view:update_scrollbar()
    test.ok(select(4, view.h_scrollbar:get_track_rect()) > 0)
    view:scroll_to_line(100, false, true)
    test.ok(center_error(view, 100) <= 1)
  end)

  test.test("line markers stay centered on a minimum-size thumb throughout the file", function()
    local view = make_tall_view(1000)
    -- The thumb spans the full height. Keep the horizontal track out of it.
    view.size.x = 800
    local bar = view.v_scrollbar
    bar.minimum_thumb_size = 40
    for _, line in ipairs { 50, 500, 950 } do
      view.doc:set_selection(line, 1)
      view:scroll_to_line(line, false, true)
      view:update_scrollbar()
      local _, y, _, h = bar:get_thumb_rect()
      with_draw_rect(function(calls)
        bar:draw(view)
        local caret = calls[#calls]
        test.near(caret.y + caret.h / 2, y + h / 2)
        view:draw_line_marker(bar, line, style.error)
        local mark = calls[#calls]
        test.near(mark.y + mark.h / 2, y + h / 2)
      end)
    end
    view.doc:on_close()
  end)

  test.test("scroll_to_line centers the wrapped row containing col", function()
    local view = make_tall_view(200)
    view.get_line_wraps = function(_, line)
      return line == 100 and { 1, 6, 11, 16 } or nil
    end
    view:invalidate_visual_lines()

    view:scroll_to_line(100, false, true, 17)
    test.ok(center_error(view, 100, 17) <= 1)
    -- the first row of the line ends up well above center
    test.ok(center_error(view, 100, 1) >= view:get_line_height() * 2)
  end)

  test.test("doc:center-cursor centers the caret, not the selection start", function()
    local view = make_tall_view(200)
    view.get_line_wraps = function(_, line)
      return line == 100 and { 1, 6, 11, 16 } or nil
    end
    view:invalidate_visual_lines()
    -- caret at (100, 17), anchor at (20, 1): selection extended downward
    view.doc:set_selection(100, 17, 20, 1)

    command.map["doc:center-cursor"].perform(view)
    view.scroll.y = view.scroll.to.y
    test.ok(center_error(view, 100, 17) <= 1)
  end)
end)
