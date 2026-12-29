local common = require "core.common"
local core = require "core"
local command = require "core.command"
local config = require "core.config"
local keymap = require "core.keymap"
local style = require "core.style"
local test = require "core.test"
local DocView = require "core.docview"
local MarkdownView = require "core.markdownview"

local temp_root
local project_temp_root

local function write_file(path, content)
  local file, err = io.open(path, "wb")
  test.not_nil(file, err)
  file:write(content)
  file:close()
end

local function path_belongs_to_root(path, root)
  if not (path and root) then
    return false
  end
  path = common.normalize_path(path)
  root = common.normalize_path(root)
  return path == root or common.path_belongs_to(path, root)
end

local function path_is_in_test_roots(context, path)
  return path and (
    path_belongs_to_root(path, context.temp_root)
    or path_belongs_to_root(path, context.project_temp_root)
  )
end

local function close_test_views_and_docs(context)
  local views = core.root_view.root_node:get_children()
  for i = #views, 1, -1 do
    local view = views[i]
    local path = view.path or (view.doc and view.doc.abs_filename)
    if path_is_in_test_roots(context, path) then
      local node = core.root_view.root_node:get_node_for_view(view)
      if node then
        if view:extends(DocView) and view.doc:is_dirty() then
          view.doc:clean()
        end
        node:remove_view(core.root_view.root_node, view)
      end
    end
  end

  for i = #core.docs, 1, -1 do
    local doc = core.docs[i]
    if path_is_in_test_roots(context, doc.abs_filename) then
      table.remove(core.docs, i)
      doc:on_close()
    end
  end
end

local function remove_test_path(path)
  local ok, err
  for _ = 1, 20 do
    if not system.get_file_info(path) then
      return true
    end
    collectgarbage("collect")
    ok, err = common.rm(path, true)
    if ok or not system.get_file_info(path) then
      return true
    end
    system.sleep(0.05)
  end
  return false, err
end

local function run_core_threads_until(predicate, timeout)
  local deadline = system.get_time() + (timeout or 1)
  while not predicate() and system.get_time() < deadline do
    if coroutine.isyieldable() then
      coroutine.yield(0)
    else
      core.step(system.get_time())
    end
    system.sleep(0.001)
  end
  test.ok(predicate(), "timed out waiting for core thread")
end

