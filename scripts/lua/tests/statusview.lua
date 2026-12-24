local core = require "core"
local config = require "core.config"
local test = require "core.test"
local StatusView = require "core.statusview"
local style = require "core.style"

test.describe("statusview", function()
  test.before_each(function(context)
    context.inline_messages = config.inline_messages
    config.inline_messages = false
    local view = StatusView()
    view.position.y = 400
    view.size.x = 320
    view.size.y = style.font:get_height() + style.padding.y * 2
    view.items = {}
    context.view = view
  end)

  test.after_each(function(context)
    config.inline_messages = context.inline_messages
    context.view:display_messages(false)
  end)

  test.it("keeps status items live and clickable during a notification", function(context)
    local view = context.view
    local calls, clicked = 0, false
    view:add_item({
      name = "test:item",
      get_item = function()
        calls = calls + 1
        return { "visible" }
      end,
      command = function() clicked = true end
    })

    view:update()
    view:show_message("i", style.text, "Saved")
    view:update()
    test.equal(calls, 2)
    local x, y = style.padding.x + 1, view.position.y + 1
    view:on_mouse_moved(x, y, 0, 0)
    view:on_mouse_released("left", x, y)
    test.ok(clicked)
  end)

  test.it("shows only the latest inline message and restores items on expiry", function(context)
    local view = context.view
    local calls = 0
    function view:update_active_items() calls = calls + 1 end

    view:show_message("i", style.text, "Floating")
    config.inline_messages = true
    view:show_message("i", style.text, "First")
    view:show_message("!", style.warn, "Second")
    view:update()
    test.is_nil(view.notification)
    test.equal(view.message.text, "Second")
    test.equal(calls, 0)

    view.message_timeout = 0
    view:update()
    test.is_nil(view.message)
    test.equal(calls, 1)
  end)

  test.it("browses only the current group and pauses expiry while hovered", function(context)
    local view, active = context.view, core.active_view
    view:show_message("i", style.text, "First")
    view:show_message("!", style.warn, "Second")
    local popup = view.notification
    popup:update()
    test.equal(popup.index, 2)
    test.near(popup.position.x + popup.size.x / 2, view.size.x / 2, 0.5)
    test.ok(popup.position.y + popup.size.y < view.position.y)
    popup:on_mouse_moved(popup.position.x + 1, popup.position.y + 1)
    popup:on_mouse_wheel(1)
    view:show_message("i", style.text, "Third")
    popup.expires = 0
    popup:update()
    test.equal(popup.message.text, "First")
    test.equal(popup.counter, "1/3")
    popup:on_mouse_wheel(-1)
    popup:update()
    test.equal(popup.message.text, "Second")
    test.equal(core.active_view, active)

    popup:on_mouse_left()
    popup:update()
    test.not_ok(view.notification)
    view:show_message("i", style.text, "New group")
    popup = view.notification
    popup:update()
    test.is_nil(popup.counter)
    local x, y = popup.position.x + popup.size.x - 5, popup.position.y + 5
    popup:on_mouse_pressed("left", x, y)
    popup:on_mouse_released("left", x, y)
    test.not_ok(view.notification)
  end)

  test.it("wraps long paths and limits multiline messages to three lines", function(context)
    local view = context.view
    view:show_message("!", style.error, "Error:\n" .. ("é"):rep(200))
    local popup = view.notification
    popup:update()
    test.equal(#popup.lines, 3)
    test.equal(popup.lines[1], "Error:")
    test.match(popup.lines[3], "…$")
    test.ok(popup.size.x <= view.size.x * 0.75)
    for _, line in ipairs(popup.lines) do
      test.ok(line:uisvalid())
      test.ok(style.font:get_width(line) <= popup.width)
    end
  end)
end)
