local common = require "core.common"
local core = require "core"
local command = require "core.command"
local config = require "core.config"
local DocView = require "core.docview"
local EmptyView = require "core.emptyview"
local ImageView = require "core.imageview"
local MarkdownView = require "core.markdownview"
local test = require "core.test"

local temp_root
local project_temp_root
local font_fixtures = system.absolute_path(
  common.dirname(debug.getinfo(1, "S").source:gsub("^@", "")) .. "/fixtures/fonts"
) .. PATHSEP

test.describe("graphics apis", function()
  test.before_each(function(context)
    temp_root = USERDIR
      .. PATHSEP .. "graphics-tests-"
      .. system.get_process_id() .. "-"
      .. math.floor(system.get_time() * 1000000)
    local ok, err = common.mkdirp(temp_root)
    test.ok(ok, err)
    context.temp_root = temp_root

    project_temp_root = core.root_project().path
      .. PATHSEP .. "graphics-project-tests-"
      .. system.get_process_id() .. "-"
      .. math.floor(system.get_time() * 1000000)
    ok, err = common.mkdirp(project_temp_root)
    test.ok(ok, err)
    context.project_temp_root = project_temp_root
  end)

  test.after_each(function(context)
    if core.command_view then
      core.command_view:exit(false, true)
    end

    local views = core.root_view.root_node:get_children()
    for i = #views, 1, -1 do
      local view = views[i]
      local remove = false
      if view:extends(ImageView)
          and view.path
          and common.path_belongs_to(view.path, context.project_temp_root) then
        remove = true
      elseif view:extends(DocView)
          and view.doc
          and view.doc.filename
          and common.path_belongs_to(view.doc.filename, context.project_temp_root) then
        remove = true
      elseif context.remove_views then
        for _, removable in ipairs(context.remove_views) do
          if view == removable then
            remove = true
            break
          end
        end
      end

      if remove then
        local node = core.root_view.root_node:get_node_for_view(view)
        if node then
          node:remove_view(core.root_view.root_node, view)
        end
      end
    end

    local keep_output = os.getenv("PRAGTICAL_KEEP_VISUAL_TEST_OUTPUT") == "1"
    if keep_output and context.temp_root then
      print("graphics test output: " .. context.temp_root)
    elseif context.temp_root and system.get_file_info(context.temp_root) then
      local ok, err = common.rm(context.temp_root, true)
      test.ok(ok, err)
    end
    if context.project_temp_root and system.get_file_info(context.project_temp_root) then
      local ok, err = common.rm(context.project_temp_root, true)
      test.ok(ok, err)
    end
  end)

  test.test("rejects invalid polygons after valid points", function()
    local c = canvas.new(8, 8, {0, 0, 0, 255}, false)
    for _, points in ipairs({
      {{0, 0}, {1}}, {{0, 0}, {1, false}}, {{0, 0}, false}
    }) do
      test.error(function() c:draw_poly(points, {255, 255, 255, 255}) end)
    end
    local points = {}
    for i = 1, 16384 do points[i] = {0, 0, 1, 1, 2, 2, 3, 3} end
    test.error(function() c:draw_poly(points, {255, 255, 255, 255}) end,
      "too many points")
    test.not_nil(c:draw_poly({{0, 0}, {6, 0}, {0, 6}}, {255, 255, 255, 255}))
  end)

  test.test("reads polygon arrays without invoking length callbacks", function()
    local c = canvas.new(8, 8, {0, 0, 0, 255}, false)
    local mt = {__len = function() error("polygon length callback invoked") end}
    local points = setmetatable({
      setmetatable({"0", "0"}, mt),
      setmetatable({"6", "0"}, mt),
      setmetatable({"0", "6"}, mt)
    }, mt)
    test.not_nil(c:draw_poly(points, {255, 255, 255, 255}))
  end)

  test.test("exports the documented renwindow, renderer and canvas functions", function()
    for _, name in ipairs({
      "create", "get_size", "get_refresh_rate", "get_renderer_info",
      "set_vsync", "get_color", "set_relative_mouse_mode",
      "get_relative_mouse_mode", "_restore"
    }) do
      test.type(renwindow[name], "function", "missing renwindow." .. name)
    end

    for _, name in ipairs({
      "load", "group", "get_metadata"
    }) do
      test.type(renderer.font[name], "function", "missing renderer.font." .. name)
    end

    for _, name in ipairs({
      "show_debug", "get_size", "begin_frame", "end_frame",
      "set_clip_rect", "draw_rect", "draw_text", "draw_canvas",
      "to_canvas", "draw_poly", "draw_pixels"
    }) do
      test.type(renderer[name], "function", "missing renderer." .. name)
    end

    for _, name in ipairs({
      "new", "load_image", "load_svg_image"
    }) do
      test.type(canvas[name], "function", "missing canvas." .. name)
    end
  end)

  test.test("loads fonts and exposes font metadata", function()
    local font_path = DATADIR .. PATHSEP .. "fonts" .. PATHSEP .. "FiraSans-Regular.ttf"
    local font = renderer.font.load(font_path, 14 * SCALE)
    test.not_nil(font)
    test.ok(font:get_width("Hello") > 0)
    test.ok(font:get_height() > 0)
    test.ok(font:get_size() > 0)
    test.equal(font:get_path(), font_path)

    font:set_tab_size(2)
    local copy = font:copy(18 * SCALE)
    test.not_nil(copy)
    test.ok(copy:get_size() > font:get_size())

    local metadata, err = renderer.font.get_metadata(font_path)
    test.not_nil(metadata, err)
    test.type(metadata, "table")

    local group = renderer.font.group({font, copy})
    local paths = group:get_path()
    test.type(paths, "table")
    test.equal(paths[1], font_path)

    local group_meta = renderer.font.get_metadata(group)
    test.type(group_meta, "table")
  end)

  test.test("renders standalone COLRv1 fills inside composites", function()
    local font = renderer.font.load(font_fixtures .. "color.ttf", 32, {
      system_fallback = false, antialiasing = "grayscale"
    })
    for _, index in ipairs { 0, 1, 2, 3, 5 } do
      local c = canvas.new(64, 64, {0, 0, 0, 255}, true)
      c:draw_text(font, string.uchar(0xE000 + index), 8, 8, {255, 255, 255, 255})
      c:render()
      local pixels, ink, colors = c:get_pixels(0, 0, 64, 64), 0, {}
      for offset = 1, #pixels, 4 do
        local r, g, b = pixels:byte(offset, offset + 2)
        if r + g + b > 0 then
          ink = ink + 1
          colors[pixels:sub(offset, offset + 2)] = true
        end
      end
      test.ok(ink > 100, "empty COLRv1 fill " .. index)
      local count = 0
      for _ in pairs(colors) do count = count + 1 end
      if index ~= 0 then test.ok(count > 3, "gradient should have several colors") end
      test.equal(pixels:sub(1, 4), string.char(0, 0, 0, 255), "fill escaped its mask")
    end
  end)

  test.test("empty glyph bitmaps retain advances and survive font resets", function()
    local font = renderer.font.load(font_fixtures .. "color.ttf", 32, { system_fallback = false })
    for _, size in ipairs { 32, 24, 32 } do
      font:set_size(size)
      for frame = 1, 6 do
        local c = canvas.new(64, 64, {0, 0, 0, 255}, true)
        local text = string.uchar(0xE004)
        test.near(font:get_width(text), size)
        test.near(c:draw_text(font, text, 0, 0, {255, 255, 255, 255}), size)
        c:render()
        test.equal(c:get_pixels(0, 0, 64, 64), string.rep(string.char(0, 0, 0, 255), 64 * 64))
      end
    end
  end)

  test.test("automatic fallback rejects blank coverage and preserves zero-advance marks", function(context)
    test.skip_if(PLATFORM ~= "Linux", "isolated Fontconfig fixture requires Linux")
    local available, fc = pcall(process.start, { "fc-match", "--version" }, {
      stdout = process.REDIRECT_DISCARD, stderr = process.REDIRECT_DISCARD
    })
    test.skip_if(not available or not fc, "Fontconfig tools are unavailable")
    fc:wait(process.WAIT_INFINITE, 0.01)
    local xml = font_fixtures:gsub("&", "&amp;"):gsub("<", "&lt;")
    local fontconfig = context.temp_root .. PATHSEP .. "fonts.conf"
    local f = assert(io.open(fontconfig, "w"))
    local cache_xml = context.temp_root:gsub("&", "&amp;"):gsub("<", "&lt;")
    f:write('<fontconfig><dir>', xml, '</dir><cachedir>', cache_xml,
      '/cache</cachedir><alias><family>Pragtical Test Primary</family><prefer>',
      '<family>Pragtical Test Blank</family><family>Pragtical Test Visible</family>',
      '</prefer></alias></fontconfig>')
    f:close()
    local worker = context.temp_root .. PATHSEP .. "fallback.lua"
    f = assert(io.open(worker, "w"))
    f:write([[
local path = os.getenv("PRAGTICAL_TEST_FONT_DIR")
local font = renderer.font.load(path .. "primary.ttf", 24, {system_fallback = true})
local explicit = renderer.font.group {
  renderer.font.load(path .. "primary.ttf", 24, {system_fallback = false}),
  renderer.font.load(path .. "visible.ttf", 24, {system_fallback = false})
}
local function capture(f, text)
  local c = canvas.new(80, 64, {0, 0, 0, 255}, true)
  c:draw_text(f, text, 8, 12, {255, 255, 255, 255})
  c:render()
  return c:get_pixels(0, 0, 80, 64)
end
for _, text in ipairs {"B", "A" .. string.uchar(0x301), string.uchar(0x301)} do
  assert(math.abs(font:get_width(text) - explicit:get_width(text)) < 0.01,
    string.format("width for %q: native %g, explicit %g", text, font:get_width(text), explicit:get_width(text)))
  local expected = capture(explicit, text)
  assert(expected ~= string.rep(string.char(0, 0, 0, 255), 80 * 64), "empty reference for " .. text)
  assert(capture(font, text) == expected, "different pixels for " .. text)
end
assert(font:get_width(string.uchar(0x301)) == 0)
assert(font:get_width(string.uchar(0x200D)) == 0)
local components = {string.uchar(0x1F680), string.uchar(0x1F3FB), string.uchar(0x1F3FB)}
local sequence = table.concat(components)
local expected_width = 0
for _, scalar in ipairs(components) do expected_width = expected_width + explicit:get_width(scalar) end
for _, text in ipairs {sequence, "A" .. sequence, string.rep("A", 520) .. sequence} do
  local prefix_width = (#text - #sequence) * explicit:get_width("A")
  assert(math.abs(font:get_width(text) - expected_width - prefix_width) < 0.01,
    "unsupported sequence must retain individual fallback glyphs")
  assert(capture(font, text) == capture(explicit, text), "unsupported sequence pixels differ")
end
-- Evict selected-run entries before revisiting an unsupported sequence.
for n = 1, 80 do font:get_width("A" .. string.rep(string.uchar(0x301), n)) end
assert(math.abs(font:get_width(sequence) - expected_width) < 0.01)
print("fallback fixture passed")
]])
    f:close()
    local proc = process.start({ EXEFILE, "run", worker }, {
      stdout = process.REDIRECT_PIPE, stderr = process.REDIRECT_STDOUT,
      env = {
        SDL_VIDEO_DRIVER = "dummy", PRAGTICAL_RENDERER = "surface", PRAGTICAL_SCALE = "1",
        PRAGTICAL_USERDIR = context.temp_root .. PATHSEP .. "profile",
        FONTCONFIG_FILE = fontconfig, PRAGTICAL_TEST_FONT_DIR = font_fixtures
      }
    })
    local output, deadline = {}, system.get_time() + 10
    while proc:running() and system.get_time() < deadline do
      output[#output + 1] = proc:read_stdout(4096) or ""
      coroutine.yield(0.01)
    end
    if proc:running() then proc:kill(); test.fail("font fixture subprocess timed out") end
    output[#output + 1] = proc:read_stdout(4096) or ""
    test.equal(proc:returncode(), 0, table.concat(output))
    test.contains(table.concat(output), "fallback fixture passed")
  end)

  test.test("supports toggling font ligatures", function()
    local font_path = DATADIR .. PATHSEP .. "fonts" .. PATHSEP .. "JetBrainsMono-Regular.ttf"
    local font_plain = renderer.font.load(font_path, 24 * SCALE, { ligatures = false, antialiasing = "grayscale" })
    local font_liga = renderer.font.load(font_path, 24 * SCALE, { ligatures = true, antialiasing = "grayscale" })
    local font_liga_copy = font_liga:copy(24 * SCALE)
    local font_plain_copy = font_liga:copy(24 * SCALE, { ligatures = false, antialiasing = "grayscale" })
    local text = "-> === ffi"

    test.equal(font_plain:get_width(text), font_plain_copy:get_width(text))
    test.equal(font_liga:get_width(text), font_liga_copy:get_width(text))

    local c_plain = canvas.new(180 * SCALE, 48 * SCALE, {0, 0, 0, 255}, true)
    local c_liga = canvas.new(180 * SCALE, 48 * SCALE, {0, 0, 0, 255}, true)
    local plain_x = c_plain:draw_text(font_plain, text, 0, 0, {255, 255, 255, 255})
    local liga_x = c_liga:draw_text(font_liga, text, 0, 0, {255, 255, 255, 255})

    test.equal(plain_x, font_plain:get_width(text))
    test.equal(liga_x, font_liga:get_width(text))

    c_plain:render()
    c_liga:render()
    local pixels_plain = c_plain:get_pixels(0, 0, 180 * SCALE, 48 * SCALE)
    local pixels_liga = c_liga:get_pixels(0, 0, 180 * SCALE, 48 * SCALE)
    test.ok(pixels_plain ~= pixels_liga, "ligature-enabled rendering should differ from plain glyph rendering")
  end)

  test.test("keeps Unicode measurement and drawing consistent with font fallback", function()
    local path = DATADIR .. "/fonts/JetBrainsMono-Regular.ttf"
    local fallback_font = renderer.font.load(DATADIR .. "/fonts/FiraSans-Regular.ttf", 24 * SCALE)
    for _, fallback in ipairs { false, true } do
      for _, ligatures in ipairs { false, true } do
        local font = renderer.font.load(path, 24 * SCALE, {
          system_fallback = fallback, ligatures = ligatures, antialiasing = "grayscale"
        })
        local copy = font:copy(24 * SCALE)
        local group = renderer.font.group { font, fallback_font }
        for _, text in ipairs {
          "ASCII -> ffi", "é Á", "中文 한글", "👩🏽‍💻 🇺🇸 ⚙️", "العربية", "क्‍ष",
          "a" .. string.uchar(0x10FFFF) .. "b"
        } do
          for _, selected in ipairs { font, copy, group } do
            local c = canvas.new(600 * SCALE, 70 * SCALE, {0, 0, 0, 255}, true)
            local width = selected:get_width(text)
            local pen = c:draw_text(selected, text, 0, 0, {255, 255, 255, 255})
            test.ok(math.abs(pen - width) < 0.001, "inconsistent width for " .. text)
            c:render()
          end
          test.equal(copy:get_width(text), font:get_width(text))
        end
        local resized = font:copy(36 * SCALE)
        test.ok(resized:get_width("é 中文") > font:get_width("é 中文"))
      end
    end
    collectgarbage("collect")
  end)

  test.test("keeps emoji fallback independent of previously discovered text fonts", function()
    local path = DATADIR .. "/fonts/JetBrainsMono-Regular.ttf"
    local function new_font()
      return renderer.font.load(path, 24 * SCALE, {antialiasing = "grayscale"})
    end
    local function capture(font)
      local c = canvas.new(600, 70, {0, 0, 0, 255}, true)
      c:draw_text(font, "😀😉🤩🫡👩‍💻🇺🇸⚙️", 0, 0, {255, 255, 255, 255})
      c:render()
      return c:get_pixels(0, 0, 600, 70)
    end
    local direct, after_text = new_font(), new_font()
    local expected = capture(direct)
    -- These scripts and symbols also occur in CodeMirror's bundled language data.
    after_text:get_width("خ•␍␤⇚機能フィーチャ기능โครงสร้างหลักಹೆಚ್ಚಳగుణముਮੁਹਾਂਦਰਾरूपरेखाوِیژگیخاصيةתכונהФункціяΛειτουργία")
    test.equal(capture(after_text), expected)
  end)

  test.test("scales full canvases with the same pixels as software crops", function()
    local source = canvas.new(17, 13, {0, 0, 0, 255}, true)
    local padded = canvas.new(19, 15, {0, 0, 0, 255}, true)
    local rows = {}
    for y = 0, 12 do
      for x = 0, 16 do
        rows[#rows + 1] = string.char(x * 15, y * 20, (x * 41 + y * 73) % 256, 255)
      end
    end
    local pixels = table.concat(rows)
    source:set_pixels(pixels, 0, 0, 17, 13)
    padded:set_pixels(pixels, 0, 0, 17, 13)
    for _, mode in ipairs {"nearest", "linear"} do
      for _, size in ipairs {{31, 29}, {9, 7}, {1, 1}, {34, 26}} do
        local w, h = size[1], size[2]
        local scaled = source:scaled(w, h, mode)
        local reference = padded:copy(0, 0, 17, 13, w, h, mode)
        test.equal(scaled:get_pixels(), reference:get_pixels(), mode .. " " .. w .. "x" .. h)
      end
    end
  end)

  test.test("preserves polygon batch order across clipping and other draws", function()
    local font = renderer.font.load(DATADIR .. "/fonts/FiraSans-Regular.ttf", 14, {
      antialiasing = "grayscale"
    })
    local actions = {
      function(c) c:draw_poly({{0, 0}, {80, 60}, {0, 60}, {80, 0}}, {210, 20, 60, 170}) end,
      function(c) c:draw_poly({{5, 55}, {5, 55, 40, 2, 75, 55}}, {20, 210, 60, 120}) end,
      function(c) c:draw_rect(10, 10, 40, 30, {30, 80, 230, 150}) end,
      function(c) c:draw_poly({{2, 20}, {78, 25}, {40, 58}}, {230, 180, 20, 200}) end,
      function(c) c:draw_text(font, "Batch", 12, 18, {230, 240, 250, 200}) end,
      function(c) c:draw_poly({{0, 30}, {80, 35}, {40, 5}}, {160, 20, 200, 140}) end,
      function(c) c:set_pixels(string.rep(string.char(20, 90, 130, 255), 80), 0, 30, 80, 1) end
    }
    local function draw(flush)
      local c = canvas.new(80, 60, {20, 25, 30, 255}, true)
      c:render()
      for i, action in ipairs(actions) do
        c:set_clip_rect(i, i, 80 - i * 2, 60 - i * 2)
        action(c)
        if flush then c:render() end
      end
      c:render()
      return c:scaled(120, 90, "linear"):get_pixels()
    end
    test.equal(draw(false), draw(true))
  end)

  test.test("supports canvas pixel, copy and image loading operations", function(context)
    local c = canvas.new(2, 2, {0, 0, 0, 255}, true)
    local width, height = c:get_size()
    test.equal(width, 2)
    test.equal(height, 2)

    local pixels = string.char(
      255, 0, 0, 255,
      0, 255, 0, 255,
      0, 0, 255, 255,
      255, 255, 255, 255
    )
    c:set_pixels(pixels, 0, 0, 2, 2)
    local readback = c:get_pixels(0, 0, 2, 2)
    test.type(readback, "string")
    test.equal(#readback, #pixels)

    local copy = c:copy()
    local copy_width, copy_height = copy:get_size()
    test.equal(copy_width, 2)
    test.equal(copy_height, 2)

    local scaled = c:scaled(4, 4, "nearest")
    local scaled_width, scaled_height = scaled:get_size()
    test.equal(scaled_width, 4)
    test.equal(scaled_height, 4)

    local blend_dst = canvas.new(2, 2, {0, 0, 0, 255}, true)
    blend_dst:render()
    local blend_src = canvas.new(2, 2, {200, 0, 0, 128}, true)
    blend_src:render()
    blend_dst:draw_canvas(blend_src, 0, 0, true)
    local blended = blend_dst:get_pixels(0, 0, 1, 1)
    local br, bg, bb, ba = blended:byte(1, 4)
    test.ok(br > 80 and br < 130 and bg < 30 and bb < 30 and ba == 255,
      string.format("blended canvas-to-canvas copy should blend source over destination, got %d,%d,%d,%d", br, bg, bb, ba))

    local font = renderer.font.load(
      DATADIR .. PATHSEP .. "fonts" .. PATHSEP .. "FiraSans-Regular.ttf",
      12 * SCALE
    )
    local text_canvas = canvas.new(48, 28, {0, 0, 0, 255}, false)
    text_canvas:draw_text(font, "A", 2, 14, {255, 255, 255, 255})
    text_canvas:render()
    local text_pixels = text_canvas:get_pixels(0, 0, 48, 28)
    local text_visible = 0
    for i = 1, #text_pixels - 3, 4 do
      local tr, tg, tb = text_pixels:byte(i, i + 2)
      if tr > 32 or tg > 32 or tb > 32 then
        text_visible = text_visible + 1
      end
    end
    test.ok(text_visible > 8, "offscreen canvas text should render visible glyph pixels")

    local subpixel_font = renderer.font.load(
      DATADIR .. PATHSEP .. "fonts" .. PATHSEP .. "FiraSans-Regular.ttf",
      24 * SCALE,
      { antialiasing = "subpixel" }
    )
    local subpixel_canvas = canvas.new(180, 48, {0, 0, 0, 255}, false)
    subpixel_canvas:draw_text(subpixel_font, "Subpixel", 2, 4, {255, 255, 255, 255})
    subpixel_canvas:render()
    local subpixel_pixels = subpixel_canvas:get_pixels(0, 0, 180, 48)
    local subpixel_visible = 0
    local subpixel_colored = 0
    for i = 1, #subpixel_pixels - 3, 4 do
      local sr, sg, sb = subpixel_pixels:byte(i, i + 2)
      if sr > 16 or sg > 16 or sb > 16 then
        subpixel_visible = subpixel_visible + 1
        if math.abs(sr - sg) > 8 or math.abs(sg - sb) > 8 or math.abs(sr - sb) > 8 then
          subpixel_colored = subpixel_colored + 1
        end
      end
    end
    test.ok(subpixel_visible > 16, "subpixel canvas text should render visible glyph pixels")
    test.ok(subpixel_colored > 0, "subpixel canvas text should preserve RGB coverage masks")

    local poly_canvas = canvas.new(24, 24, {0, 0, 0, 255}, false)
    poly_canvas:draw_poly({{2, 2}, {20, 2}, {2, 20}}, {255, 255, 255, 255})
    poly_canvas:render()
    local poly_pixels = poly_canvas:get_pixels(0, 0, 24, 24)
    local pr, pg, pb = poly_pixels:byte(((6 * 24 + 6) * 4) + 1, ((6 * 24 + 6) * 4) + 3)
    test.ok(pr > 160 and pg > 160 and pb > 160,
      string.format("offscreen canvas polygon should render visible pixels, got %d,%d,%d", pr, pg, pb))

    local curve_canvas = canvas.new(32, 32, {0, 0, 0, 255}, false)
    curve_canvas:draw_poly({{4, 26}, {4, 4, 28, 4, 28, 26}}, {255, 255, 255, 255})
    curve_canvas:render()
    local curve_pixels = curve_canvas:get_pixels(0, 0, 32, 32)
    local cr, cg, cb = curve_pixels:byte(((12 * 32 + 16) * 4) + 1, ((12 * 32 + 16) * 4) + 3)
    test.ok(cr > 120 and cg > 120 and cb > 120,
      string.format("offscreen canvas curved polygon should render visible pixels, got %d,%d,%d", cr, cg, cb))

    test.type(c:draw_text(font, "A", 0, 0, {255, 255, 255, 255}), "number")
    c:draw_rect(0, 0, 1, 1, {0, 0, 0, 255}, true)
    c:draw_canvas(copy, 0, 0, true)
    local x, y, w, h = c:draw_poly({{0, 0}, {1, 0}, {0, 1}}, {255, 255, 255, 255})
    test.type(x, "number")
    test.type(y, "number")
    test.type(w, "number")
    test.type(h, "number")
    c:render()

    local png_path = context.temp_root .. PATHSEP .. "sample.png"
    local saved, save_err = c:save_image(png_path)
    test.ok(saved, save_err)
    local loaded, load_err = canvas.load_image(png_path)
    test.not_nil(loaded, load_err)
    local loaded_width, loaded_height = loaded:get_size()
    test.equal(loaded_width, 2)
    test.equal(loaded_height, 2)

    local removed, remove_err = os.remove(png_path)
    test.ok(removed, remove_err)

    local svg_path = system.absolute_path("resources/icons/logo.svg")
    local svg_canvas, svg_err = canvas.load_svg_image(svg_path, 32, 32)
    test.not_nil(svg_canvas, svg_err)
    local svg_width, svg_height = svg_canvas:get_size()
    test.equal(svg_width, 32)
    test.equal(svg_height, 32)
  end)

  test.test("opens project-relative images through core.open_file", function(context)
    local c = canvas.new(2, 2, {255, 0, 0, 255}, true)
    local image_path = context.project_temp_root .. PATHSEP .. "treeview-image.png"
    local saved, save_err = c:save_image(image_path)
    test.ok(saved, save_err)

    local relative_path = common.relative_path(core.root_project().path, image_path)
    local cwd = system.getcwd()
    system.chdir(context.temp_root)
    local view = core.open_file(relative_path)
    system.chdir(cwd)

    test.not_nil(view)
    test.ok(view:extends(ImageView))
    test.equal(view.path, image_path)
  end)

  test.test("renders to a temporary window", function()
    local font = renderer.font.load(
      DATADIR .. PATHSEP .. "fonts" .. PATHSEP .. "FiraSans-Regular.ttf",
      12 * SCALE
    )
    local window = renwindow.create("graphics-test-window", 64, 64)
    test.not_nil(window)

    local width, height = renwindow.get_size(window)
    test.ok(width > 0)
    test.ok(height > 0)

    local refresh_rate = renwindow.get_refresh_rate(window)
    test.ok(refresh_rate == nil or refresh_rate > 0)

    local info = window:get_renderer_info()
    test.type(info, "table")
    test.ok(info.backend == "surface" or info.backend == "sdlrenderer" or info.backend == "sdlgpu")
    if info.backend == "sdlgpu" then
      test.ok(info.power == nil or type(info.power) == "string")
      test.ok(info.device == nil or type(info.device) == "string")
    else
      test.equal(info.power, nil)
      test.equal(info.device, nil)
    end

    renderer.show_debug(false)
    renderer.begin_frame(window)
    renderer.set_clip_rect(0, 0, width, height)
    renderer.draw_rect(0, 0, width, height, {0, 0, 0, 255})
    test.type(renderer.draw_text(font, "A", 0, 0, {255, 255, 255, 255}), "number")

    local offscreen = canvas.new(4, 4, {0, 0, 0, 255}, true)
    renderer.draw_canvas(offscreen, 0, 0)
    local box_x, box_y, box_w, box_h =
      renderer.draw_poly({{0, 0}, {4, 0}, {0, 4}}, {255, 255, 255, 255})
    test.type(box_x, "number")
    test.type(box_y, "number")
    test.type(box_w, "number")
    test.type(box_h, "number")
    renderer.draw_rect(0, 0, 1, 1, {12, 34, 56, 255})

    local rendered = renderer.to_canvas(0, 0, 1, 1)
    test.not_nil(rendered)
    local rendered_width, rendered_height = rendered:get_size()
    test.equal(rendered_width, 1)
    test.equal(rendered_height, 1)
    renderer.end_frame()

    local color = renwindow.get_color(window, 0, 0)
    test.type(color, "table")
    test.equal(#color, 4)
    test.equal(color[1], 12)
    test.equal(color[2], 34)
    test.equal(color[3], 56)
    test.equal(color[4], 255)
  end)

  test.test("captures visual frames for analysis", function(context)
    local width, height = 320, 180
    local window = renwindow.create("graphics-visual-capture", width, height)
    test.not_nil(window)

    local font = renderer.font.load(
      DATADIR .. PATHSEP .. "fonts" .. PATHSEP .. "JetBrainsMono-Regular.ttf",
      15 * SCALE,
      { antialiasing = "grayscale" }
    )
    local icon_font = renderer.font.load(
      DATADIR .. PATHSEP .. "fonts" .. PATHSEP .. "icons.ttf",
      18 * SCALE,
      { antialiasing = "grayscale", hinting = "full" }
    )

    local image = canvas.new(34, 34, {0, 0, 0, 0}, true)
    image:draw_rect(0, 0, 34, 34, {40, 48, 58, 230}, true)
    image:draw_rect(6, 6, 22, 22, {92, 160, 220, 220}, false)
    image:render()

    local function average_region(pixels, image_width, x, y, w, h)
      local r, g, b, a, n = 0, 0, 0, 0, 0
      for yy = y, y + h - 1 do
        for xx = x, x + w - 1 do
          local i = ((yy * image_width + xx) * 4) + 1
          local pr, pg, pb, pa = pixels:byte(i, i + 3)
          r, g, b, a, n = r + pr, g + pg, b + pb, a + pa, n + 1
        end
      end
      return r / n, g / n, b / n, a / n
    end

    local captures = {}
    for frame = 1, 6 do
      renderer.begin_frame(window)
      renderer.set_clip_rect(0, 0, width, height)
      renderer.draw_rect(0, 0, width, height, {8, 10, 14, 255}, true)
      renderer.draw_rect(0, 0, width, 32, {32, 36, 44, 255}, true)
      renderer.draw_text(font, "visual frame " .. frame, 12, 8, {230, 230, 235, 255})
      renderer.draw_text(icon_font, "o", 286, 8, {210, 210, 215, 255})
      renderer.draw_canvas(image, 230, 104)

      if frame < 4 then
        renderer.draw_rect(24, 64, 72, 48, {210, 40, 50, 255}, true)
        renderer.draw_text(font, "RED", 38, 78, {255, 255, 255, 255})
      else
        renderer.draw_rect(24, 64, 72, 48, {30, 170, 90, 255}, true)
        renderer.draw_text(font, "GREEN", 30, 78, {255, 255, 255, 255})
      end

      if frame % 2 == 0 then
        renderer.draw_rect(130, 64, 58, 48, {60, 100, 230, 255}, true)
      else
        renderer.draw_rect(130, 64, 58, 48, {210, 180, 40, 255}, true)
      end
      renderer.end_frame()

      if frame % 2 == 0 then
        local capture = renderer.to_canvas(window, 0, 0, width, height)
        test.not_nil(capture)
        local path = context.temp_root .. PATHSEP .. string.format("visual-frame-%02d.png", frame)
        local saved, err = capture:save_image(path)
        test.ok(saved, err)
        local pixels = capture:get_pixels(0, 0, width, height)
        captures[frame] = pixels
      end
    end

    local r2, g2, b2 = average_region(captures[2], width, 30, 70, 40, 28)
    test.ok(r2 > 160 and g2 < 90 and b2 < 100, "frame 2 marker should be red")

    local r4, g4, b4 = average_region(captures[4], width, 30, 70, 40, 28)
    test.ok(g4 > 130 and r4 < 90 and b4 < 130, "frame 4 marker should be green, not stale red")

    local r6, g6, b6 = average_region(captures[6], width, 30, 70, 40, 28)
    test.ok(g6 > 130 and r6 < 90 and b6 < 130, "frame 6 marker should remain green")

    local br4, bg4, bb4 = average_region(captures[4], width, 12, 140, 120, 20)
    test.ok(br4 < 30 and bg4 < 35 and bb4 < 45, "cleared background should not contain stale text")
  end)

  test.test("captures moving Pacman rendered with window polygons", function(context)
    local width, height = 180, 96
    local window = renwindow.create("graphics-pacman-polygons", width, height)
    test.not_nil(window)

    local background = {8, 10, 14, 255}
    local yellow = {246, 220, 48, 255}
    local captures = {}
    local keep_output = os.getenv("PRAGTICAL_KEEP_VISUAL_TEST_OUTPUT") == "1"
    local frame_count = keep_output and 90 or 18

    local function pacman_points(cx, cy, radius)
      local points = {{cx, cy}}
      for degrees = 38, 322, 12 do
        local angle = math.rad(degrees)
        table.insert(points, {
          cx + math.cos(angle) * radius,
          cy + math.sin(angle) * radius
        })
      end
      return points
    end

    local function average_region(pixels, x, y, w, h)
      local r, g, b, a, n = 0, 0, 0, 0, 0
      for yy = y, y + h - 1 do
        for xx = x, x + w - 1 do
          local idx = ((yy * width + xx) * 4) + 1
          local pr, pg, pb, pa = pixels:byte(idx, idx + 3)
          r, g, b, a, n = r + pr, g + pg, b + pb, a + pa, n + 1
        end
      end
      return r / n, g / n, b / n, a / n
    end

    local function wait_visual_frame()
      if not keep_output then
        return
      end
      if coroutine.isyieldable() then
        coroutine.yield(1 / 30)
      else
        system.sleep(1 / 30)
      end
    end

    local positions = {}
    for frame = 1, frame_count do
      local t = frame_count == 1 and 0 or (frame - 1) / (frame_count - 1)
      positions[frame] = math.floor(26 + t * 119 + 0.5)
    end

    for frame, x in ipairs(positions) do
      renderer.begin_frame(window)
      renderer.set_clip_rect(0, 0, width, height)
      renderer.draw_rect(0, 0, width, height, background, true)
      renderer.draw_poly(pacman_points(x, 48, 19), yellow)
      renderer.end_frame()

      local capture = renderer.to_canvas(window, 0, 0, width, height)
      test.not_nil(capture)
      local path = context.temp_root .. PATHSEP .. string.format("pacman-poly-%02d.png", frame)
      local saved, save_err = capture:save_image(path)
      test.ok(saved, save_err)
      captures[frame] = capture:get_pixels(0, 0, width, height)
      wait_visual_frame()
    end

    local r1, g1, b1 = average_region(captures[1], 14, 43, 10, 10)
    test.ok(r1 > 190 and g1 > 160 and b1 < 90, "polygon Pacman should start on the left")

    local middle_frame = math.ceil(#positions / 2)
    local middle_sample_x = positions[middle_frame] - 12
    local r2, g2, b2 = average_region(captures[middle_frame], middle_sample_x, 43, 10, 10)
    test.ok(r2 > 190 and g2 > 160 and b2 < 90, "polygon Pacman should move to the middle")

    local last_frame = #positions
    local last_sample_x = positions[last_frame] - 12
    local r3, g3, b3 = average_region(captures[last_frame], last_sample_x, 43, 10, 10)
    test.ok(r3 > 190 and g3 > 160 and b3 < 90, "polygon Pacman should move to the right")

    local old_r, old_g, old_b = average_region(captures[last_frame], 14, 43, 10, 10)
    test.ok(old_r < 35 and old_g < 35 and old_b < 45,
      "polygon Pacman should not leave stale pixels at its first position")
  end)

  test.test("streams clipped pixels across batches and collected sources", function()
    local width, height = 640, 360
    local window = renwindow.create("graphics-streaming-pixels", width, height)
    local background = {21, 32, 43, 255}

    local function gradient(frame)
      local rows = {}
      for y = 0, 88 do
        local row = {}
        for x = 0, 126 do
          row[#row + 1] = string.char(x + frame, y + frame, 100 + frame, 255)
        end
        rows[#rows + 1] = table.concat(row)
      end
      return table.concat(rows)
    end

    for frame = 1, 4 do
      renderer.begin_frame(window)
      renderer.set_clip_rect(0, 0, width, height)
      renderer.draw_rect(0, 0, width, height, background, true)
      renderer.set_clip_rect(0, 0, 97, 61)
      -- Clipping changes both the source offset and upload row alignment.
      renderer.draw_pixels(gradient(frame), -17, -9, 127, 89)
      renderer.set_clip_rect(0, 0, width, height)
      renderer.draw_pixels(string.rep(string.char(10, 20, 30 + frame, 255), 128 * 64),
        128, 16, 128, 64)
      -- Interleaving another primitive flushes the earlier pixel batch.
      renderer.draw_rect(140, 20, 10, 10, {210, 120, 50, 255}, true)
      for i = 1, 40 do
        renderer.draw_pixels(string.rep(string.char(i, frame, 180, 255), 9 * 5),
          10 + (i - 1) % 20 * 15, 120 + math.floor((i - 1) / 20) * 15, 9, 5)
      end
      -- Lua strings may disappear before deferred backend replay starts.
      collectgarbage("collect")
      renderer.end_frame()

      local image = renderer.to_canvas(window, 0, 0, width, height)
      local pixels = image:get_pixels()
      local function color_at(x, y, expected)
        local offset = (y * width + x) * 4 + 1
        local r, g, b, a = pixels:byte(offset, offset + 3)
        test.equal(r, expected[1])
        test.equal(g, expected[2])
        test.equal(b, expected[3])
        test.equal(a, expected[4])
      end
      color_at(5, 5, {22 + frame, 14 + frame, 100 + frame, 255})
      color_at(96, 60, {113 + frame, 69 + frame, 100 + frame, 255})
      color_at(97, 60, background)
      color_at(5, 61, background)
      color_at(200, 50, {10, 20, 30 + frame, 255})
      color_at(145, 25, {210, 120, 50, 255})
      for i = 1, 40 do
        color_at(12 + (i - 1) % 20 * 15, 122 + math.floor((i - 1) / 20) * 15,
          {i, frame, 180, 255})
      end
    end
  end)

  test.test("captures moving Pacman rendered with window pixels", function(context)
    local width, height = 180, 96
    local window = renwindow.create("graphics-pacman-pixels", width, height)
    test.not_nil(window)

    local background = {8, 10, 14, 255}
    local captures = {}
    local keep_output = os.getenv("PRAGTICAL_KEEP_VISUAL_TEST_OUTPUT") == "1"
    local frame_count = keep_output and 90 or 18

    local function pacman_pixels(size)
      local radius = (size - 2) / 2
      local center = (size - 1) / 2
      local bytes = {}
      local function atan2(y, x)
        if x > 0 then
          return math.atan(y / x)
        elseif x < 0 and y >= 0 then
          return math.atan(y / x) + math.pi
        elseif x < 0 then
          return math.atan(y / x) - math.pi
        elseif y > 0 then
          return math.pi / 2
        elseif y < 0 then
          return -math.pi / 2
        end
        return 0
      end
      for y = 0, size - 1 do
        for x = 0, size - 1 do
          local dx = x - center
          local dy = y - center
          local distance = math.sqrt(dx * dx + dy * dy)
          local angle = math.deg(atan2(dy, dx))
          local in_mouth = math.abs(angle) < 34
          if distance <= radius and not in_mouth then
            table.insert(bytes, string.char(246, 220, 48, 255))
          else
            table.insert(bytes, string.char(background[1], background[2], background[3], background[4]))
          end
        end
      end
      return table.concat(bytes)
    end

    local function average_region(pixels, x, y, w, h)
      local r, g, b, a, n = 0, 0, 0, 0, 0
      for yy = y, y + h - 1 do
        for xx = x, x + w - 1 do
          local idx = ((yy * width + xx) * 4) + 1
          local pr, pg, pb, pa = pixels:byte(idx, idx + 3)
          r, g, b, a, n = r + pr, g + pg, b + pb, a + pa, n + 1
        end
      end
      return r / n, g / n, b / n, a / n
    end

    local function wait_visual_frame()
      if not keep_output then
        return
      end
      if coroutine.isyieldable() then
        coroutine.yield(1 / 30)
      else
        system.sleep(1 / 30)
      end
    end

    local pixels = pacman_pixels(30)
    local positions = {}
    for frame = 1, frame_count do
      local t = frame_count == 1 and 0 or (frame - 1) / (frame_count - 1)
      positions[frame] = math.floor(12 + t * 119 + 0.5)
    end

    for frame, x in ipairs(positions) do
      renderer.begin_frame(window)
      renderer.set_clip_rect(0, 0, width, height)
      renderer.draw_rect(0, 0, width, height, background, true)
      renderer.draw_pixels(pixels, x, 33, 30, 30)
      renderer.end_frame()

      local capture = renderer.to_canvas(window, 0, 0, width, height)
      test.not_nil(capture)
      local path = context.temp_root .. PATHSEP .. string.format("pacman-pixels-%02d.png", frame)
      local saved, save_err = capture:save_image(path)
      test.ok(saved, save_err)
      captures[frame] = capture:get_pixels(0, 0, width, height)
      wait_visual_frame()
    end

    local r1, g1, b1 = average_region(captures[1], 19, 43, 10, 10)
    test.ok(r1 > 190 and g1 > 160 and b1 < 90, "pixel Pacman should start on the left")

    local middle_frame = math.ceil(#positions / 2)
    local middle_sample_x = positions[middle_frame] + 7
    local r2, g2, b2 = average_region(captures[middle_frame], middle_sample_x, 43, 10, 10)
    test.ok(r2 > 190 and g2 > 160 and b2 < 90, "pixel Pacman should move to the middle")

    local last_frame = #positions
    local last_sample_x = positions[last_frame] + 7
    local r3, g3, b3 = average_region(captures[last_frame], last_sample_x, 43, 10, 10)
    test.ok(r3 > 190 and g3 > 160 and b3 < 90, "pixel Pacman should move to the right")

    local old_r, old_g, old_b = average_region(captures[last_frame], 19, 43, 10, 10)
    test.ok(old_r < 35 and old_g < 35 and old_b < 45,
      "pixel Pacman should not leave stale pixels at its first position")
  end)

  test.test("renders native canvas blend, replace and clipping semantics", function(context)
    local width, height = 180, 130
    local window = renwindow.create("graphics-canvas-semantics", width, height)
    test.not_nil(window)

    local alpha = canvas.new(36, 36, {0, 0, 0, 0}, true)
    alpha:draw_rect(0, 0, 36, 36, {220, 20, 20, 128}, true)
    alpha:render()

    local opaque = canvas.new(28, 28, {0, 210, 40, 255}, false)
    opaque:render()

    local yellow = canvas.new(30, 30, {245, 210, 20, 255}, false)
    yellow:render()

    local cyan = canvas.new(36, 36, {30, 210, 220, 255}, false)
    cyan:render()

    renderer.begin_frame(window)
    renderer.set_clip_rect(0, 0, width, height)
    renderer.draw_rect(0, 0, width, height, {20, 40, 200, 255}, true)
    renderer.draw_canvas(alpha, 18, 16)
    renderer.draw_rect(68, 16, 32, 32, {210, 20, 20, 255}, true)
    renderer.draw_canvas(opaque, 70, 18)
    renderer.draw_canvas(yellow, -10, 76)
    renderer.set_clip_rect(120, 74, 22, 22)
    renderer.draw_canvas(cyan, 110, 64)
    renderer.set_clip_rect(0, 0, width, height)
    renderer.end_frame()

    local capture = renderer.to_canvas(window, 0, 0, width, height)
    test.not_nil(capture)
    local path = context.temp_root .. PATHSEP .. "canvas-semantics.png"
    local saved, save_err = capture:save_image(path)
    test.ok(saved, save_err)
    local pixels = capture:get_pixels(0, 0, width, height)

    local function average_region(x, y, w, h)
      local r, g, b, a, n = 0, 0, 0, 0, 0
      for yy = y, y + h - 1 do
        for xx = x, x + w - 1 do
          local idx = ((yy * width + xx) * 4) + 1
          local pr, pg, pb, pa = pixels:byte(idx, idx + 3)
          r, g, b, a, n = r + pr, g + pg, b + pb, a + pa, n + 1
        end
      end
      return r / n, g / n, b / n, a / n
    end

    local ar, ag, ab = average_region(28, 26, 12, 12)
    test.ok(ar > 95 and ar < 135 and ag > 25 and ag < 50 and ab > 95 and ab < 130,
      "alpha canvas should blend over the blue background")

    local or_, og, ob = average_region(76, 24, 12, 12)
    test.ok(or_ < 30 and og > 180 and ob < 70,
      "opaque canvas should replace the red destination")

    local yr, yg, yb = average_region(2, 82, 10, 10)
    test.ok(yr > 210 and yg > 180 and yb < 60,
      "negative canvas destination should draw the visible clipped source")

    local br, bg, bb = average_region(28, 82, 10, 10)
    test.ok(br < 35 and bg < 55 and bb > 170,
      "negative canvas destination should not leak outside the source bounds")

    local cr, cg, cb = average_region(123, 77, 10, 10)
    test.ok(cr < 70 and cg > 170 and cb > 180,
      "canvas draw should respect the active clip rect")

    local nr, ng, nb = average_region(111, 65, 6, 6)
    test.ok(nr < 35 and ng < 55 and nb > 170,
      "canvas pixels outside the clip rect should preserve the background")
  end)

  for _, transparent in ipairs { false, true } do
    test.test("retains queued " .. (transparent and "transparent" or "opaque")
      .. " canvases until the frame finishes", function()
      local width, height = 240, 180
      local window = renwindow.create("graphics-canvas-lifetime", width, height)
      local background = {20, 40, 80, 255}
      for frame = 1, 3 do
        local weak = setmetatable({}, { __mode = "v" })
        local cache = {}
        renderer.begin_frame(window)
        renderer.set_clip_rect(0, 0, width, height)
        renderer.draw_rect(0, 0, width, height, background)
        -- A small image cache evicts canvases that are still queued for replay.
        for index = 1, 32 do
          local color = {40 + index * 5, 160, 30 + frame * 30, transparent and 128 or 255}
          local image = canvas.new(8, 8, color, transparent)
          weak[index] = image
          cache[index % 2 + 1] = image
          renderer.draw_canvas(image, 8 + (index - 1) % 8 * 12, 8 + math.floor((index - 1) / 8) * 12)
        end
        cache = nil
        collectgarbage("forcecollect")
        collectgarbage("forcecollect")
        local retained = 0
        for index = 1, 32 do if weak[index] then retained = retained + 1 end end
        renderer.end_frame()
        test.equal(retained, 32, "queued images must survive collection before replay")

        local capture = renderer.to_canvas(window, 0, 0, width, height)
        local pixels = capture:get_pixels(0, 0, width, height)
        for index = 1, 32 do
          local x, y = 10 + (index - 1) % 8 * 12, 10 + math.floor((index - 1) / 8) * 12
          local r, g, b = pixels:byte((y * width + x) * 4 + 1, (y * width + x) * 4 + 3)
          local alpha = transparent and 128 / 255 or 1
          local expected = {40 + index * 5, 160, 30 + frame * 30}
          for channel, value in ipairs {r, g, b} do
            local blended = expected[channel] * alpha + background[channel] * (1 - alpha)
            test.ok(math.abs(value - blended) <= 1, string.format(
              "frame %d image %d channel %d: expected %.2f, got %d",
              frame, index, channel, blended, value))
          end
        end
        collectgarbage("forcecollect")
        collectgarbage("forcecollect")
        test.equal(next(weak), nil, "completed frames must not keep evicted images alive")
      end
    end)
  end

  test.test("renders updated canvas textures after previous frame upload", function(context)
    local width, height = 120, 80
    local window = renwindow.create("graphics-canvas-mutation", width, height)
    test.not_nil(window)

    local source = canvas.new(32, 32, {220, 20, 20, 255}, false)
    source:render()

    renderer.begin_frame(window)
    renderer.set_clip_rect(0, 0, width, height)
    renderer.draw_rect(0, 0, width, height, {15, 20, 28, 255}, true)
    renderer.draw_canvas(source, 38, 18)
    renderer.end_frame()
    local source_capture = renderer.to_canvas(window, 0, 0, width, height)
    test.not_nil(source_capture)
    local source_pixels = source_capture:get_pixels(0, 0, width, height)
    local sr, sg, sb = source_pixels:byte(((30 * width + 50) * 4) + 1, ((30 * width + 50) * 4) + 3)
    test.ok(sr > 170 and sg < 70 and sb < 80,
      string.format("source canvas should draw red before offscreen copy, got %d,%d,%d", sr, sg, sb))

    local target = canvas.new(44, 44, {0, 0, 0, 0}, true)
    target:draw_canvas(source, 6, 6, false)
    target:render()
    renderer.begin_frame(window)
    renderer.set_clip_rect(0, 0, width, height)
    renderer.draw_rect(0, 0, width, height, {15, 20, 28, 255}, true)
    renderer.draw_canvas(target, 38, 18)
    renderer.end_frame()
    local target_capture = renderer.to_canvas(window, 0, 0, width, height)
    test.not_nil(target_capture)
    local target_capture_pixels = target_capture:get_pixels(0, 0, width, height)
    local wr, wg, wb = target_capture_pixels:byte(((30 * width + 50) * 4) + 1, ((30 * width + 50) * 4) + 3)
    test.ok(wr > 170 and wg < 70 and wb < 80,
      string.format("target canvas texture should draw red before readback, got %d,%d,%d", wr, wg, wb))
    local target_pixels = target:get_pixels(6, 6, 1, 1)
    local tr, tg, tb = target_pixels:byte(1, 3)
    test.ok(tr > 170 and tg < 70 and tb < 80,
      string.format(
        "canvas-to-canvas copy should update the destination canvas, got %d,%d,%d",
        tr,
        tg,
        tb
      ))

    local function draw_and_capture(label)
      renderer.begin_frame(window)
      renderer.set_clip_rect(0, 0, width, height)
      renderer.draw_rect(0, 0, width, height, {15, 20, 28, 255}, true)
      renderer.draw_canvas(target, 38, 18)
      renderer.end_frame()

      local capture = renderer.to_canvas(window, 0, 0, width, height)
      test.not_nil(capture)
      local path = context.temp_root .. PATHSEP .. label .. ".png"
      local saved, save_err = capture:save_image(path)
      test.ok(saved, save_err)
      return capture:get_pixels(0, 0, width, height)
    end

    local first = draw_and_capture("canvas-mutation-before")

    source:draw_rect(0, 0, 32, 32, {30, 210, 70, 255}, true)
    source:render()
    target:draw_rect(0, 0, 44, 44, {0, 0, 0, 0}, true)
    target:render()
    target:draw_canvas(source, 6, 6, false)
    target:render()

    local second = draw_and_capture("canvas-mutation-after")

    local function average_region(pixels, x, y, w, h)
      local r, g, b, a, n = 0, 0, 0, 0, 0
      for yy = y, y + h - 1 do
        for xx = x, x + w - 1 do
          local idx = ((yy * width + xx) * 4) + 1
          local pr, pg, pb, pa = pixels:byte(idx, idx + 3)
          r, g, b, a, n = r + pr, g + pg, b + pb, a + pa, n + 1
        end
      end
      return r / n, g / n, b / n, a / n
    end

    local r1, g1, b1 = average_region(first, 50, 30, 18, 18)
    test.ok(r1 > 170 and g1 < 70 and b1 < 80,
      "first canvas upload should render the red source")

    local r2, g2, b2 = average_region(second, 50, 30, 18, 18)
    test.ok(g2 > 160 and r2 < 90 and b2 < 100,
      string.format(
        "mutated canvas should render fresh green pixels, not stale pixels, got %.1f,%.1f,%.1f",
        r2,
        g2,
        b2
      ))
  end)

  test.test("captures user-like editor flow frames for analysis", function(context)
    local window = core.window
    test.not_nil(window)
    local repo_root = system.getcwd()

    local width, height = window:get_size()
    test.ok(width >= 320 and height >= 200, "main window should be large enough for visual capture")

    local fixture_path = context.project_temp_root .. PATHSEP .. "visual-user-flow.lua"
    local fp, err = io.open(fixture_path, "w")
    test.not_nil(fp, err)
    for i = 1, 220 do
      fp:write(string.format(
        "local row_%03d = %d -- visual replay line %03d keeps text and gutters moving\n",
        i, i, i
      ))
    end
    fp:close()

    local capture_every = tonumber(os.getenv("PRAGTICAL_VISUAL_CAPTURE_EVERY") or "2") or 2
    capture_every = math.max(1, math.floor(capture_every))

    local frame = 0
    local captures = {}
    local function capture(label)
      local c = renderer.to_canvas(window, 0, 0, width, height)
      test.not_nil(c, "failed to capture " .. label)
      local path = context.temp_root .. PATHSEP
        .. string.format("visual-user-flow-%03d-%s.png", frame, label)
      local saved, save_err = c:save_image(path)
      test.ok(saved, save_err)
      captures[label] = {
        pixels = c:get_pixels(0, 0, width, height),
        path = path
      }
    end

    local function capture_region(label, x, y, w, h)
      local c = renderer.to_canvas(window, x, y, w, h)
      test.not_nil(c, "failed to capture " .. label)
      local path = context.temp_root .. PATHSEP
        .. string.format("visual-user-flow-%03d-%s.png", frame, label)
      local saved, save_err = c:save_image(path)
      test.ok(saved, save_err)
      captures[label] = {
        pixels = c:get_pixels(0, 0, w, h),
        path = path,
        width = w,
        height = h
      }
    end

    local function pump(label, count, force_capture)
      count = count or 1
      for i = 1, count do
        frame = frame + 1
        core.redraw = true
        core.step(1 / 60)
        if force_capture or (force_capture ~= false and frame % capture_every == 0) then
          capture(label .. "-" .. string.format("%02d", i))
        end
        if coroutine.isyieldable() then coroutine.yield(0) end
      end
    end

    local function average_region(pixels, image_width, x, y, w, h)
      local r, g, b, a, n = 0, 0, 0, 0, 0
      x = common.clamp(math.floor(x), 0, image_width - 1)
      y = common.clamp(math.floor(y), 0, height - 1)
      w = math.min(math.floor(w), image_width - x)
      h = math.min(math.floor(h), height - y)
      for yy = y, y + h - 1 do
        for xx = x, x + w - 1 do
          local idx = ((yy * image_width + xx) * 4) + 1
          local pr, pg, pb, pa = pixels:byte(idx, idx + 3)
          r, g, b, a, n = r + pr, g + pg, b + pb, a + pa, n + 1
        end
      end
      return r / n, g / n, b / n, a / n
    end

    local function mean_delta(a, b, step)
      step = step or 64
      local total, n = 0, 0
      for i = 1, math.min(#a, #b) - 3, step * 4 do
        local ar, ag, ab = a:byte(i, i + 2)
        local br, bg, bb = b:byte(i, i + 2)
        total = total + math.abs(ar - br) + math.abs(ag - bg) + math.abs(ab - bb)
        n = n + 3
      end
      return total / math.max(n, 1)
    end

    local function wait_until(predicate, label, limit)
      limit = limit or 60
      for i = 1, limit do
        if predicate() then
          return true
        end
        pump(label, 1, false)
      end
      return predicate()
    end

    local function click_widget(widget)
      test.not_nil(widget, "missing widget to click")
      core.root_view:on_mouse_moved(
        widget.position.x + math.floor(widget:get_width() / 2),
        widget.position.y + math.floor(widget:get_height() / 2),
        0,
        0
      )
      core.root_view:on_mouse_pressed(
        "left",
        widget.position.x + math.floor(widget:get_width() / 2),
        widget.position.y + math.floor(widget:get_height() / 2),
        1
      )
      core.root_view:on_mouse_released(
        "left",
        widget.position.x + math.floor(widget:get_width() / 2),
        widget.position.y + math.floor(widget:get_height() / 2)
      )
    end

    local function assert_not_blank(label)
      local capture_data = captures[label]
      test.not_nil(capture_data, "missing capture " .. label)
      local capture_width = capture_data.width or width
      local capture_height = capture_data.height or height
      local r, g, b = average_region(
        capture_data.pixels,
        capture_width,
        0,
        0,
        capture_width,
        capture_height
      )
      test.ok(r + g + b > 6, label .. " should not be blank")
    end

    local function count_blue_pixels(label)
      local capture_data = captures[label]
      test.not_nil(capture_data, "missing capture " .. label)
      local pixels = capture_data.pixels
      local count = 0
      for i = 1, #pixels - 3, 4 do
        local r, g, b, a = pixels:byte(i, i + 3)
        if a > 128 and b > 150 and b > r + 35 and b > g + 15 then
          count = count + 1
        end
      end
      return count
    end

    local scale = require "plugins.scale"
    local previous_scale = SCALE
    local previous_code_scale = scale.get_code()
    local previous_transitions = config.transitions
    local previous_scroll_transition = config.disabled_transitions.scroll
    config.transitions = true
    config.disabled_transitions.scroll = true

    local image_viewer_labels = {}
    local ok, flow_err = xpcall(function()
      local doc_view = core.open_file(fixture_path)
      test.not_nil(doc_view)
      test.ok(doc_view:extends(DocView))
      pump("file-open", 2, true)

      doc_view:scroll_to_line(120, false, true)
      pump("file-scrolled", 2, true)

      local context_menu = require "plugins.contextmenu"
      test.ok(command.perform("context:show"))
      pump("context-menu", 3, true)
      context_menu:hide()
      pump("context-menu-closed", 2, true)

      test.ok(command.perform("ui:settings"))
      if package.loaded["plugins.settings"] then
        local settings = require "plugins.settings"
        if settings.ui then
          context.remove_views = context.remove_views or {}
          table.insert(context.remove_views, settings.ui)
        end
      end
      pump("settings-open", 2, true)
      capture_region("settings-open-tab-strip", 0, 0, width, math.min(height, 96))

      local function scale_label(value)
        return string.format("%.2f", value):gsub("%.", "_")
      end

      local function exercise_image_viewer_settings(scale_value)
        scale.set(scale_value)
        scale.set_code(scale_value)
        pump("settings-scale-" .. scale_label(scale_value), 2, true)

        local settings = require "plugins.settings"
        local pane = settings.ui.core_sections:get_pane("Image Viewer")
        test.not_nil(pane, "Image Viewer settings pane should exist")

        if pane.container:is_visible() then
          click_widget(pane.tab)
          test.ok(
            wait_until(
              function()
                return not pane.container:is_visible() and not pane.container.animating
              end,
              "settings-image-viewer-collapsing-" .. scale_label(scale_value),
              120
            ),
            "Image Viewer settings pane should finish collapsing"
          )
          pump("settings-image-viewer-collapsed-" .. scale_label(scale_value), 2, true)
        end

        click_widget(pane.tab)
        test.ok(
          wait_until(
            function()
              return pane.container:is_visible() and not pane.container.animating
            end,
            "settings-image-viewer-expanding-" .. scale_label(scale_value),
            120
          ),
          "Image Viewer settings pane should finish expanding"
        )
        local label = "settings-image-viewer-click-" .. scale_label(scale_value)
        pump(label, 3, true)
        table.insert(image_viewer_labels, label .. "-01")
      end

      for _, settings_scale in ipairs({1.00, 1.25, 1.45, 1.50}) do
        exercise_image_viewer_settings(settings_scale)
      end

      test.ok(command.perform("core:find-command"))
      core.command_view:set_text("settings")
      core.command_view:update_suggestions()
      pump("command-prompt", 2, true)
      core.command_view:set_text("set")
      core.command_view:update_suggestions()
      pump("command-suggestions", 4, true)
      core.command_view:move_suggestion_idx(1)
      pump("command-suggestion-next", 3, true)
      core.command_view:exit(false, true)
      pump("command-closed", 2, true)

      test.ok(command.perform("root:close"))
      pump("settings-closed", 2, true)

      core.root_view:get_active_node_default():set_active_view(doc_view)
      doc_view:scroll_to_line(30, false, true)
      pump("file-rescrolled", 2, true)

      test.ok(command.perform("root:split-right"))
      pump("split-right", 3, true)
      test.ok(command.perform("root:switch-to-left"))
      pump("split-left-active", 2, true)

      core.root_view:close_all_docviews()
      core.root_view.root_node:update_layout()
      pump("file-closed-before-image", 2, false)

      local logo_path = repo_root
        .. PATHSEP .. "resources" .. PATHSEP .. "icons" .. PATHSEP .. "logo.svg"
      test.not_nil(system.get_file_info(logo_path), "logo.svg should exist")
      local image_view = ImageView(logo_path)
      test.not_nil(image_view.image, image_view.errmsg)
      core.root_view:get_active_node_default():add_view(image_view)
      core.root_view.root_node:update_layout()
      context.remove_views = context.remove_views or {}
      table.insert(context.remove_views, image_view)
      pump("imageview-logo-svg", 4, true)
      for _ = 1, 3 do
        image_view:zoom_in()
        pump("imageview-logo-zooming", 2, true)
      end
      image_view.scroll.to.x = math.min(
        math.max(image_view:get_h_scrollable_size() - image_view.size.x, 0),
        48 * SCALE
      )
      image_view.scroll.to.y = math.min(
        math.max(image_view:get_scrollable_size() - image_view.size.y, 0),
        48 * SCALE
      )
      image_view.scroll.x = image_view.scroll.to.x
      image_view.scroll.y = image_view.scroll.to.y
      pump("imageview-logo-panned", 3, true)
      image_view:zoom_reset()
      pump("imageview-logo-reset", 2, true)

      test.ok(command.perform("root:close"))
      pump("image-closed-before-markdown", 2, false)

      local logo_source = io.open(logo_path, "rb")
      test.not_nil(logo_source, "failed to open logo.svg")
      local logo_data = logo_source:read("*a")
      logo_source:close()
      local markdown_logo_path = context.project_temp_root .. PATHSEP .. "logo.svg"
      local logo_copy = io.open(markdown_logo_path, "wb")
      test.not_nil(logo_copy, "failed to create markdown logo fixture")
      logo_copy:write(logo_data)
      logo_copy:close()

      local markdown_path = context.project_temp_root .. PATHSEP .. "visual-markdown-image.md"
      local md = io.open(markdown_path, "w")
      test.not_nil(md, "failed to create markdown image fixture")
      md:write("# Markdown Image\n\n![Pragtical logo](logo.svg)\n")
      md:close()
      local markdown_view = MarkdownView(markdown_path)
      test.ok(markdown_view:extends(MarkdownView), "markdown fixture should open in MarkdownView")
      core.root_view:get_active_node_default():add_view(markdown_view)
      core.root_view.root_node:update_layout()
      context.remove_views = context.remove_views or {}
      table.insert(context.remove_views, markdown_view)
      pump("markdown-logo-svg", 6, true)

      test.ok(command.perform("root:close"))
      pump("emptyview-transition", 2, false)
      test.ok(core.active_view:extends(EmptyView), "zoom checkpoints should use EmptyView")
      pump("emptyview", 1, true)

      for _, zoom in ipairs({1.45, 1.50}) do
        scale.set(zoom)
        scale.set_code(zoom)
        pump(string.format("zoom-%.2f", zoom):gsub("%.", "_"), 3, true)
      end
      scale.set(previous_scale)
      scale.set_code(previous_code_scale)
      pump("zoom-restored", 2, true)
    end, debug.traceback)

    scale.set(previous_scale)
    scale.set_code(previous_code_scale)
    config.transitions = previous_transitions
    config.disabled_transitions.scroll = previous_scroll_transition
    test.ok(ok, flow_err)

    assert_not_blank("file-open-01")
    assert_not_blank("settings-open-01")
    assert_not_blank("settings-open-tab-strip")
    for _, label in ipairs(image_viewer_labels) do
      assert_not_blank(label)
    end
    assert_not_blank("command-prompt-01")
    assert_not_blank("command-suggestions-01")
    assert_not_blank("command-suggestion-next-01")
    assert_not_blank("emptyview-01")
    assert_not_blank("zoom-1_45-01")
    assert_not_blank("zoom-1_50-01")
    assert_not_blank("context-menu-01")
    assert_not_blank("file-rescrolled-01")
    assert_not_blank("split-right-01")
    assert_not_blank("split-left-active-01")
    assert_not_blank("imageview-logo-svg-01")
    assert_not_blank("imageview-logo-zooming-01")
    assert_not_blank("imageview-logo-panned-01")
    assert_not_blank("imageview-logo-reset-01")
    assert_not_blank("markdown-logo-svg-01")
    test.ok(
      count_blue_pixels("imageview-logo-svg-01") > 200,
      "logo.svg ImageView capture should preserve the logo's blue channels"
    )
    test.ok(
      count_blue_pixels("imageview-logo-zooming-01") > 200,
      "zoomed logo.svg ImageView capture should preserve the logo's blue channels"
    )
    test.ok(
      count_blue_pixels("markdown-logo-svg-01") > 200,
      "MarkdownView image capture should preserve SVG logo colors"
    )

    test.ok(
      mean_delta(captures["file-open-01"].pixels, captures["file-scrolled-01"].pixels) > 0.25,
      "scrolling should visibly change the captured editor frame"
    )
    test.ok(
      mean_delta(captures["settings-open-01"].pixels, captures["command-prompt-01"].pixels) > 0.25,
      "command prompt should visibly change the captured settings frame"
    )
    test.ok(
      mean_delta(captures["command-prompt-01"].pixels, captures["command-suggestions-01"].pixels) > 0.05,
      "command suggestions should visibly change after typing a different command prefix"
    )
    test.ok(
      mean_delta(captures["command-closed-01"].pixels, captures["settings-closed-01"].pixels) > 0.25,
      "closing settings should visibly restore a different editor frame"
    )
    test.ok(
      mean_delta(captures["file-rescrolled-01"].pixels, captures["split-right-01"].pixels) > 0.05,
      "splitting the editor should visibly change the captured frame"
    )
    test.ok(
      mean_delta(captures["imageview-logo-svg-01"].pixels, captures["imageview-logo-zooming-01"].pixels) > 0.05,
      "zooming ImageView should visibly change the captured frame"
    )
    test.ok(
      mean_delta(captures["emptyview-01"].pixels, captures["zoom-1_45-01"].pixels) > 0.05,
      "zooming EmptyView to 1.45 should visibly change the captured frame"
    )
    test.ok(
      mean_delta(captures["zoom-1_45-01"].pixels, captures["zoom-1_50-01"].pixels) > 0.05,
      "zooming EmptyView from 1.45 to 1.50 should visibly change the captured frame"
    )
  end)
end)
