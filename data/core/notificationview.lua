local core = require "core"
local command = require "core.command"
local common = require "core.common"
local config = require "core.config"
local style = require "core.style"
local LogView = require "core.logview"
local View = require "core.view"


---A group of messages received while the status notification is visible.
---@class core.notificationview : core.view
---@field owner core.statusview
---@field messages {icon: string, color: renderer.color, text: string}[]
---@field index integer
---@field expires number
---@field paused_at? number
local NotificationView = View:extend()


function NotificationView:new(owner)
  NotificationView.super.new(self)
  self.owner = owner
  self:set_floating(true, { owner = owner, focus = "none" })
  self.messages = {}
  self.index = 0
  self.expires = 0
  self.cursor = "hand"
end


function NotificationView:on_floating_visibility_changed(visible)
  if not visible then self.owner.notification = nil end
end


function NotificationView:add(icon, color, text)
  local now = system.get_time()
  -- A message can arrive after the deadline but before the next view update.
  if not self.paused_at and now >= self.expires then
    self.messages, self.index = {}, 0
    self.size.x = 0
  end
  local follow = self.index == #self.messages
  table.insert(self.messages, { icon = icon, color = color, text = text })
  if #self.messages > math.max(1, config.max_log_items) then
    table.remove(self.messages, 1)
    self.index = math.max(1, self.index - 1)
  end
  if follow then self.index = #self.messages end
  self.expires = now + config.message_timeout
  if self.paused_at then self.paused_at = now end
  if not self.floating_visible then self:show_floating() end
  core.redraw = true
end