test.describe("markdownview", function()
  test.before_each(function(context)
    context.cwd = system.getcwd()
    temp_root = USERDIR
      .. PATHSEP .. "markdownview-tests-"
      .. system.get_process_id() .. "-"
      .. math.floor(system.get_time() * 1000000)
    local ok, err = common.mkdirp(temp_root)
    test.ok(ok, err)
    context.temp_root = temp_root

    project_temp_root = core.root_project().path
      .. PATHSEP .. "markdownview-tests-"
      .. system.get_process_id() .. "-"
      .. math.floor(system.get_time() * 1000000)
    ok, err = common.mkdirp(project_temp_root)
    test.ok(ok, err)
    context.project_temp_root = project_temp_root
  end)

  test.after_each(function(context)
    close_test_views_and_docs(context)
    system.chdir(context.cwd)
    if PLATFORM ~= "Windows" then
      if context.temp_root and system.get_file_info(context.temp_root) then
        local ok, err = remove_test_path(context.temp_root)
        test.ok(ok, err)
      end
      if context.project_temp_root and system.get_file_info(context.project_temp_root) then
        local ok, err = remove_test_path(context.project_temp_root)
        test.ok(ok, err)
      end
    end
  end)

  test.test("parses the supported markdown blocks", function()
    test.ok(MarkdownView.is_supported("README.md"))
    test.ok(MarkdownView.is_supported("README.markdown"))
    test.not_ok(MarkdownView.is_supported("README.txt"))

    local blocks = MarkdownView.parse_blocks([[
# Heading

Paragraph with **bold**, *italic*, [link](https://example.com) and `code`.

- first item
- second item

> quoted text

---

```lua
print("hello")
```
]])

    test.equal(#blocks, 6)
    test.equal(blocks[1].type, "heading")
    test.equal(blocks[1].level, 1)
    test.equal(blocks[2].type, "paragraph")
    test.equal(blocks[3].type, "unordered_list")
    test.equal(#blocks[3].items, 2)
    test.equal(blocks[4].type, "quote")
    test.equal(blocks[5].type, "rule")
    test.equal(blocks[6].type, "code")
    test.equal(blocks[6].info, "lua")
    test.equal(blocks[6].lines[1], 'print("hello")')
  end)

  test.test("parses task list items", function()
    local blocks = MarkdownView.parse_blocks([[
- [ ] Open task
- [x] Done task
]])

    test.equal(#blocks, 1)
    test.equal(blocks[1].type, "unordered_list")
    test.equal(#blocks[1].items, 2)
    test.equal(blocks[1].items[1].checked, false)
    test.equal(blocks[1].items[1].text, "Open task")
    test.equal(blocks[1].items[2].checked, true)
    test.equal(blocks[1].items[2].text, "Done task")
  end)

  test.test("parses document frontmatter as a block", function()
    local blocks = MarkdownView.parse_blocks([[
---
slug: pragtical-v3101-release
title: Pragtical v3.10.1 Release
authors: jgmdev
---

# Release Notes
]])

    test.equal(#blocks, 2)
    test.equal(blocks[1].type, "frontmatter")
    test.equal(blocks[1].info, "yaml")
    test.same(blocks[1].lines, {
      "slug: pragtical-v3101-release",
      "title: Pragtical v3.10.1 Release",
      "authors: jgmdev"
    })
    test.equal(blocks[2].type, "heading")
    test.equal(blocks[2].text, "Release Notes")
  end)

  test.test("parses toml frontmatter as a block", function()
    local blocks = MarkdownView.parse_blocks([[
+++
title = "My Article Title"
date = 2024-01-15
author = "John Doe"
tags = ["markdown", "tutorial", "web"]
+++

# Article
]])

    test.equal(#blocks, 2)
    test.equal(blocks[1].type, "frontmatter")
    test.equal(blocks[1].info, "toml")
    test.same(blocks[1].lines, {
      'title = "My Article Title"',
      "date = 2024-01-15",
      'author = "John Doe"',
      'tags = ["markdown", "tutorial", "web"]'
    })
    test.equal(blocks[2].type, "heading")
  end)

  test.test("parses json frontmatter as a block", function()
    local blocks = MarkdownView.parse_blocks([[
;;;
{
  "title": "My Article Title",
  "date": "2024-01-15",
  "author": "John Doe",
  "tags": ["markdown", "tutorial", "web"]
}
;;;

# Article
]])

    test.equal(#blocks, 2)
    test.equal(blocks[1].type, "frontmatter")
    test.equal(blocks[1].info, "json")
    test.same(blocks[1].lines, {
      "{",
      '  "title": "My Article Title",',
      '  "date": "2024-01-15",',
      '  "author": "John Doe",',
      '  "tags": ["markdown", "tutorial", "web"]',
      "}"
    })
    test.equal(blocks[2].type, "heading")
  end)

  test.test("does not parse mismatched frontmatter delimiters", function()
    local blocks = MarkdownView.parse_blocks([[
+++
title = "My Article Title"
---

# Article
]])

    test.not_equal(blocks[1].type, "frontmatter")
  end)

  test.test("renders frontmatter lines without collapsing them", function()
    local view = MarkdownView([[
+++
title = "My Article Title"
date = 2024-01-15
author = "John Doe"
tags = ["markdown", "tutorial", "web"]
+++

# Release Notes
]])
    view.size.x = 640
    view.size.y = 360

    local text_lines = {}
    for _, command in ipairs(view:ensure_layout().commands) do
      if command.type == "text" then
        local fragments = {}
        for _, fragment in ipairs(command.fragments or {}) do
          fragments[#fragments + 1] = fragment.text or ""
        end
        text_lines[#text_lines + 1] = table.concat(fragments)
      end
    end

    test.equal(text_lines[1], 'title = "My Article Title"')
    test.equal(text_lines[2], "date = 2024-01-15")
    test.equal(text_lines[3], 'author = "John Doe"')
    test.equal(text_lines[4], 'tags = ["markdown", "tutorial", "web"]')
    test.equal(text_lines[5], "Release Notes")
  end)

  local function rendered_text_of(markdown)
    local view = MarkdownView(markdown)
    view.size.x = 640
    view.size.y = 240
    local pieces = {}
    for _, command in ipairs(view:ensure_layout().commands) do
      for _, fragment in ipairs(command.fragments or {}) do
        pieces[#pieces + 1] = fragment.text or ""
      end
    end
    return table.concat(pieces)
  end

  test.test("keeps a backslash that does not escape punctuation", function()
    local rendered = rendered_text_of("### App\\Http\\Kernel")
    test.ok(rendered:find("App\\Http\\Kernel", 1, true) ~= nil, rendered)
  end)

  test.test("drops a backslash that escapes punctuation", function()
    local rendered = rendered_text_of("\\*not emphasis\\* and \\\\")
    test.ok(rendered:find("*not emphasis* and \\", 1, true) ~= nil, rendered)
    test.ok(rendered:find("\\\\", 1, true) == nil, rendered)
  end)

  test.test("appends markdown incrementally at block boundaries", function()
    local view = MarkdownView("# One\n\nFirst paragraph.\n\n")
    local before_blocks = view.blocks
    local before_first_block = view.blocks[1]

    local incremental = view:append_markdown("## Two\n\nSecond paragraph with **bold**.\n")

    test.equal(incremental, true)
    test.equal(rawget(view, "text"), nil)
    test.equal(view.text, "# One\n\nFirst paragraph.\n\n## Two\n\nSecond paragraph with **bold**.\n")
    test.equal(rawget(view, "text"), "# One\n\nFirst paragraph.\n\n## Two\n\nSecond paragraph with **bold**.\n")
    test.equal(view.blocks, before_blocks)
    test.equal(view.blocks[1], before_first_block)
    test.equal(#view.blocks, 4)
    test.equal(view.blocks[3].type, "heading")
    test.equal(view.blocks[3].text, "Two")
    test.equal(view.blocks[4].type, "paragraph")
    test.equal(view.blocks[4].text, "Second paragraph with **bold**.")
  end)

  test.test("keeps appended markdown chunks lazy until full text is requested", function()
    local view = MarkdownView("# One\n\nFirst paragraph.\n\n")

    local incremental = view:append_markdown("## Two\n\nSecond paragraph.\n")

    test.equal(incremental, true)
    test.equal(rawget(view, "text"), nil)
    test.equal(view:get_text(), "# One\n\nFirst paragraph.\n\n## Two\n\nSecond paragraph.\n")
    test.equal(rawget(view, "text"), "# One\n\nFirst paragraph.\n\n## Two\n\nSecond paragraph.\n")
  end)

  test.test("falls back to full parse when append continues a block", function()
    local view = MarkdownView("First")
    local before_blocks = view.blocks

    local incremental = view:append_markdown(" paragraph")

    test.equal(incremental, false)
    test.equal(rawget(view, "text"), "First paragraph")
    test.equal(view.text, "First paragraph")
    test.not_equal(view.blocks, before_blocks)
    test.equal(#view.blocks, 1)
    test.equal(view.blocks[1].type, "paragraph")
    test.equal(view.blocks[1].text, "First paragraph")
  end)

  test.test("prepends pages without losing cached blocks or a streaming tail", function()
    local view = MarkdownView { text = "[Target](https://example.com)", virtualized = true }
    view.size.x, view.size.y = 420, 100
    view:ensure_layout()
    local cache, block = view.virtual_block_cache[1], view.blocks[1]
    view.selection_anchor, view.selection_cursor = 1, 7
    view:set_partial_text("pending")
    test.equal(view:prepend_text("# Older\r\n\r\n"), true)
    test.equal(view.blocks[2], block)
    test.equal(view.virtual_block_cache[2], cache)
    test.equal(rawget(view, "text"), nil)
    test.equal(view.partial_text, "pending")
    test.equal(view:get_selected_text(), "Target")
    local link = view:ensure_layout().commands[#view.layout.commands].links[1]
    test.equal(view:get_link_at(style.padding.x + link.x + 1,
      style.padding.y + link.y - view.scroll.y + 1), "https://example.com")
    test.equal(view:commit_partial_text("\n\nFinal"), true)
    test.equal(view:get_text(), "# Older\n\n[Target](https://example.com)\n\nFinal")
  end)

  test.test("keeps a block anchored through prepends and remeasurement", function()
    for _, virtual in ipairs { false, true } do
      local view = MarkdownView {
        text = string.rep("Newer\n\n", 40), virtualized = virtual,
        estimated_block_height = 18, virtual_overscan_px = 100
      }
      view.size.x, view.size.y = 300, 80
      view.scroll.y, view.scroll.to.y = 15, 12
      local before = view:get_scroll_anchor()
      test.ok(view:is_near_top(20))
      test.equal(view:is_near_bottom(20), false)
      test.equal(view:prepend_markdown(string.rep("# Tall heading\n\n", 25)), true)
      local after = view:get_scroll_anchor()
      test.equal(after.block, before.block)
      test.equal(after.offset, before.offset)
      test.equal(after.target, before.target)
      test.equal(view:is_near_top(20), false)
      view.size.x = 220
      view:invalidate_layout()
      test.ok(view:restore_scroll_anchor(before))
      test.equal(view:get_scroll_anchor().block, before.block)
    end
  end)

  test.test("scrolls to the bottom once after async parse and sizing", function()
    for _, virtual in ipairs { false, true } do
      local view = MarkdownView { text = "", virtualized = virtual,
        initial_scroll = "bottom", estimated_block_height = 15 }
      view.async_parse_threshold = 1
      view:set_text(string.rep("# Heading\n\n", 120))
      view:ensure_layout()
      view.size.x, view.size.y = 340, 120
      run_core_threads_until(function() return not view.parsing end)
      view:ensure_layout()
      test.ok(view:is_near_bottom())
      test.equal(view.scroll.y, view.scroll.to.y)
      test.equal(view:is_near_top(), false)
      view.scroll.y, view.scroll.to.y = 0, 0
      view:ensure_layout()
      test.ok(view:is_near_top())
    end
  end)

  test.test("reparses dependent markdown boundaries on prepend", function()
    for _, pair in ipairs {
      { "Hello ", "world" }, { "- first\n\n", "- last" },
      { "~~~lua\n\n", "code\n~~~" }, { "<!--\n\n", "hidden\n-->" },
      { "Earlier\n\n", "---\nmeta\n---" },
      { "a | b\n", "--- | ---\n1 | 2" },
      { "[url]: https://example.com\n\n", "[example][url]" },
      { "Footnote[^f]\n\n", "[^f]: note" }
    } do
      local view = MarkdownView { text = pair[2] }
      view.size.x, view.size.y = 400, 90
      test.equal(view:prepend_text(pair[1]), false)
      local fresh = MarkdownView { text = pair[1] .. pair[2] }
      fresh.size.x, fresh.size.y = 400, 90
      test.equal(view:get_text(), fresh:get_text())
      test.equal(#view.blocks, #fresh.blocks)
      test.equal(view:ensure_layout().height, fresh:ensure_layout().height)
    end
  end)

  test.test("keeps duplicate selections and measured blocks across repeated pages", function()
    for _, virtual in ipairs { false, true } do
      local view = MarkdownView { text = "Same", virtualized = virtual }
      view.size.x, view.size.y = 360, 300
      view.selection_anchor, view.selection_cursor = 1, 5
      for i = 1, 3 do
        test.ok(view:prepend_text("Same\n\n"))
        test.equal(view.selection_anchor, 1 + i * 5)
        test.equal(view:get_selected_text(), "Same")
      end
      local entry = view.virtual_block_cache[4]
      test.ok(view:append_text("\n\nLast"))
      if virtual then test.equal(view.virtual_block_cache[4], entry) end
    end
  end)

  test.test("retains the source anchor after an asynchronous full reparse", function()
    local view = MarkdownView { text = "First\n\nSecond\n\nLast", virtualized = true }
    view.size.x, view.size.y = 400, 60
    view:ensure_layout()
    view.scroll.y = view.virtual_block_cache[1].step + style.padding.y + 2
    view.scroll.to.y = view.scroll.y
    local anchor = view:get_scroll_anchor()
    view.async_parse_threshold = 1
    test.equal(view:prepend_text("Earlier "), false)
    run_core_threads_until(function() return not view.parsing end)
    local restored = view:get_scroll_anchor()
    test.equal(restored.block.text, "Second")
    test.equal(restored.offset, anchor.offset)
  end)

  test.test("prepend during parsing retains newer edits and partial text", function()
    local view = MarkdownView("")
    view.async_parse_threshold = 1
    view:set_text("Current")
    view:set_partial_text("pending")
    test.equal(view:prepend_text("Old\n\n"), false)
    test.equal(view.partial_text, "pending")
    view:commit_partial_text("\n\nNew")
    run_core_threads_until(function() return not view.parsing end)
    test.equal(view:get_text(), "Old\n\nCurrent\n\nNew")
    test.equal(#view.blocks, 3)
  end)

  test.test("parses large replacement text on a core thread", function()
    local view = MarkdownView("")
    view.async_parse_threshold = 1

    view:set_text("# Async\n\n" .. string.rep("Paragraph with **bold** text.\n\n", 200))

    test.equal(view.parsing, true)
    run_core_threads_until(function()
      return not view.parsing
    end)
    test.equal(view.blocks[1].type, "heading")
    test.equal(view.blocks[1].text, "Async")
    test.equal(view.blocks[2].type, "paragraph")
  end)

  test.test("ignores stale threaded markdown parses", function()
    local view = MarkdownView("")
    view.async_parse_threshold = 1

    view:set_text("# Old\n\n" .. string.rep("Old paragraph.\n\n", 200))
    view.async_parse_threshold = math.huge
    view:set_text("# New\n\nCurrent.")

    run_core_threads_until(function()
      return not view.parsing
    end)
    test.equal(#view.blocks, 2)
    test.equal(view.blocks[1].text, "New")
    test.equal(view.blocks[2].text, "Current.")
  end)

  test.test("builds large replacement layouts on a core thread", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = 1
    view:set_text("# Async\n\n" .. string.rep("Paragraph with **bold** text.\n\n", 200))
    view.size.x = 400

    local layout = view:ensure_layout()

    test.equal(view.layouting, true)
    test.equal(layout.width, 400 - style.padding.x * 2)
    test.equal(#layout.commands, 0)
    run_core_threads_until(function()
      return not view.layouting
    end)
    test.equal(view.layout.width, 400 - style.padding.x * 2)
    test.ok(#view.layout.commands > 0)
  end)

  test.test("ignores stale threaded markdown layouts after resize", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = 1
    view:set_text("# Resize\n\n" .. string.rep("Paragraph with **bold** text.\n\n", 200))

    view.size.x = 300
    view:ensure_layout()
    view.size.x = 500
    view:ensure_layout()

    run_core_threads_until(function()
      return not view.layouting
    end)
    test.equal(view.layout.width, 500 - style.padding.x * 2)
  end)

  test.test("runs ready callbacks after threaded layout settles", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = 1
    view:set_text("# Ready\n\n" .. string.rep("Paragraph with **bold** text.\n\n", 200))
    view.size.x = 400

    view:ensure_layout()
    local ready_width
    view:when_ready(function(markdown_view)
      ready_width = markdown_view.layout and markdown_view.layout.width
    end)

    test.equal(ready_width, nil)
    run_core_threads_until(function()
      return ready_width ~= nil
    end)
    test.equal(ready_width, 400 - style.padding.x * 2)
  end)

  test.test("preserves scrollable height while threaded layout rebuilds", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view.size.y = 100
    view:set_text("# Old\n\n" .. string.rep("Old paragraph.\n\n", 80))
    local old_size = view:get_scrollable_size()
    test.ok(old_size > view.size.y)

    view.async_layout_threshold = 1
    view:set_text("# New\n\n" .. string.rep("New paragraph.\n\n", 80))

    test.equal(view.layout, nil)
    test.ok(view:get_scrollable_size() >= old_size)
    view:clamp_scroll_position()
    test.ok(view:get_scrollable_size() >= old_size)
  end)

  test.test("keeps previous rendered layout while threaded layout rebuilds", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view:set_text("# Old\n\n" .. string.rep("Old paragraph.\n\n", 20))
    local old_layout = view:ensure_layout()
    test.ok(#old_layout.commands > 0)

    view.async_layout_threshold = 1
    view:set_text("# New\n\n" .. string.rep("New paragraph.\n\n", 20))
    local pending_layout = view:ensure_layout()

    test.equal(view.layout, nil)
    test.equal(pending_layout, old_layout)
    test.ok(#pending_layout.commands > 0)
  end)

  test.test("keeps partial layout visible while replacement text parses", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view.size.y = 120
    view:set_text("# Reasoning\n\n")
    local base_layout = view:ensure_layout()
    view:set_partial_text(string.rep("streamed reasoning text\n", 30))

    view.async_parse_threshold = 1
    view:set_text("# Reasoning\n\n" .. string.rep("final reasoning text\n\n", 30))
    local pending_layout = view:ensure_layout()

    test.equal(view.parsing, true)
    test.ok(#pending_layout.commands > #base_layout.commands)
    test.ok(view:get_scrollable_size() > base_layout.height + style.padding.y * 2)
    run_core_threads_until(function()
      return not view.parsing
    end)
  end)

  test.test("keeps partial visible during replacement while base layout is stale", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view.size.y = 120
    view:set_text("# Long\n\n" .. string.rep("Old paragraph.\n\n", 80))
    local base_layout = view:ensure_layout()
    view.stale_layout = base_layout
    view.layout = nil
    view:set_partial_text(string.rep("streamed partial text\n", 30))
    view.async_parse_threshold = 1

    view:set_text("# Long\n\n" .. string.rep("Final paragraph.\n\n", 80))
    local pending_layout = view:ensure_layout()

    test.equal(view.parsing, true)
    test.ok(pending_layout.height > base_layout.height)
    test.ok(#pending_layout.commands > #base_layout.commands)
    run_core_threads_until(function()
      return not view.parsing
    end)
  end)

  test.test("keeps partial visible while commit invalidates a stale base layout", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view.size.y = 120
    view:set_text("# Long\n\n" .. string.rep("Old paragraph.\n\n", 80))
    local base_layout = view:ensure_layout()
    view.stale_layout = base_layout
    view.layout = nil
    view:set_partial_text(string.rep("streamed partial text\n", 30))

    local incremental = view:commit_partial_text("\n\n## Assistant\n\n" .. string.rep("Final paragraph.\n\n", 30))
    local pending_layout = view:ensure_layout()

    test.equal(incremental, true)
    test.equal(view.partial_text, nil)
    test.ok(pending_layout.height > base_layout.height)
    test.ok(#pending_layout.commands > #base_layout.commands)
  end)

  test.test("keeps committed partial visible for the commit frame", function()
    local old_frame_start = core.frame_start
    core.frame_start = 1000
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view.size.y = 120
    view:set_text("# Long\n\n" .. string.rep("Old paragraph.\n\n", 40))
    local base_layout = view:ensure_layout()
    view.stale_layout = base_layout
    view.layout = nil
    view:set_partial_text(string.rep("streamed partial text\n", 20))

    view:commit_partial_text("\n\n## Assistant\n\n" .. string.rep("Final paragraph.\n\n", 20))
    local stale_bottom = math.max(0, view.stale_layout.height + style.padding.y * 2 - view.size.y)
    view.scroll.y = stale_bottom
    view.scroll.to.y = stale_bottom
    local commit_frame_layout = view:ensure_layout()

    test.equal(commit_frame_layout, view.stale_layout)
    test.ok(commit_frame_layout.height > base_layout.height)

    core.frame_start = 1001
    local final_layout = view:ensure_layout()
    local final_bottom = math.max(0, final_layout.height + style.padding.y * 2 - view.size.y)
    core.frame_start = old_frame_start

    test.ok(final_layout ~= commit_frame_layout)
    test.ok(stale_bottom < final_bottom)
    test.equal(view.scroll.y, stale_bottom)
    test.equal(view.scroll.to.y, stale_bottom)
    test.equal(view.partial_commit_stale_frame, nil)
  end)

  test.test("keeps previous layout visible for the append frame", function()
    local old_frame_start = core.frame_start
    core.frame_start = 2000
    local view = MarkdownView({
      text = "# Long\n\n" .. string.rep("Old paragraph.\n\n", 40),
      virtualized = true,
      estimated_block_height = 32,
      virtual_overscan_px = 0
    })
    view.size.x = 400
    view.size.y = 120
    local base_layout = view:ensure_layout()

    view:append_text("\n\n## Assistant\n\n" .. string.rep("Final paragraph.\n\n", 20))
    local stale_bottom = math.max(0, view.stale_layout.height + style.padding.y * 2 - view.size.y)
    view.scroll.y = stale_bottom
    view.scroll.to.y = stale_bottom
    local append_frame_layout = view:ensure_layout()

    test.equal(append_frame_layout, view.stale_layout)
    test.equal(append_frame_layout, base_layout)

    core.frame_start = 2001
    local final_layout = view:ensure_layout()
    local final_bottom = math.max(0, final_layout.height + style.padding.y * 2 - view.size.y)
    core.frame_start = old_frame_start

    test.ok(final_layout ~= append_frame_layout)
    test.ok(stale_bottom < final_bottom)
    test.ok(view.scroll.y < final_bottom)
    test.ok(view.scroll.to.y < final_bottom)
    test.equal(view.append_stale_frame, nil)
  end)

  test.test("keeps scroll position steady after partial commit", function()
    local old_frame_start = core.frame_start
    core.frame_start = 3000
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view.size.y = 120
    view:set_text("# Long\n\n" .. string.rep("Old paragraph.\n\n", 40))
    view:ensure_layout()
    view:set_partial_text(string.rep("streamed partial text\n", 20))
    view.scroll.y = 240
    view.scroll.to.y = 240

    view:commit_partial_text("\n\n## Assistant\n\n" .. string.rep("Final paragraph.\n\n", 20))
    view:ensure_layout()
    core.frame_start = 3001
    view:ensure_layout()
    core.frame_start = old_frame_start

    test.equal(view.scroll.y, 240)
    test.equal(view.scroll.to.y, 240)
  end)

  test.test("does not restore append scroll after user scrolls", function()
    local view = MarkdownView("")
    view.async_parse_threshold = math.huge
    view.async_layout_threshold = math.huge
    view.size.x = 400
    view.size.y = 120
    view:set_text("# Long\n\n" .. string.rep("Old paragraph.\n\n", 80))
    view:ensure_layout()
    view.async_layout_threshold = 1
    view.scroll.y = 200
    view.scroll.to.y = 200

    view:append_text("\n\nParagraph with a footnote.[^note]\n\n[^note]: Note text.\n")
    view:ensure_layout()
    view.scroll.y = 320
    view.scroll.to.y = 320

    run_core_threads_until(function()
      return not view.layouting
    end)

    test.equal(view.scroll.y, 320)
    test.equal(view.scroll.to.y, 320)
  end)

  test.test("virtualized layouts render only visible markdown blocks", function()
    local lines = {}
    for i = 1, 80 do
      lines[#lines + 1] = "## Item " .. i
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Body " .. i
      lines[#lines + 1] = ""
    end
    local view = MarkdownView({
      text = table.concat(lines, "\n"),
      virtualized = true,
      estimated_block_height = 32,
      virtual_overscan_px = 0
    })
    view.size.x = 400
    view.size.y = 80

    local layout = view:ensure_layout()
    test.equal(layout.virtualized, true)
    test.ok(layout.height > view.size.y)
    test.equal(layout.visible_start, 1)
    test.ok(layout.visible_stop < #view.blocks)
    test.ok(#layout.commands > 0)
  end)

  test.test("virtualized layouts materialize markdown blocks while scrolling", function()
    local lines = {}
    for i = 1, 80 do
      lines[#lines + 1] = "## Item " .. i
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Body " .. i
      lines[#lines + 1] = ""
    end
    local view = MarkdownView({
      text = table.concat(lines, "\n"),
      virtualized = true,
      estimated_block_height = 32,
      virtual_overscan_px = 0
    })
    view.size.x = 400
    view.size.y = 80
    local first_layout = view:ensure_layout()
    view.scroll.y = math.max(0, first_layout.height - view.size.y)
    view.scroll.to.y = view.scroll.y

    local layout = view:ensure_layout()
    test.equal(layout.virtualized, true)
    test.ok(layout.visible_start > 1)
    test.equal(layout.visible_stop, #view.blocks)
    test.ok(#layout.commands > 0)
  end)

  test.test("virtualized layouts skip blocks ending at the visible boundary", function()
    local lines = {}
    for i = 1, 20 do
      lines[#lines + 1] = "Body " .. i
      lines[#lines + 1] = ""
    end
    local view = MarkdownView({
      text = table.concat(lines, "\n"),
      virtualized = true,
      estimated_block_height = 32,
      virtual_overscan_px = 0
    })
    view.size.x = 400
    view.size.y = 80

    view:ensure_layout()
    local first_step = view.virtual_metrics.steps[1]
    test.not_nil(first_step)
    view.scroll.y = first_step + style.padding.y
    view.scroll.to.y = view.scroll.y

    local layout = view:ensure_layout()

    test.equal(layout.virtualized, true)
    test.equal(layout.visible_start, 2)
  end)

  test.test("virtualized layouts anchor scroll when measured heights change", function()
    local lines = {}
    for i = 1, 40 do
      lines[#lines + 1] = "## Item " .. i
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Body " .. i
      lines[#lines + 1] = ""
    end
    local view = MarkdownView({
      text = table.concat(lines, "\n"),
      virtualized = true,
      estimated_block_height = 200,
      virtual_overscan_px = 240
    })
    view.size.x = 400
    view.size.y = 80
    view.scroll.y = 260
    view.scroll.to.y = 260

    local layout = view:ensure_layout()

    test.equal(layout.virtualized, true)
    test.ok(view.scroll.y < 260)
    test.equal(view.scroll.y, view.scroll.to.y)
  end)

  test.test("virtualized layouts reuse same-frame visible layout", function()
    local lines = {}
    for i = 1, 80 do
      lines[#lines + 1] = "## Item " .. i
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Body " .. i
      lines[#lines + 1] = ""
    end
    local view = MarkdownView({
      text = table.concat(lines, "\n"),
      virtualized = true,
      estimated_block_height = 32,
      virtual_overscan_px = 0
    })
    view.size.x = 400
    view.size.y = 80

    local layout = view:ensure_layout()
    local cached = view:ensure_layout()

    test.equal(cached, layout)
    test.not_nil(view.virtual_layout_cache)
    test.ok((layout.visible_stop or 0) < #view.blocks)
  end)

  test.test("virtualized layouts hit-test translated links", function()
    local lines = {}
    for i = 1, 12 do
      lines[#lines + 1] = "## Item " .. i
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Body " .. i
      lines[#lines + 1] = ""
    end
    lines[#lines + 1] = "[target](https://example.com)"

    local view = MarkdownView({
      text = table.concat(lines, "\n"),
      virtualized = true,
      estimated_block_height = 32,
      virtual_overscan_px = 1024
    })
    view.position.x = 0
    view.position.y = 0
    view.size.x = 400
    view.size.y = 80

    local layout = view:ensure_layout()
    local link_command
    local link
    for _, command_item in ipairs(layout.commands) do
      if command_item.links then
        link_command = command_item
        link = command_item.links[1]
      end
    end

    test.not_nil(link_command)
    test.not_nil(link)
    test.ok(link_command.y > 0)
    test.equal(link.y, link_command.y)
    local x = style.padding.x + link.x + 1
    local y = style.padding.y + link_command.y + 1
    test.equal(view:get_link_at(x, y), "https://example.com")
  end)

  test.test("renders partial text without mutating parsed markdown", function()
    local view = MarkdownView("# Session\n\n## User\n\nHello")
    view.size.x = 400
    local before_blocks = view.blocks
    local before_text = view.text
    local before_height = view:get_scrollable_size()

    view:set_partial_text("streaming **literal** text")

    test.equal(view.text, before_text)
    test.equal(view.blocks, before_blocks)
    test.equal(view.partial_text, "streaming **literal** text")
    test.ok(view:get_scrollable_size() > before_height)
  end)

  test.test("clears partial text without changing markdown", function()
    local view = MarkdownView("# Session\n\n## Assistant\n\nHello")
    local before_text = view.text

    view:set_partial_text("temporary")
    view:clear_partial_text()

    test.equal(view.partial_text, nil)
    test.equal(view.text, before_text)
  end)

  test.test("commits partial text as final markdown", function()
    local view = MarkdownView("# Session\n\n## User\n\nHello")
    view:set_partial_text("temporary **literal**")

    local incremental = view:commit_partial_text("\n\n## Assistant\n\nHello **world**.")

    test.equal(incremental, true)
    test.equal(view.partial_text, nil)
    test.equal(view.text:find("temporary", 1, true), nil)
    test.equal(view.text:find("Hello **world**.", 1, true) ~= nil, true)
    test.equal(view.blocks[#view.blocks].type, "paragraph")
    test.equal(view.blocks[#view.blocks].text, "Hello **world**.")
  end)

  test.test("appends to existing layout when no footnotes need rebuilding", function()
    local view = MarkdownView("# One\n\nFirst paragraph.\n\n")
    view.size.x = 400
    local layout = view:ensure_layout()
    local before_commands = #layout.commands

    local incremental = view:append_markdown("## Two\n\nSecond paragraph.\n")

    test.equal(incremental, true)
    test.equal(view.layout, layout)
    test.ok(#view.layout.commands > before_commands)
    test.equal(#view.blocks, 4)
  end)

  test.test("renders horizontal lines using the caret color", function()
    local view = MarkdownView([[
# Heading

---

Paragraph with a footnote.[^note]

[^note]: Footnote body.
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local rule_height = math.max(style.divider_size, 1)
    local caret_lines = 0

    for _, command in ipairs(layout.commands) do
      if command.type == "rect"
        and command.height == rule_height
        and MarkdownView.resolve_color(command.color) == style.caret
      then
        caret_lines = caret_lines + 1
      end
    end

    test.equal(caret_lines, 3)
  end)

  test.test("selects rendered text with the mouse", function()
    local view = MarkdownView("# Title\n\nParagraph one")
    view.position.x = 0
    view.position.y = 0
    view.size.x = 400
    view.size.y = 300
    local layout = view:ensure_layout()
    local paragraph_command
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        local text = {}
        for _, fragment in ipairs(command.fragments) do
          text[#text + 1] = fragment.text or ""
        end
        if table.concat(text) == "Paragraph one" then
          paragraph_command = command
          break
        end
      end
    end

    test.not_nil(paragraph_command)
    local y = style.padding.y + paragraph_command.y + paragraph_command.height / 2
    view:on_mouse_pressed("left", style.padding.x + paragraph_command.x, y, 1)
    view:on_mouse_moved(style.padding.x + paragraph_command.x + 1000, y, 1000, 0)
    view:on_mouse_released("left", style.padding.x + paragraph_command.x + 1000, y)

    test.equal(view:get_selected_text(), "Paragraph one")
  end)

  test.test("shows selected text in code blocks", function()
    local view = MarkdownView("```lua\nlocal x = 1\n```")
    view.position.x = 0
    view.position.y = 0
    view.size.x = 400
    view.size.y = 300
    local layout = view:ensure_layout()
    local code_command

    for _, command in ipairs(layout.commands) do
      if command.type == "text" and command.tabbed then
        code_command = command
        break
      end
    end

    test.not_nil(code_command)
    local y = style.padding.y + code_command.y + code_command.height / 2
    view:on_mouse_pressed("left", style.padding.x + code_command.x, y, 1)
    view:on_mouse_moved(style.padding.x + code_command.x + 1000, y, 1000, 0)
    view:on_mouse_released("left", style.padding.x + code_command.x + 1000, y)
    test.equal(view:get_selected_text(), "local x = 1")

    local events = {}
    local original_draw_text = renderer.draw_text
    local original_draw_rect = renderer.draw_rect
    local original_push_clip_rect = core.push_clip_rect
    local original_pop_clip_rect = core.pop_clip_rect

    view.draw_background = function() end
    view.draw_scrollbar = function() end
    core.push_clip_rect = function() end
    core.pop_clip_rect = function() end
    renderer.draw_rect = function(_, _, _, _, color)
      if color == style.background2 then
        events[#events + 1] = "code-background"
      elseif color == style.selection then
        events[#events + 1] = "selection"
      end
    end
    renderer.draw_text = function(font, text, x, y, color, opts)
      if text ~= "" then
        events[#events + 1] = "text"
      end
      return x + font:get_width(text, opts)
    end

    view:draw()

    renderer.draw_text = original_draw_text
    renderer.draw_rect = original_draw_rect
    core.push_clip_rect = original_push_clip_rect
    core.pop_clip_rect = original_pop_clip_rect

    local code_background_index
    local selection_index
    local text_index
    for index, event in ipairs(events) do
      if event == "code-background" and not code_background_index then
        code_background_index = index
      elseif event == "selection" and not selection_index then
        selection_index = index
      elseif event == "text" and selection_index and not text_index then
        text_index = index
      end
    end

    test.not_nil(code_background_index)
    test.not_nil(selection_index)
    test.not_nil(text_index)
    test.ok(code_background_index < selection_index)
    test.ok(selection_index < text_index)
  end)

  test.test("shows selected text in inline code spans", function()
    local view = MarkdownView("Paragraph with `inline code` text")
    view.position.x = 0
    view.position.y = 0
    view.size.x = 400
    view.size.y = 300
    local layout = view:ensure_layout()
    local code_command
    local code_fragment
    local code_x = 0

    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        local fragment_x = 0
        for _, fragment in ipairs(command.fragments) do
          if fragment.background then
            code_command = command
            code_fragment = fragment
            code_x = fragment_x
            break
          end
          fragment_x = fragment_x + (fragment.width or 0)
        end
      end
      if code_command then
        break
      end
    end

    test.not_nil(code_command)
    test.not_nil(code_fragment)
    local start_x = style.padding.x + code_command.x + code_x
    local y = style.padding.y + code_command.y + code_command.height / 2
    view:on_mouse_pressed("left", start_x, y, 1)
    view:on_mouse_moved(start_x + code_fragment.width + 1, y, code_fragment.width + 1, 0)
    view:on_mouse_released("left", start_x + code_fragment.width + 1, y)
    test.equal(view:get_selected_text(), "inline code")

    local events = {}
    local original_draw_text = renderer.draw_text
    local original_draw_rect = renderer.draw_rect
    local original_push_clip_rect = core.push_clip_rect
    local original_pop_clip_rect = core.pop_clip_rect

    view.draw_background = function() end
    view.draw_scrollbar = function() end
    core.push_clip_rect = function() end
    core.pop_clip_rect = function() end
    renderer.draw_rect = function(_, _, _, _, color)
      if color == style.background2 then
        events[#events + 1] = "inline-code-background"
      elseif color == style.selection then
        events[#events + 1] = "selection"
      end
    end
    renderer.draw_text = function(font, text, x, y, color, opts)
      if text ~= "" then
        events[#events + 1] = "text"
      end
      return x + font:get_width(text, opts)
    end

    view:draw()

    renderer.draw_text = original_draw_text
    renderer.draw_rect = original_draw_rect
    core.push_clip_rect = original_push_clip_rect
    core.pop_clip_rect = original_pop_clip_rect

    local code_background_index
    local selection_index
    local text_index
    for index, event in ipairs(events) do
      if event == "inline-code-background" and not code_background_index then
        code_background_index = index
      elseif event == "selection" and not selection_index then
        selection_index = index
      elseif event == "text" and selection_index and not text_index then
        text_index = index
      end
    end

    test.not_nil(code_background_index)
    test.not_nil(selection_index)
    test.not_nil(text_index)
    test.ok(code_background_index < selection_index)
    test.ok(selection_index < text_index)
  end)

  test.test("copies selected rendered text", function()
    local view = MarkdownView("# Title\n\nParagraph one")
    view.size.x = 400
    view.selection_anchor = 1
    view.selection_cursor = 6

    test.equal(view:copy_selection(), true)
    test.equal(system.get_clipboard(), "Title")

    local node = core.root_view:get_active_node_default()
    node:add_view(view)
    node:set_active_view(view)
    system.set_clipboard("")
    test.equal(command.perform("markdown-view:copy"), true)
    test.equal(system.get_clipboard(), "Title")
    local copy_shortcut = PLATFORM == "Mac OS X" and "cmd+c" or "ctrl+c"
    test.equal(keymap.map[copy_shortcut][1], "markdown-view:copy")
    test.equal(keymap.map[copy_shortcut][2], "doc:copy")
    node:remove_view(core.root_view.root_node, view)
  end)

  test.test("shows context copy entry when markdown text is selected", function()
    local contextmenu = require "plugins.contextmenu"
    local view = MarkdownView("# Title\n\nParagraph one")
    view.position.x = 0
    view.position.y = 0
    view.size.x = 420
    view.size.y = 240
    core.set_active_view(view)

    local function has_menu_item(text)
      for _, item in ipairs(contextmenu.items or {}) do
        if item.text == text then
          return true
        end
      end
      return false
    end

    view.selection_anchor = 1
    view.selection_cursor = 6
    test.equal(contextmenu:show(style.padding.x + 1, style.padding.y + 1), true)
    test.equal(has_menu_item("Copy"), true)
    contextmenu:hide()

    view:clear_selection()
    test.equal(contextmenu:show(style.padding.x + 1, style.padding.y + 1), false)
    test.equal(has_menu_item("Copy"), false)
    contextmenu:hide()
  end)

  test.test("keeps arrow cursor over the scrollbar", function()
    local lines = {}
    for i = 1, 40 do
      lines[i] = "Line " .. i
    end
    local view = MarkdownView(table.concat(lines, "\n\n"))
    view.position.x = 0
    view.position.y = 0
    view.size.x = 300
    view.size.y = 80
    view:ensure_layout()
    view:update_scrollbar()

    local x, y, w, h = view.v_scrollbar:get_thumb_rect()
    view.cursor = "ibeam"
    test.equal(view:on_mouse_moved(x + w / 2, y + h / 2, 0, 0), true)
    test.equal(view.cursor, "arrow")
  end)

  test.test("shows context copy entries for markdown targets", function(context)
    local contextmenu = require "plugins.contextmenu"
    local link_view = MarkdownView("[inline](https://example.com)")
    link_view.position.x = 0
    link_view.position.y = 0
    link_view.size.x = 420
    link_view.size.y = 240
    core.set_active_view(link_view)

    local link
    for _, command_item in ipairs(link_view:ensure_layout().commands) do
      if command_item.links then
        link = command_item.links[1]
        break
      end
    end
    test.not_nil(link)

    local function has_menu_item(text)
      for _, item in ipairs(contextmenu.items or {}) do
        if item.text == text then
          return true
        end
      end
      return false
    end

    local x = style.padding.x + link.x + 1
    local y = style.padding.y + link.y + 1
    test.equal(contextmenu:show(x, y), true)
    test.equal(has_menu_item("Copy Link"), true)
    test.equal(has_menu_item("Copy Image Link"), false)
    contextmenu:hide()

    local image_path = context.project_temp_root .. PATHSEP .. "diagram.png"
    local source_path = context.project_temp_root .. PATHSEP .. "source.md"
    write_file(image_path, "not-a-real-png")
    write_file(source_path, "[![Diagram](diagram.png)](https://example.com/diagram)\n")

    local original_load_image = canvas.load_image
    canvas.load_image = function()
      return {
        get_size = function()
          return 80, 40
        end,
        scaled = function(_, width, height)
          return {
            get_size = function()
              return width, height
            end
          }
        end
      }
    end

    local image_view = MarkdownView(source_path)
    image_view.position.x = 0
    image_view.position.y = 0
    image_view.size.x = 420
    image_view.size.y = 240
    local image = image_view:ensure_layout().commands[1]
    canvas.load_image = original_load_image
    core.set_active_view(image_view)

    x = style.padding.x + image.x + 1
    y = style.padding.y + image.y + 1
    test.equal(contextmenu:show(x, y), true)
    test.equal(has_menu_item("Copy Link"), true)
    test.equal(has_menu_item("Copy Image Link"), true)
    test.equal(image_view.markdown_context_target.link_url, "https://example.com/diagram")
    test.equal(image_view.markdown_context_target.image_url, "diagram.png")
    contextmenu:hide()

    write_file(source_path, "![Diagram](diagram.png)\n")
    image_view = MarkdownView(source_path)
    image_view.position.x = 0
    image_view.position.y = 0
    image_view.size.x = 420
    image_view.size.y = 240
    canvas.load_image = function()
      return {
        get_size = function()
          return 80, 40
        end,
        scaled = function(_, width, height)
          return {
            get_size = function()
              return width, height
            end
          }
        end
      }
    end
    image = image_view:ensure_layout().commands[1]
    canvas.load_image = original_load_image
    core.set_active_view(image_view)
    x = style.padding.x + image.x + 1
    y = style.padding.y + image.y + 1
    test.equal(contextmenu:show(x, y), true)
    test.equal(has_menu_item("Copy Link"), false)
    test.equal(has_menu_item("Copy Image Link"), true)
    contextmenu:hide()

    local plain_view = MarkdownView("plain text")
    plain_view.position.x = 0
    plain_view.position.y = 0
    plain_view.size.x = 420
    plain_view.size.y = 240
    core.set_active_view(plain_view)
    contextmenu:show(style.padding.x + 1, style.padding.y + 1)
    test.equal(has_menu_item("Copy Link"), false)
    test.equal(has_menu_item("Copy Image Link"), false)
    contextmenu:hide()
  end)

  test.test("parses nested list indentation", function()
    local blocks = MarkdownView.parse_blocks([[
- Parent
  - Child
    - Grandchild
- Sibling
]])

    test.equal(#blocks, 1)
    test.equal(blocks[1].type, "unordered_list")
    test.equal(blocks[1].items[1].nesting, 0)
    test.equal(blocks[1].items[2].nesting, 0)
    test.equal(blocks[1].items[1].blocks[2].type, "unordered_list")
    test.equal(blocks[1].items[1].blocks[2].items[1].text, "Child")
    test.equal(blocks[1].items[1].blocks[2].items[1].blocks[2].type, "unordered_list")
    test.equal(blocks[1].items[1].blocks[2].items[1].blocks[2].items[1].text, "Grandchild")
  end)

  test.test("parses nested list items after marker-aligned continuation indent", function()
    local blocks = MarkdownView.parse_blocks([[
*   Parent

    *   Child
    *   Sibling
]])

    test.equal(#blocks, 1)
    test.equal(blocks[1].type, "unordered_list")
    test.equal(blocks[1].items[1].blocks[2].type, "unordered_list")
    test.equal(blocks[1].items[1].blocks[2].items[1].text, "Child")
    test.equal(blocks[1].items[1].blocks[2].items[2].text, "Sibling")
  end)

  test.test("parses indented code blocks", function()
    local blocks = MarkdownView.parse_blocks([[
Paragraph

    local x = 1
    print(x)
]])

    test.equal(#blocks, 2)
    test.equal(blocks[1].type, "paragraph")
    test.equal(blocks[2].type, "code")
    test.equal(blocks[2].lines[1], "local x = 1")
    test.equal(blocks[2].lines[2], "print(x)")
  end)

  test.test("parses definition lists", function()
    local blocks = MarkdownView.parse_blocks([[
Term
: first line
  second line
]])

    test.equal(#blocks, 1)
    test.equal(blocks[1].type, "definition_list")
    test.equal(#blocks[1].items, 1)
    test.equal(blocks[1].items[1].term, "Term")
    test.equal(blocks[1].items[1].definitions[1].blocks[1].type, "paragraph")
    test.equal(blocks[1].items[1].definitions[1].blocks[1].text, "first line second line")
  end)

  test.test("parses nested blockquotes", function()
    local blocks = MarkdownView.parse_blocks([[
> Parent
> > Child
]])

    test.equal(#blocks, 1)
    test.equal(blocks[1].type, "quote")
    test.equal(blocks[1].blocks[1].type, "paragraph")
    test.equal(blocks[1].blocks[1].text, "Parent")
    test.equal(blocks[1].blocks[2].type, "quote")
    test.equal(blocks[1].blocks[2].blocks[1].text, "Child")
  end)

  test.test("parses setext headings", function()
    local blocks = MarkdownView.parse_blocks([[
Heading One
===================

Heading Two
-------------
]])

    test.equal(#blocks, 2)
    test.equal(blocks[1].type, "heading")
    test.equal(blocks[1].level, 1)
    test.equal(blocks[1].text, "Heading One")
    test.equal(blocks[2].type, "heading")
    test.equal(blocks[2].level, 2)
    test.equal(blocks[2].text, "Heading Two")
  end)

  test.test("skips html comments", function()
    local blocks = MarkdownView.parse_blocks([[
<!--                DO NOT EDIT THIS FILE MANUALLY                -->
# Heading
<!--
multi-line
comment
-->
Paragraph text.
]])

    test.equal(#blocks, 2)
    test.equal(blocks[1].type, "heading")
    test.equal(blocks[1].text, "Heading")
    test.equal(blocks[2].type, "paragraph")
    test.equal(blocks[2].text, "Paragraph text.")
  end)

  test.test("renders layout and restores file-backed state", function(context)
    local path = context.temp_root .. PATHSEP .. "sample.md"
    write_file(path, "# Title\n\nParagraph with `inline code`.\n")

    local view = MarkdownView(path)
    view.size.x = 420
    view.size.y = 240

    test.equal(view:get_name(), "sample.md Preview")
    test.ok(view:get_scrollable_size() > 0)
    test.ok(view:get_h_scrollable_size() > 0)

    local state = view:get_state()
    test.not_nil(state)
    test.equal(state.path, path)

    local restored = MarkdownView.from_state(state)
    test.not_nil(restored)
    restored.size.x = 420
    restored.size.y = 240
    test.equal(restored:get_name(), "sample.md Preview")
    test.ok(restored:get_scrollable_size() > 0)
  end)

  test.test("syntax-colors fenced code blocks", function()
    local view = MarkdownView([[
```lua
local lua_var = 1
```
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local code_line
    for _, command in ipairs(layout.commands) do
      if command.type == "text" and command.tabbed then
        code_line = command
        break
      end
    end

    test.not_nil(code_line)
    local colors_by_text = {}
    for _, fragment in ipairs(code_line.fragments) do
      local text = fragment.text:match("^%s*(.-)%s*$")
      if text ~= "" then
        colors_by_text[text] = fragment.color
      end
    end

    test.equal(MarkdownView.resolve_color(colors_by_text["local"]), style.syntax["keyword"])
    test.equal(MarkdownView.resolve_color(colors_by_text["lua_var"]), style.syntax["normal"])
    test.equal(MarkdownView.resolve_color(colors_by_text["="]), style.syntax["operator"])
    test.equal(MarkdownView.resolve_color(colors_by_text["1"]), style.syntax["number"])
  end)

  test.test("uses a fixed font object for all markdown font roles when configured", function()
    local fixed_font = style.code_font:copy(12 * SCALE)
    local view = MarkdownView({
      text = [[
# Heading

Paragraph with `inline`.

```lua
local lua_var = 1
```
]],
      font = fixed_font
    })
    view.size.x = 420
    view.size.y = 240

    local fonts = view:get_font_cache()

    test.equal(fonts.body.normal, fixed_font)
    test.equal(fonts.body.bold, fixed_font)
    test.equal(fonts.body.italic, fixed_font)
    test.equal(fonts.body.strikethrough, fixed_font)
    test.equal(fonts.body.code, fixed_font)
    test.equal(fonts.code, fixed_font)
    test.equal(fonts.heading[1].normal, fixed_font)
    test.equal(fonts.heading[1].bold, fixed_font)

    for _, command in ipairs(view:ensure_layout().commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.font then
            test.equal(fragment.font, fixed_font)
          end
        end
      end
    end

    local default_view = MarkdownView("# Heading\n\nParagraph")
    test.ok(
      default_view:get_font_cache().heading[1].normal:get_size()
      > default_view:get_font_cache().body.normal:get_size()
    )
  end)

  test.test("uses updated style colors without rebuilding layout", function()
    local view = MarkdownView("plain `code` [link](https://example.com)")
    view.size.x = 420
    view.size.y = 240
    view.position.x = 0
    view.position.y = 0
    view:ensure_layout()

    local original_text = style.text
    local original_background2 = style.background2
    local original_link = style.syntax["function"]
    local new_text = { 10, 20, 30, 255 }
    local new_background2 = { 40, 50, 60, 255 }
    local new_link = { 70, 80, 90, 255 }
    local captured_text_colors = {}
    local captured_rect_colors = {}
    local original_draw_text = renderer.draw_text
    local original_draw_rect = renderer.draw_rect
    local original_push_clip_rect = core.push_clip_rect
    local original_pop_clip_rect = core.pop_clip_rect

    style.text = new_text
    style.background2 = new_background2
    style.syntax["function"] = new_link
    view.draw_background = function() end
    view.draw_scrollbar = function() end
    core.push_clip_rect = function() end
    core.pop_clip_rect = function() end
    renderer.draw_rect = function(_, _, _, _, color)
      captured_rect_colors[#captured_rect_colors + 1] = color
    end
    renderer.draw_text = function(font, text, x, y, color, opts)
      captured_text_colors[text] = color
      return x + font:get_width(text, opts)
    end

    view:draw()

    renderer.draw_text = original_draw_text
    renderer.draw_rect = original_draw_rect
    core.push_clip_rect = original_push_clip_rect
    core.pop_clip_rect = original_pop_clip_rect
    style.text = original_text
    style.background2 = original_background2
    style.syntax["function"] = original_link

    test.equal(captured_text_colors["plain"], new_text)
    test.equal(captured_text_colors["code"], new_text)
    test.equal(captured_text_colors["link"], new_link)
    test.ok(#captured_rect_colors > 0)
    test.equal(captured_rect_colors[1], new_background2)
  end)

  test.test("renders strikethrough text", function()
    local view = MarkdownView("~~gone~~ and ~~[linked](https://example.com)~~")
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local plain_fragment
    local linked_fragment
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.text == "gone" then
            plain_fragment = fragment
          elseif fragment.url == "https://example.com" then
            linked_fragment = fragment
          end
        end
      end
    end

    test.not_nil(plain_fragment)
    test.not_nil(linked_fragment)
    test.equal(plain_fragment.font, view:get_font_cache().body.strikethrough)
    test.equal(linked_fragment.font, view:get_font_cache().body.strikethrough)
  end)

  test.test("treats single tilde as plain text", function()
    local view = MarkdownView("single ~ tilde")
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local found_tilde
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.text:find("~", 1, true) then
            found_tilde = true
          end
        end
      end
    end

    test.ok(found_tilde)
  end)

  test.test("treats lone exclamation as plain text", function()
    local view = MarkdownView("Install and profit!")
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local found_exclamation
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.text:find("!", 1, true) then
            found_exclamation = true
          end
        end
      end
    end

    test.ok(found_exclamation)
  end)

  test.test("treats trailing backslash as plain text", function()
    local view = MarkdownView("ends with slash\\")
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local found_backslash
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.text:find("\\", 1, true) then
            found_backslash = true
          end
        end
      end
    end

    test.ok(found_backslash)
  end)

  test.test("parses markdown tables", function()
    local blocks = MarkdownView.parse_blocks([[
| Plugin | Description |
| --- | --- |
| [`ppm`](plugins/ppm.lua?raw=1) | Plugin manager. |
| [`linter`](plugins/linter.lua?raw=1) | Reports diagnostics in the editor. |
]])

    test.equal(#blocks, 1)
    test.equal(blocks[1].type, "table")
    test.equal(#blocks[1].headers, 2)
    test.equal(#blocks[1].rows, 2)
    test.equal(blocks[1].headers[1].text, "Plugin")
    test.equal(blocks[1].rows[1][1].text, "[`ppm`](plugins/ppm.lua?raw=1)")
  end)

  test.test("renders markdown tables with cell links", function()
    local view = MarkdownView([[
| Plugin | Description |
| --- | --- |
| [`ppm`](plugins/ppm.lua?raw=1) | Plugin manager with [docs](https://example.com/docs). |
| [`linter`](plugins/linter.lua?raw=1) | Reports diagnostics in the editor. |
]])
    view.size.x = 640
    view.size.y = 240

    local layout = view:ensure_layout()
    local urls = {}
    for _, command in ipairs(layout.commands) do
      if command.links then
        for _, link in ipairs(command.links) do
          urls[#urls + 1] = link.url
        end
      end
    end

    test.same(urls, {
      "plugins/ppm.lua?raw=1",
      "https://example.com/docs",
      "plugins/linter.lua?raw=1"
    })
    test.ok(layout.content_width > 0)
    test.ok(view:get_scrollable_size() > 0)
  end)

  test.test("keeps oversized table cells inside their columns", function()
    local action = "向下滚动看今日指标、逾期告警、7日双柱图"
    local script = "「『今日待办』展示今日订单、出租率和逾期告警，近7日趋势柱状图和热门车在窄屏下完整展示不裁切。」"
    local url = "https://example.com/api/v2/orders/management/very_long_segment_123456"
    for _, width in ipairs { 180, 760, 1400 } do
      local view = MarkdownView("| Time | Action | Script |\n| --- | --- | --- |\n"
        .. "| 08:50 | " .. action .. " | " .. script .. " |\n"
        .. "| 09:40 | `" .. url .. "` | Next column text |\n"
        .. "| 10:00 | a**very_long_token**with_no_break_points | Mixed styles |")
      view.size.x, view.size.y = width, 300
      local layout = view:ensure_layout()
      local dividers = {}
      local border = math.max(style.divider_size, 1)
      for _, draw in ipairs(layout.commands) do
        if draw.type == "rect" and draw.width == border and draw.height > border then
          dividers[#dividers + 1] = draw.x
        end
      end
      table.sort(dividers)
      test.equal(#dividers, 4)
      for _, draw in ipairs(layout.commands) do
        if draw.type == "text" then
          local col = 1
          while col < 3 and draw.x >= dividers[col + 1] do col = col + 1 end
          local right = draw.x
          for _, fragment in ipairs(draw.fragments) do
            right = right + fragment.font:get_width(fragment.text)
          end
          test.ok(draw.x >= dividers[col] + border)
          test.ok(right <= dividers[col + 1], "text crosses a table divider")
        end
      end
      test.ok(layout.content_width >= dividers[4] + border)
      if width == 180 then
        test.ok(layout.content_width > layout.width)
        test.ok(view:get_h_scrollable_size() > view.size.x)
      end
      view.selection_anchor, view.selection_cursor = 1, #view.text + 1
      local copied = view:get_selected_text()
      test.contains(copied, action)
      test.contains(copied, script)
      test.contains(copied, url)
      test.contains(copied, "avery_long_tokenwith_no_break_points")
    end
  end)

  test.test("wraps table text naturally without changing copied text", function()
    local samples = {
      { string.rep("「甲乙丙丁戊己庚辛壬癸」、", 6) },
      { "`one  two three  four five six seven eight nine ten`",
        "one  two three  four five six seven eight nine ten" },
      { string.rep("甲乙**丙丁**戊己é👩‍💻", 5), string.rep("甲乙丙丁戊己é👩‍💻", 5) },
      { "[" .. string.rep("中文链接标签", 8) .. "](https://example.com)",
        string.rep("中文链接标签", 8), "https://example.com" }
    }
    for _, sample in ipairs(samples) do
      local view = MarkdownView("| Header | B |\n| --- | --- |\n| " .. sample[1] .. " | |")
      view.size.x, view.size.y = 180, 400
      local commands = {}
      for _, draw in ipairs(view:ensure_layout().commands) do
        if draw.type == "text" and #draw.fragments > 0 then
          commands[#commands + 1] = draw
        end
      end
      test.ok(#commands > 3, "table cell did not wrap")
      local first, last = commands[3], commands[#commands]
      local last_width = 0
      for _, fragment in ipairs(last.fragments) do last_width = last_width + fragment.width end
      local ox, oy = view:get_content_offset()
      view.selection_anchor = view:get_text_position_at(
        ox + style.padding.x + first.x, oy + style.padding.y + first.y + first.height / 2)
      view.selection_cursor = view:get_text_position_at(
        ox + style.padding.x + last.x + last_width + 1,
        oy + style.padding.y + last.y + last.height / 2)
      test.equal(view:get_selected_text(), sample[2] or sample[1])
      if sample[3] then
        for i = 3, #commands do
          local draw = commands[i]
          local link = draw.links[1]
          test.equal(view:get_link_at(ox + style.padding.x + link.x + link.width / 2,
            oy + style.padding.y + link.y + link.height / 2), sample[3])
        end
      end
      if not sample[2] then
        for i = 3, #commands do
          test.equal(#commands[i].fragments, 1, "CJK drawing should be coalesced per line")
          local text = commands[i].fragments[1].text
          test.not_ok(text:match("^」") or text:match("^、") or text:match("「$"))
        end
      end
    end
  end)

  test.test("preserves strikethrough styles in table headers", function()
    for _, case in ipairs {
      { "~~Title~~", "bold_strikethrough" },
      { "~~**Title**~~", "bold_strikethrough" },
      { "~~*Title*~~", "bold_italic_strikethrough" },
      { "~~***Title***~~", "bold_italic_strikethrough" },
      { "~~`Title`~~", "code_strikethrough" }
    } do
      local view = MarkdownView("| " .. case[1] .. " | Value |\n| --- | --- |\n| Test | 123 |")
      view.size.x, view.size.y = 420, 240
      local found
      for _, draw in ipairs(view:ensure_layout().commands) do
        for _, fragment in ipairs(draw.fragments or {}) do
          if fragment.text == "Title" then
            test.equal(fragment.font, view:get_font_cache().body[case[2]])
            found = true
          end
        end
      end
      test.ok(found)
    end
  end)

  test.test("selects text in each table column after scrolling", function()
    local view = MarkdownView("| A | B | C |\n| :--- | :---: | ---: |\n| Alpha | Beta | Gamma |")
    view.size.x, view.size.y = 420, 240
    local layout = view:ensure_layout()
    for _, scroll in ipairs { 0, 30 } do
      view.scroll.x, view.scroll.to.x = scroll, scroll
      local ox, oy = view:get_content_offset()
      for _, draw in ipairs(layout.commands) do
        local text = draw.fragments and draw.fragments[1].text
        if text == "Alpha" or text == "Beta" or text == "Gamma" then
          local x = ox + style.padding.x + draw.x
          local y = oy + style.padding.y + draw.y + draw.height / 2
          local width = draw.fragments[1].font:get_width(text)
          view:on_mouse_pressed("left", x, y, 1)
          view:on_mouse_moved(x + width + 1, y, width + 1, 0)
          view:on_mouse_released("left", x + width + 1, y)
          test.equal(view:get_selected_text(), text)
          view.selection_anchor, view.selection_cursor = view.selection_cursor, view.selection_anchor
          test.equal(view:get_selected_text(), text)
        end
      end
    end
  end)

  test.test("renders task list markers as checkboxes", function()
    local view = MarkdownView([[
- [ ] Open task
- [x] Done task
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local markers = {}
    for _, command in ipairs(layout.commands) do
      if command.type == "checkbox" then
        markers[#markers + 1] = {
          checked = command.checked,
          width = command.width,
          height = command.height
        }
      end
    end

    test.equal(#markers, 2)
    test.equal(markers[1].checked, false)
    test.equal(markers[2].checked, true)
    test.equal(markers[1].width, markers[2].width)
    test.equal(markers[1].height, markers[2].height)
  end)

  test.test("renders nested list items with increasing indent", function()
    local view = MarkdownView([[
- [ ] Parent
  - [x] Child
    - [ ] Grandchild
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local xs = {}
    for _, command in ipairs(layout.commands) do
      if command.type == "checkbox" then
        xs[#xs + 1] = command.x
      end
    end

    table.sort(xs)
    test.equal(#xs, 3)
    test.ok(xs[2] > xs[1])
    test.ok(xs[3] > xs[2])
  end)

  test.test("renders nested bullets instead of indented code for marker-aligned children", function()
    local view = MarkdownView([[
*   Parent

    *   Linux path
    *   Windows path
]])
    view.size.x = 420
    view.size.y = 240

    local bullets = {}
    local code_lines = 0
    for _, command in ipairs(view:ensure_layout().commands) do
      if command.type == "text" and command.fragments[1] then
        if command.fragments[1].text == "\226\128\162" then
          bullets[#bullets + 1] = command.x
        end
        if command.tabbed then
          code_lines = code_lines + 1
        end
      end
    end

    table.sort(bullets)
    test.equal(#bullets, 3)
    test.ok(bullets[2] > bullets[1])
    test.equal(code_lines, 0)
  end)

  test.test("renders hard line breaks as separate lines", function()
    local view = MarkdownView([[
First line  
Second line
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local text_commands = {}
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        text_commands[#text_commands + 1] = command
      end
    end

    test.ok(#text_commands >= 2)
    test.ok(text_commands[2].y > text_commands[1].y)
  end)

  test.test("renders inline images inside paragraphs", function(context)
    local image_path = context.project_temp_root .. PATHSEP .. "icon.png"
    local source_path = context.project_temp_root .. PATHSEP .. "inline-image.md"
    write_file(image_path, "not-a-real-png")
    write_file(source_path, "Start ![Icon](icon.png) end\n")

    local original_load_image = canvas.load_image
    local loaded_path
    canvas.load_image = function(path)
      loaded_path = path
      return {
        get_size = function()
          return 64, 32
        end,
        scaled = function(_, width, height)
          return {
            get_size = function()
              return width, height
            end
          }
        end
      }
    end

    local view = MarkdownView(source_path)
    view.size.x = 420
    view.size.y = 240
    local layout = view:ensure_layout()
    canvas.load_image = original_load_image

    local inline_image
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.type == "image" then
            inline_image = fragment
          end
        end
      end
    end

    test.equal(loaded_path, image_path)
    test.not_nil(inline_image)
    test.ok(inline_image.width > 0)
    test.ok(inline_image.height > 0)
  end)

  test.test("inline code backgrounds leave surrounding whitespace outside the span", function()
    local original_draw_rect = renderer.draw_rect
    local original_draw_text = renderer.draw_text
    local original_push_clip_rect = core.push_clip_rect
    local original_pop_clip_rect = core.pop_clip_rect
    local rectangles, text_runs
    renderer.draw_rect = function(x, _, width, _, color)
      if color == style.background2 then
        rectangles[#rectangles + 1] = { x = x, width = width }
      end
    end
    renderer.draw_text = function(font, text, x, _, _, options)
      local width = font:get_width(text, options)
      text_runs[#text_runs + 1] = { text = text, x = x, width = width }
      return x + width
    end
    core.push_clip_rect = function() end
    core.pop_clip_rect = function() end

    local ok, err = pcall(function()
      for _, scale in ipairs { 1, 1.25, 2 } do
        local font = scale ~= 1 and style.code_font:copy(style.code_font:get_size() * scale) or nil
        for _, width in ipairs { 90, 420 } do
          for _, sample in ipairs {
            { text = "text `code` text", code = { "code" } },
            { text = "text(`code`),`other` text", code = { "code", "other" } },
            { text = "text ``code ` span`` text", code = { "code ` span" } },
            { text = "text `  code  ` text", code = { " code " } },
            { text = "text `  ` text", code = { "  " } }
          } do
            local view = MarkdownView({ text = sample.text, font = font })
            rectangles, text_runs = {}, {}
            view:draw_at(37, 19, width, 400)
            local code_runs, code_texts = {}, {}
            for _, run in ipairs(text_runs) do
              for _, text in ipairs(sample.code) do
                if run.text == text then
                  code_runs[#code_runs + 1] = run
                  code_texts[#code_texts + 1] = run.text
                  break
                end
              end
            end
            test.same(code_texts, sample.code)
            test.equal(#rectangles, #code_runs)
            for i, run in ipairs(code_runs) do
              test.near(rectangles[i].x, run.x, 1e-6, sample.text .. " background start")
              test.near(rectangles[i].width, run.width, 1e-6, sample.text .. " background width")
            end
          end
        end
      end
    end)

    renderer.draw_rect = original_draw_rect
    renderer.draw_text = original_draw_text
    core.push_clip_rect = original_push_clip_rect
    core.pop_clip_rect = original_pop_clip_rect
    if not ok then error(err, 0) end
  end)

  test.test("supports multi-backtick code spans and link titles", function()
    local view = MarkdownView("``code ` span`` and [link](https://example.com/a_(b) \"Title\")")
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local code_texts = {}
    local link_fragment
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.font == view:get_font_cache().body.code then
            code_texts[#code_texts + 1] = fragment.text
          elseif fragment.url == "https://example.com/a_(b)" then
            link_fragment = fragment
          end
        end
      end
    end

    test.same(code_texts, { "code ` span" })
    test.not_nil(link_fragment)
  end)

  test.test("keeps inline code spans as a single wrapped fragment", function()
    local view = MarkdownView('* 32 bit: `cmake -G "Visual Studio 12 2013" -DCMAKE_BUILD_TYPE=Release ..`')
    view.size.x = 420
    view.size.y = 240

    local code_fragments = {}
    for _, command in ipairs(view:ensure_layout().commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.font == view:get_font_cache().body.code then
            code_fragments[#code_fragments + 1] = fragment.text
          end
        end
      end
    end

    test.same(code_fragments, {
      'cmake -G "Visual Studio 12 2013" -DCMAKE_BUILD_TYPE=Release ..'
    })
  end)

  test.test("resolves inline links split across soft line breaks", function()
    local view = MarkdownView([[
- the [Mbed TLS mailing-list
  archives](https://lists.trustedfirmware.org/archives/list/mbed-tls@lists.trustedfirmware.org/).
]])
    view.size.x = 640
    view.size.y = 240

    local layout = view:ensure_layout()
    local found
    for _, command in ipairs(layout.commands) do
      if command.links then
        for _, link in ipairs(command.links) do
          if link.url == "https://lists.trustedfirmware.org/archives/list/mbed-tls@lists.trustedfirmware.org/" then
            found = true
          end
        end
      end
    end

    test.ok(found)
  end)

  test.test("resolves bare URLs after intraword underscores", function()
    local view = MarkdownView("The API can be found in SDL_net.h and online at https://wiki.libsdl.org/SDL3_net")
    view.size.x = 640
    view.size.y = 240

    local layout = view:ensure_layout()
    local found
    local saw_filename
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.text:find("SDL_net%.h") then
            saw_filename = true
          end
        end
      end
      if command.links then
        for _, link in ipairs(command.links) do
          if link.url == "https://wiki.libsdl.org/SDL3_net" then
            found = true
          end
        end
      end
    end

    test.ok(saw_filename)
    test.ok(found)
  end)

  test.test("renders table alignment markers", function()
    local view = MarkdownView([[
| Left | Right |
| :--- | ---: |
| a | b |
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local positions = {}
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        local text = command.fragments[1] and command.fragments[1].text
        if text == "a" or text == "b" then
          positions[text] = command.x
        end
      end
    end

    test.not_nil(positions["a"])
    test.not_nil(positions["b"])
    test.ok(positions["b"] > positions["a"])
  end)

  test.test("renders footnote references and anchors", function()
    local view = MarkdownView([[
Text with a footnote.[^note]

[^note]: Footnote body
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local found_ref
    for _, command in ipairs(layout.commands) do
      if command.links then
        for _, link in ipairs(command.links) do
          if link.url == "#footnote-note" then
            found_ref = link
          end
        end
      end
    end

    test.not_nil(found_ref)
    test.not_nil(layout.anchors["footnote-note"])
    view:open_link("#footnote-note")
    test.equal(view.scroll.to.y, layout.anchors["footnote-note"])
  end)

  test.test("renders images inside markdown tables", function(context)
    local preview_dir = context.project_temp_root .. PATHSEP .. "previews"
    local source_path = context.project_temp_root .. PATHSEP .. "colors.md"
    local preview_path = preview_dir .. PATHSEP .. "abyss.svg"
    local ok, err = common.mkdirp(preview_dir)
    test.ok(ok, err)
    write_file(preview_path, "<svg></svg>")
    write_file(source_path, [[
| Theme | Preview |
| --- | --- |
| [abyss](colors/abyss.lua?raw=1) | ![abyss_preview](previews/abyss.svg) |
]])

    local original_load_image = canvas.load_image
    local loaded_path
    canvas.load_image = function(path)
      loaded_path = path
      return {
        get_size = function()
          return 96, 48
        end,
        scaled = function(_, width, height)
          return {
            get_size = function()
              return width, height
            end
          }
        end
      }
    end

    local view = MarkdownView(source_path)
    view.size.x = 640
    view.size.y = 240

    local layout = view:ensure_layout()
    canvas.load_image = original_load_image

    local image_command
    for _, command in ipairs(layout.commands) do
      if command.type == "image" then
        image_command = command
        break
      end
    end

    test.equal(loaded_path, preview_path)
    test.not_nil(image_command)
    test.equal(image_command.width, 96)
    test.equal(image_command.height, 48)
  end)

  test.test("renders project-local markdown images", function(context)
    local image_path = context.project_temp_root .. PATHSEP .. "diagram.png"
    local source_path = context.project_temp_root .. PATHSEP .. "source.md"
    write_file(image_path, "not-a-real-png")
    write_file(source_path, "![Diagram](diagram.png)\n")

    local original_load_image = canvas.load_image
    local loaded_path
    canvas.load_image = function(path)
      loaded_path = path
      return {
        get_size = function()
          return 800, 400
        end,
        scaled = function(_, width, height)
          return {
            get_size = function()
              return width, height
            end
          }
        end
      }
    end

    local view = MarkdownView(source_path)
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    canvas.load_image = original_load_image

    test.equal(loaded_path, image_path)
    test.equal(layout.commands[1].type, "image")
    test.equal(layout.commands[1].x, 0)
    test.equal(layout.commands[1].width, layout.width)
    test.equal(layout.commands[1].height, math.floor(400 * (layout.width / 800)))
    test.equal(layout.commands[1].image_url, "diagram.png")
  end)

  test.test("downloads remote markdown images to the cache", function()
    local http = require "core.http"
    local original_download = http.download
    local original_load_image = canvas.load_image
    local download_opts
    local loaded_path

    http.download = function(url, options)
      download_opts = {
        url = url,
        directory = options.directory,
        filename = options.filename
      }
      if not system.get_file_info(options.directory) then
        local ok, err = common.mkdirp(options.directory)
        test.ok(ok, err)
      end
      local path = options.directory .. PATHSEP .. options.filename
      write_file(path, "downloaded-image")
      options.on_done(true, nil, path, {
        status = 200,
        headers = {},
        url = url
      })
    end

    canvas.load_image = function(path)
      loaded_path = path
      return {
        get_size = function()
          return 320, 160
        end,
        scaled = function(_, width, height)
          return {
            get_size = function()
              return width, height
            end
          }
        end
      }
    end

    local view = MarkdownView("![Remote](https://example.com/assets/diagram.png)")
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()

    http.download = original_download
    canvas.load_image = original_load_image

    test.not_nil(download_opts)
    test.equal(download_opts.url, "https://example.com/assets/diagram.png")
    test.equal(download_opts.directory, USERDIR .. PATHSEP .. "cache")
    test.equal(loaded_path, download_opts.directory .. PATHSEP .. download_opts.filename)
    test.equal(layout.commands[1].type, "image")

    if loaded_path and system.get_file_info(loaded_path) then
      local ok, err = common.rm(loaded_path)
      test.ok(ok, err)
    end
  end)

  test.test("does not load remote markdown images without net", function()
    local original_net = rawget(_G, "net")
    local original_require = rawget(_G, "require")
    local original_load_image = canvas.load_image
    local required_http = false
    local loaded_path

    rawset(_G, "net", nil)
    rawset(_G, "require", function(module)
      if module == "core.http" then
        required_http = true
      end
      return original_require(module)
    end)
    canvas.load_image = function(path)
      loaded_path = path
      return original_load_image(path)
    end

    local view = MarkdownView("![Remote](https://example.com/assets/diagram.png)")
    view.size.x = 420
    view.size.y = 240
    local layout
    local ok, err = pcall(function()
      layout = view:ensure_layout()
    end)

    rawset(_G, "net", original_net)
    rawset(_G, "require", original_require)
    canvas.load_image = original_load_image

    test.ok(ok, err)
    test.equal(required_http, false)
    test.equal(loaded_path, nil)
    test.not_equal(layout.commands[1].type, "image")
  end)

  test.test("renders linked image reference rows and opens their target link", function()
    local http = require "core.http"
    local original_download = http.download
    local original_load_image = canvas.load_image
    local download_opts = {}
    local opened

    http.download = function(url, options)
      download_opts[#download_opts + 1] = {
        url = url,
        directory = options.directory,
        filename = options.filename
      }
      if not system.get_file_info(options.directory) then
        local ok, err = common.mkdirp(options.directory)
        test.ok(ok, err)
      end
      local path = options.directory .. PATHSEP .. options.filename
      write_file(path, "downloaded-image")
      options.on_done(true, nil, path, {
        status = 200,
        headers = {},
        url = url
      })
    end

    canvas.load_image = function()
      return {
        get_size = function()
          return 140, 40
        end,
        scaled = function(_, width, height)
          return {
            get_size = function()
              return width, height
            end
          }
        end
      }
    end

    local view = MarkdownView([=[
[![Build Rolling]](https://github.com/pragtical/pragtical/actions/workflows/rolling.yml)
[![Discord]](https://discord.gg/8V2yJtn3Fc)

[Build Rolling]: https://github.com/pragtical/pragtical/actions/workflows/rolling.yml/badge.svg
[Discord]: https://discord.com/api/guilds/1285023036071743542/widget.png?style=shield
]=])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local first_image = layout.commands[1]
    local second_image = layout.commands[2]
    test.equal(first_image.type, "image")
    test.equal(second_image.type, "image")
    test.equal(first_image.x, 0)
    test.ok(first_image.y > 0)
    test.ok(second_image.x > first_image.x)
    test.equal(second_image.y, first_image.y)
    test.equal(first_image.link_url, "https://github.com/pragtical/pragtical/actions/workflows/rolling.yml")
    test.equal(second_image.link_url, "https://discord.gg/8V2yJtn3Fc")
    test.equal(first_image.image_url, "https://github.com/pragtical/pragtical/actions/workflows/rolling.yml/badge.svg")
    test.equal(second_image.image_url, "https://discord.com/api/guilds/1285023036071743542/widget.png?style=shield")
    test.equal(#download_opts, 2)
    test.equal(download_opts[1].url, "https://github.com/pragtical/pragtical/actions/workflows/rolling.yml/badge.svg")
    test.equal(download_opts[2].url, "https://discord.com/api/guilds/1285023036071743542/widget.png?style=shield")

    local original_open_in_system = common.open_in_system
    common.open_in_system = function(url)
      opened = url
      return true
    end

    local x = view.position.x + style.padding.x + second_image.x + 1
    local y = view.position.y + style.padding.y + second_image.y + 1
    local target = view:get_context_target_at(x, y)
    test.equal(target.link_url, "https://discord.gg/8V2yJtn3Fc")
    test.equal(target.image_url, "https://discord.com/api/guilds/1285023036071743542/widget.png?style=shield")
    view.markdown_context_target = target
    core.set_active_view(view)
    system.set_clipboard("")
    test.equal(command.perform("markdown-view:copy-link"), true)
    test.equal(system.get_clipboard(), target.link_url)
    system.set_clipboard("")
    test.equal(command.perform("markdown-view:copy-image-link"), true)
    test.equal(system.get_clipboard(), target.image_url)

    view:on_mouse_moved(x, y, 0, 0)
    test.equal(view.cursor, "hand")
    view:on_mouse_pressed("left", x, y, 1)

    common.open_in_system = original_open_in_system
    http.download = original_download
    canvas.load_image = original_load_image

    test.equal(opened, "https://discord.gg/8V2yJtn3Fc")

    for _, item in ipairs(download_opts) do
      local cache_path = item.directory .. PATHSEP .. item.filename
      if system.get_file_info(cache_path) then
        local ok, err = common.rm(cache_path)
        test.ok(ok, err)
      end
    end
  end)

  test.test("resolves inline and reference links", function()
    local view = MarkdownView([[
[inline](https://example.com) and [docs][ref]
For more detailed instructions visit: https://pragtical.dev/docs/setup/building

[ref]: https://example.org
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local urls = {}
    for _, command in ipairs(layout.commands) do
      if command.links then
        for _, link in ipairs(command.links) do
          urls[#urls + 1] = link.url
        end
      end
    end

    test.same(urls, {
      "https://example.com",
      "https://example.org",
      "https://pragtical.dev/docs/setup/building"
    })

    local first_link_fragment
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.url == "https://example.com" then
            first_link_fragment = fragment
            break
          end
        end
      end
    end

    test.not_nil(first_link_fragment)
    test.equal(MarkdownView.resolve_color(first_link_fragment.color), style.syntax["function"])
  end)

  test.test("resolves bold reference links", function()
    local view = MarkdownView([[
**[Get Pragtical]**

[Get Pragtical]: https://github.com/pragtical/pragtical/releases
]])
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local target
    for _, command in ipairs(layout.commands) do
      if command.links and command.links[1] then
        target = command.links[1]
        break
      end
    end

    test.not_nil(target)
    test.equal(target.url, "https://github.com/pragtical/pragtical/releases")

    local link_fragment
    for _, command in ipairs(layout.commands) do
      if command.type == "text" then
        for _, fragment in ipairs(command.fragments) do
          if fragment.url == target.url then
            link_fragment = fragment
            break
          end
        end
      end
    end

    test.not_nil(link_fragment)
    test.equal(link_fragment.font, view:get_font_cache().body.bold)
  end)

  test.test("opens clicked links in the system browser", function()
    local view = MarkdownView("[inline](https://example.com)")
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local target
    for _, command in ipairs(layout.commands) do
      if command.links and command.links[1] then
        target = command.links[1]
        break
      end
    end

    test.not_nil(target)

    local opened
    local original = common.open_in_system
    local original_show_tooltip = core.status_view.show_tooltip
    local original_remove_tooltip = core.status_view.remove_tooltip
    local tooltip
    local tooltip_removed = 0
    common.open_in_system = function(url)
      opened = url
      return true
    end
    core.status_view.show_tooltip = function(_, text)
      tooltip = text
    end
    core.status_view.remove_tooltip = function()
      tooltip_removed = tooltip_removed + 1
      tooltip = nil
    end

    local x = view.position.x + style.padding.x + target.x + 1
    local y = view.position.y + style.padding.y + target.y + 1
    local context_target = view:get_context_target_at(x, y)
    test.equal(context_target.link_url, "https://example.com")
    test.equal(context_target.image_url, nil)
    view.markdown_context_target = context_target
    core.set_active_view(view)
    system.set_clipboard("")
    test.equal(command.perform("markdown-view:copy-link"), true)
    test.equal(system.get_clipboard(), "https://example.com")

    view:on_mouse_moved(x, y, 0, 0)
    test.equal(view.cursor, "hand")
    test.equal(tooltip, "Open https://example.com")
    view:on_mouse_pressed("left", x, y, 1)
    test.equal(opened, "https://example.com")
    view:on_mouse_left()
    test.equal(tooltip_removed, 1)

    common.open_in_system = original
    core.status_view.show_tooltip = original_show_tooltip
    core.status_view.remove_tooltip = original_remove_tooltip
  end)

  test.test("opens project markdown links in a new preview", function(context)
    local target_path = context.project_temp_root .. PATHSEP .. "target.md"
    local source_path = context.project_temp_root .. PATHSEP .. "source.md"
    write_file(target_path, "# Target\n")
    write_file(source_path, "[Preview][doc]\n\n[doc]: target.md\n")

    local view = MarkdownView(source_path)
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local target = layout.commands[1].links[1]
    test.not_nil(target)

    local opened_markdown
    local opened_file
    local opened_external
    local original_open_markdown = core.open_markdown
    local original_open_file = core.open_file
    local original_open_in_system = common.open_in_system

    core.open_markdown = function(path)
      opened_markdown = path
    end
    core.open_file = function(path)
      opened_file = path
    end
    common.open_in_system = function(url)
      opened_external = url
    end

    local x = view.position.x + style.padding.x + target.x + 1
    local y = view.position.y + style.padding.y + target.y + 1
    view:on_mouse_pressed("left", x, y, 1)

    core.open_markdown = original_open_markdown
    core.open_file = original_open_file
    common.open_in_system = original_open_in_system

    test.equal(opened_markdown, target_path)
    test.is_nil(opened_file)
    test.is_nil(opened_external)
  end)

  test.test("opens project file links in the editor", function(context)
    local target_path = context.project_temp_root .. PATHSEP .. "notes.txt"
    local source_path = context.project_temp_root .. PATHSEP .. "source.md"
    write_file(target_path, "notes\n")
    write_file(source_path, "[Notes](notes.txt)\n")

    local view = MarkdownView(source_path)
    view.size.x = 420
    view.size.y = 240

    local layout = view:ensure_layout()
    local target = layout.commands[1].links[1]
    test.not_nil(target)

    local opened_markdown
    local opened_file
    local opened_external
    local original_open_markdown = core.open_markdown
    local original_open_file = core.open_file
    local original_open_in_system = common.open_in_system

    core.open_markdown = function(path)
      opened_markdown = path
    end
    core.open_file = function(path)
      opened_file = path
    end
    common.open_in_system = function(url)
      opened_external = url
    end

    local x = view.position.x + style.padding.x + target.x + 1
    local y = view.position.y + style.padding.y + target.y + 1
    view:on_mouse_pressed("left", x, y, 1)

    core.open_markdown = original_open_markdown
    core.open_file = original_open_file
    common.open_in_system = original_open_in_system

    test.equal(opened_file, target_path)
    test.is_nil(opened_markdown)
    test.is_nil(opened_external)
  end)

  test.test("opens markdown files as text docs", function(context)
    local path = context.temp_root .. PATHSEP .. "opened.md"
    write_file(path, "# Opened\n\nFrom core.open_file.\n")

    local node = core.root_view:get_active_node_default()
    local view = core.open_file(path)
    test.ok(view:extends(DocView))
    node:close_view(core.root_view.root_node, view)
  end)

  test.test("shows document context items based on markdown support", function(context)
    local contextmenu = require "plugins.contextmenu"
    local divider = contextmenu.DIVIDER

    local function shown_items_for(path)
      write_file(path, "# Context menu\n")
      local view = core.open_file(path)
      test.ok(view:extends(DocView))
      test.equal(contextmenu:show(0, 0), true)

      local items = {}
      for index, item in ipairs(contextmenu.items) do
        items[index] = item
      end
      contextmenu:hide()
      return items
    end

    local function item_index(items, text)
      for index, item in ipairs(items) do
        if item ~= divider and item.text == text then
          return index
        end
      end
    end

    local function assert_normalized(items)
      test.not_equal(items[1], divider)
      test.not_equal(items[#items], divider)
      for index = 2, #items do
        test.not_ok(
          items[index - 1] == divider and items[index] == divider,
          "context menu contains adjacent dividers"
        )
      end
    end

    for _, extension in ipairs { "md", "markdown" } do
      local items = shown_items_for(
        context.temp_root .. PATHSEP .. "context-menu." .. extension
      )
      local preview_index = item_index(items, "Preview Markdown")
      local find_index = item_index(items, "Find")
      local replace_index = item_index(items, "Replace")

      test.not_nil(preview_index)
      test.not_nil(find_index)
      test.not_nil(replace_index)
      test.ok(preview_index < find_index)
      test.ok(find_index < replace_index)
      assert_normalized(items)
    end

    local items = shown_items_for(
      context.temp_root .. PATHSEP .. "context-menu.txt"
    )
    local reset_index = item_index(items, "Font Reset")
    local find_index = item_index(items, "Find")
    local replace_index = item_index(items, "Replace")

    test.is_nil(item_index(items, "Preview Markdown"))
    test.not_nil(reset_index, "Scale context items should be enabled")
    test.not_nil(find_index)
    test.not_nil(replace_index)
    test.equal(items[reset_index + 1], divider)
    test.equal(find_index, reset_index + 2)
    test.equal(replace_index, find_index + 1)
    assert_normalized(items)
  end)

  test.test("previews the active markdown doc", function(context)
    local path = context.temp_root .. PATHSEP .. "preview.md"
    write_file(path, "# Preview\n\nInitial text.\n")

    local doc_view = core.open_file(path)
    test.ok(doc_view:extends(DocView))
    test.ok(command.is_valid("markdown-view:preview"))

    doc_view.doc:insert(3, 1, "Unsaved change.\n")
    command.perform("markdown-view:preview")

    local preview
    for _, view in ipairs(core.root_view.root_node:get_children()) do
      if view:extends(MarkdownView) and view.linked_doc == doc_view.doc then
        preview = view
        break
      end
    end

    test.not_nil(preview)
    test.equal(preview:get_name(), "preview.md Preview")
    preview:update()
    test.match(preview.text, "Unsaved change")

    local preview_node = core.root_view.root_node:get_node_for_view(preview)
    local doc_node = core.root_view.root_node:get_node_for_view(doc_view)
    preview_node:close_view(core.root_view.root_node, preview)
    doc_node:close_view(core.root_view.root_node, doc_view)
  end)

  test.test("places markdown previews according to config.markdown_preview_mode", function(context)
    local path = context.temp_root .. PATHSEP .. "preview-placement.md"
    write_file(path, "# Preview\n")

    local original_mode = config.markdown_preview_mode
    local modes = {
      right = "right",
      left = "left",
      top = "up",
      bottom = "down",
      newtab = "newtab"
    }

    for mode, direction in pairs(modes) do
      config.markdown_preview_mode = mode
      local doc_view = core.open_file(path)
      local doc_node = core.root_view.root_node:get_node_for_view(doc_view)

      command.perform("markdown-view:preview")

      local preview
      for _, view in ipairs(core.root_view.root_node:get_children()) do
        if view:extends(MarkdownView) and view.linked_doc == doc_view.doc then
          preview = view
          break
        end
      end

      test.not_nil(preview, mode)
      local preview_node = core.root_view.root_node:get_node_for_view(preview)
      if direction == "newtab" then
        test.equal(preview_node, doc_node)
      else
        local parent = preview_node:get_parent_node(core.root_view.root_node)
        test.not_nil(parent, mode)
        local split_type = (direction == "left" or direction == "right") and "hsplit" or "vsplit"
        local split_child = (direction == "left" or direction == "up") and parent.a or parent.b
        test.equal(parent.type, split_type)
        test.equal(split_child, preview_node)
      end

      preview_node:close_view(core.root_view.root_node, preview)
      doc_node = core.root_view.root_node:get_node_for_view(doc_view)
      doc_node:close_view(core.root_view.root_node, doc_view)
    end

    config.markdown_preview_mode = original_mode
  end)

  test.test("view raw opens the markdown doc and links standalone previews", function(context)
    local path = context.temp_root .. PATHSEP .. "raw-link.md"
    write_file(path, "# Preview\n\nInitial text.\n")

    local preview = core.open_markdown(path)
    test.not_nil(preview)
    test.is_nil(preview.linked_doc)

    local preview_node = core.root_view.root_node:get_node_for_view(preview)
    preview_node:set_active_view(preview)

    test.ok(command.is_valid("markdown-view:view-raw"))
    command.perform("markdown-view:view-raw")

    local raw_view = core.root_view.root_node:get_node_for_view(core.active_view).active_view
    test.ok(raw_view:extends(DocView))
    test.equal(common.normalize_path(raw_view.doc.abs_filename), common.normalize_path(path))
    test.equal(common.normalize_path(preview.linked_doc.abs_filename), common.normalize_path(path))

    raw_view.doc:insert(3, 1, "Linked text.\n")
    preview:update()
    test.match(preview.text, "Linked text")
  end)

  test.test("view raw focuses an already open markdown doc", function(context)
    local path = context.temp_root .. PATHSEP .. "raw-existing.md"
    write_file(path, "# Preview\n\nInitial text.\n")

    local raw_view = core.open_file(path)
    test.ok(raw_view:extends(DocView))
    local doc_node = core.root_view.root_node:get_node_for_view(raw_view)
    local preview = doc_node:split("right", MarkdownView(path)).active_view
    test.ok(preview:extends(MarkdownView))
    test.is_nil(preview.linked_doc)

    local preview_node = core.root_view.root_node:get_node_for_view(preview)
    preview_node:set_active_view(preview)
    command.perform("markdown-view:view-raw")

    test.ok(core.active_view:extends(DocView))
    test.equal(core.active_view.doc, raw_view.doc)
    test.equal(preview.linked_doc, core.active_view.doc)
  end)

  test.test("view raw re-establishes the preview doc link", function(context)
    local path = context.temp_root .. PATHSEP .. "raw-relink.md"
    write_file(path, "# Preview\n\nInitial text.\n")

    local raw_view = core.open_file(path)
    local original_doc = raw_view.doc
    local doc_node = core.root_view.root_node:get_node_for_view(raw_view)
    local preview = doc_node:split("right", MarkdownView({
      linked_doc = raw_view.doc,
      path = path,
      title = raw_view.doc:get_name()
    })).active_view
    local preview_node = core.root_view.root_node:get_node_for_view(preview)

    preview_node:set_active_view(preview)
    core.root_view.root_node:get_node_for_view(raw_view):close_view(core.root_view.root_node, raw_view)

    command.perform("markdown-view:view-raw")

    test.ok(core.active_view:extends(DocView))
    test.equal(common.normalize_path(preview.linked_doc.abs_filename), common.normalize_path(path))
    test.equal(common.normalize_path(core.active_view.doc.abs_filename), common.normalize_path(path))
  end)

  test.test("view raw is invalid for markdown previews without a path", function()
    local preview = MarkdownView("# Preview\n\nText only.\n")
    local node = core.root_view:get_active_node_default()
    node:add_view(preview)

    test.equal(core.active_view, preview)
    test.not_ok(command.is_valid("markdown-view:view-raw"))

    core.root_view.root_node:get_node_for_view(preview):close_view(core.root_view.root_node, preview)
  end)

  test.test("view raw places doc views according to config.markdown_preview_mode", function(context)
    local path = context.temp_root .. PATHSEP .. "raw-placement.md"
    write_file(path, "# Preview\n")

    local original_mode = config.markdown_preview_mode
    local modes = {
      right = "left",
      left = "right",
      top = "down",
      bottom = "up",
      newtab = "newtab"
    }

    for mode, direction in pairs(modes) do
      config.markdown_preview_mode = mode
      local node = core.root_view:get_active_node_default()
      local preview = MarkdownView(path)
      node:add_view(preview)
      node = core.root_view.root_node:get_node_for_view(preview)
      node:set_active_view(preview)

      command.perform("markdown-view:view-raw")

      local raw_view = core.active_view
      test.ok(raw_view:extends(DocView), mode)
      local raw_node = core.root_view.root_node:get_node_for_view(raw_view)
      if direction == "newtab" then
        test.equal(raw_node, node)
      else
        local parent = raw_node:get_parent_node(core.root_view.root_node)
        test.not_nil(parent, mode)
        local split_type = (direction == "left" or direction == "right") and "hsplit" or "vsplit"
        local split_child = (direction == "left" or direction == "up") and parent.a or parent.b
        test.equal(parent.type, split_type)
        test.equal(split_child, raw_node)
      end

      raw_node:close_view(core.root_view.root_node, raw_view)
      node = core.root_view.root_node:get_node_for_view(preview)
      node:close_view(core.root_view.root_node, preview)
    end

    config.markdown_preview_mode = original_mode
  end)
end)