---Prefer word boundaries, but allow long paths to break between graphemes.
local function wrap_message(text, width)
  local font = style.font
  if not text:uisvalid() then text = text:uclean("�", true) end
  if #text < 256 and not text:find("[\r\n]") and font:get_width(text) <= width then
    return { text }
  end
  local lines, line = {}, ""
  for char in common.utf8_graphemes(text) do
    local newline = char == "\n" or char == "\r" or char == "\r\n"
    if newline or (line ~= "" and font:get_width(line .. char) > width) then
      if #lines == 2 then
        local last = ""
        for c in common.utf8_graphemes(line) do
          if font:get_width(last .. c .. "…") > width then break end
          last = last .. c
        end
        lines[3] = last:gsub("[%.%s]+$", "") .. "…"
        return lines
      end
      local head, tail
      if not newline and not char:match("%s") then
        head, tail = line:match("^(.+)%s(%S*)$")
      end
      lines[#lines + 1] = head or line
      line = (tail or "") .. (char:match("%s") and "" or char)
    else
      line = line .. char
    end
  end
  lines[#lines + 1] = line
  return lines
end


function NotificationView:update()
  if not self.paused_at then
    local remaining = self.expires - system.get_time()
    if remaining <= 0 then return self:hide_floating() end
    core.request_update(remaining)
  end

  local font, pad = style.font, style.padding
  local height = font:get_height()
  local button = height + pad.y
  local message = self.messages[self.index]
  local multiple = #self.messages > 1
  local limit = math.floor(self.owner.size.x * 0.75)
  local inset = pad.x + button + (multiple and pad.x or button + pad.y)
  local width = math.max(1, math.min(font:get_width("n") * 60, limit - inset))
  if message ~= self.message or width ~= self.width or font ~= self.font
    or height ~= self.height then
    self.message, self.width, self.font, self.height = message, width, font, height
    self.lines = wrap_message(message.text, width)
    self.text_width = 0
    for _, line in ipairs(self.lines) do
      self.text_width = math.max(self.text_width, font:get_width(line))
    end
  end

  -- Keep the controls stationary when navigating messages of different lengths.
  self.button = button
  self.counter = multiple and self.index .. "/" .. #self.messages or nil
  self.counter_width = multiple
    and math.ceil(font:get_width(#self.messages .. "/" .. #self.messages)) + pad.y or 0
  local controls = multiple and 3 * button + self.counter_width + pad.x or 0
  self.size.x = math.min(limit,
    math.max(self.size.x, math.ceil(self.text_width) + inset, controls))
  self.size.y = #self.lines * height + 2 * pad.y + (multiple and button or 0)

  -- Leave space for bottom-docked controls such as Find and Replace.
  self.position.x = common.round(self.owner.position.x + (self.owner.size.x - self.size.x) / 2)
  local bottom = self.owner.position.y
  local panel = core.root_view.root_node:get_child_overlapping_point(
    self.position.x + self.size.x / 2, bottom - pad.y
  )
  if panel.locked and panel.locked.y then bottom = panel.position.y end
  local prompt = core.command_view
  if prompt.display_position == "bottom" and prompt.size.y > 0 then
    local _, y = prompt:get_suggestions_bounds()
    bottom = math.min(bottom, y)
  end
  self.position.y = math.max(0, common.round(bottom - self.size.y - pad.y))
  if self.hovered and core.root_view.overlapping_view == self then
    local mouse = core.root_view.mouse
    self:on_mouse_moved(mouse.x, mouse.y)
  end
end


local function action_at(self, x, y)
  if not self:hit_test(x, y) then return end
  local right = self.position.x + self.size.x - x
  if self.counter and y >= self.position.y + self.size.y - self.button then
    if right <= self.button then return "close" end
    if right <= 2 * self.button then return "next" end
    if right <= 2 * self.button + self.counter_width then return "counter" end
    if right <= 3 * self.button + self.counter_width then return "previous" end
  elseif not self.counter and right <= self.button then
    return "close"
  end
  return "log"
end


function NotificationView:on_mouse_moved(x, y)
  local hovered = action_at(self, x, y)
  if not hovered then return self:on_mouse_left() end
  if self.hovered ~= hovered then core.redraw = true end
  self.hovered = hovered
  self.paused_at = self.paused_at or system.get_time()
end


function NotificationView:on_mouse_left()
  if self.paused_at then
    self.expires = self.expires + system.get_time() - self.paused_at
    self.paused_at, self.hovered = nil, nil
    core.redraw = true
  end
end


local function navigate(self, direction)
  self.index = common.clamp(self.index + direction, 1, #self.messages)
  core.redraw = true
end


function NotificationView:on_mouse_wheel(y)
  if y ~= 0 then navigate(self, y > 0 and -1 or 1) end
  return true
end


function NotificationView:on_mouse_pressed(button, x, y)
  if button == "left" then self.pressed = action_at(self, x, y) end
  return true
end


function NotificationView:on_mouse_released(button, x, y)
  local action = self.pressed
  self.pressed = nil
  if button ~= "left" or action ~= action_at(self, x, y) then return end
  if action == "previous" or action == "next" then
    navigate(self, action == "previous" and -1 or 1)
  elseif action == "close" or action == "log" then
    self:hide_floating()
    if action == "log" and not core.active_view:is(LogView) then
      command.perform "core:open-log"
    end
  end
end


function NotificationView:draw()
  local x, y, w, h = self:get_floating_bounds()
  local pad, b = style.padding, self.button
  local border = style.divider_size
  renderer.draw_rect(x, y, w, h, style.background3)
  renderer.draw_rect(x, y, w, border, style.dim)
  renderer.draw_rect(x, y + h - border, w, border, style.dim)
  renderer.draw_rect(x, y, border, h, style.dim)
  renderer.draw_rect(x + w - border, y, border, h, style.dim)

  core.push_clip_rect(x, y, w, h)
  common.draw_text(style.icon_font, self.message.color, self.message.icon, "center",
    x + pad.y, y + pad.y, b, self.height)
  for i, line in ipairs(self.lines) do
    renderer.draw_text(style.font, line, x + b + pad.x,
      y + pad.y + (i - 1) * self.height, style.text)
  end

  local function button(name, icon, bx, enabled)
    local color = not enabled and style.dim
      or self.hovered == name and style.accent or style.text
    local by = self.counter and y + h - b or y + pad.y / 2
    common.draw_text(style.icon_font, color, icon, "center", bx, by, b, b)
  end
  if self.counter then
    local cx = x + w - 2 * b - self.counter_width
    button("previous", "<", cx - b, self.index > 1)
    common.draw_text(style.font, style.text, self.counter, "center",
      cx, y + h - b, self.counter_width, b)
    button("next", ">", x + w - 2 * b, self.index < #self.messages)
  end
  button("close", "C", x + w - b, true)
  core.pop_clip_rect()
end


return NotificationView
