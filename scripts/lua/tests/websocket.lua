local bit = bit
local test = require "core.test"
local websocket = require "core.websocket"
local Server = dofile(debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]")
  .. "/../fixtures/net_server.lua")

local function pack32(value)
  return string.char(bit.band(bit.rshift(value, 24), 255),
    bit.band(bit.rshift(value, 16), 255), bit.band(bit.rshift(value, 8), 255), bit.band(value, 255))
end

local function rotate(value, amount)
  return bit.bor(bit.lshift(value, amount), bit.rshift(value, 32 - amount)) % 0x100000000
end

-- Independent fixture implementation, checked against RFC 6455's handshake vector.
local function accept_key(key)
  local data = key .. "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
  local size = #data
  data = data .. "\128" .. string.rep("\0", (55 - size) % 64)
    .. pack32(math.floor(size / 0x20000000)) .. pack32(size * 8)
  local hash = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0 }
  for offset = 1, #data, 64 do
    local words = {}
    for i = 0, 15 do
      local a, b, c, d = data:byte(offset + i * 4, offset + i * 4 + 3)
      words[i] = ((a * 256 + b) * 256 + c) * 256 + d
    end
    for i = 16, 79 do
      words[i] = rotate(bit.bxor(bit.bxor(words[i - 3], words[i - 8]),
        bit.bxor(words[i - 14], words[i - 16])), 1)
    end
    local a, b, c, d, e = table.unpack(hash)
    for i = 0, 79 do
      local f, k
      if i < 20 then
        f, k = bit.bor(bit.band(b, c), bit.band(bit.bnot(b), d)), 0x5a827999
      elseif i < 40 then
        f, k = bit.bxor(bit.bxor(b, c), d), 0x6ed9eba1
      elseif i < 60 then
        f, k = bit.bor(bit.bor(bit.band(b, c), bit.band(b, d)), bit.band(c, d)), 0x8f1bbcdc
      else
        f, k = bit.bxor(bit.bxor(b, c), d), 0xca62c1d6
      end
      local value = (rotate(a, 5) + f + e + k + words[i]) % 0x100000000
      a, b, c, d, e = value, a, rotate(b, 30), c, d
    end
    for i, value in ipairs { a, b, c, d, e } do
      hash[i] = (hash[i] + value) % 0x100000000
    end
  end
  data = pack32(hash[1]) .. pack32(hash[2]) .. pack32(hash[3]) .. pack32(hash[4]) .. pack32(hash[5])
  local alphabet, encoded = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", {}
  for offset = 1, #data, 3 do
    local value = data:byte(offset) * 65536 + (data:byte(offset + 1) or 0) * 256
      + (data:byte(offset + 2) or 0)
    for i = 1, 4 do
      local index = math.floor(value / 2 ^ (24 - i * 6)) % 64 + 1
      encoded[#encoded + 1] = offset + i - 2 <= #data and alphabet:sub(index, index) or "="
    end
  end
  return table.concat(encoded)
end
assert(accept_key("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

local function read_frame(server)
  local first, second = server:read(2):byte(1, 2)
  assert(second >= 128, "client frame must be masked")
  local length = second % 128
  if length == 126 or length == 127 then
    local bytes = server:read(length == 126 and 2 or 8)
    length = 0
    for i = 1, #bytes do length = length * 256 + bytes:byte(i) end
  end
  local mask, payload = server:read(4), {}
  local data = server:read(length)
  for i = 1, #data do
    payload[i] = string.char(bit.bxor(data:byte(i), mask:byte((i - 1) % 4 + 1)))
  end
  return first % 16, table.concat(payload)
end

local function send_frame(server, opcode, payload)
  payload = payload or ""
  local length, header = #payload
  if length < 126 then
    header = string.char(128 + opcode, length)
  elseif length < 65536 then
    header = string.char(128 + opcode, 126, math.floor(length / 256), length % 256)
  else
    header = string.char(128 + opcode, 127) .. pack32(0) .. pack32(length)
  end
  server:write(header .. payload)
end

local function upgrade(server, protocol, invalid)
  local _, _, headers = server:request()
  local accept = invalid and "invalid" or accept_key(assert(headers["sec-websocket-key"]))
  local response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    .. "Sec-WebSocket-Accept: " .. accept .. "\r\n"
  if protocol then
    assert(headers["sec-websocket-protocol"]:find(protocol, 1, true))
    response = response .. "Sec-WebSocket-Protocol: " .. protocol .. "\r\n"
  end
  server:write(response .. "\r\n")
end

local function start_websocket_server(context, mode)
  context.server = Server.new(function(server, accepted)
    upgrade(server, mode == "echo" and "chat" or nil, mode == "badaccept")
    if mode == "badaccept" then return end
    if mode == "reconnect" then
      local opcode, payload = read_frame(server)
      assert(opcode == 1 and payload == (accepted == 1 and "hello" or "restored"))
      if accepted == 1 then return end
      send_frame(server, 1, "restored-ok")
    else
      send_frame(server, 9, "srv-ping")
    end
    while true do
      local opcode, payload = read_frame(server)
      if opcode == 8 then
        send_frame(server, 8, payload)
        return
      elseif opcode == 9 then
        send_frame(server, 10, payload)
      elseif opcode == 1 or opcode == 2 then
        send_frame(server, opcode, (opcode == 1 and "echo:" or "bin:") .. payload)
      end
    end
  end, 30000)
  return "ws://127.0.0.1:" .. context.server.port
end

local function wait_until(predicate, timeout, message)
  local deadline = system.get_time() + (timeout or 5)
  while system.get_time() < deadline do
    if predicate() then
      return
    end
    coroutine.yield(0.01)
  end

  test.fail(message or "timed out waiting for async operation", 2)
end

local function has_message(messages, expected, is_binary)
  for _, item in ipairs(messages) do
    if item.message == expected and item.is_binary == is_binary then
      return true
    end
  end
  return false
end

test.describe("websocket", function()
  test.after_each(function(context)
    if context.server then
      context.server:close()
      test.is_nil(context.server.error, context.server.error)
    end
  end)

  test.test("exports the documented functions", function()
    test.type(websocket.connect, "function")
    test.type(websocket.client, "table")

    for _, name in ipairs({
      "new", "get_status", "send", "send_text",
      "send_binary", "ping", "close",
    }) do
      test.type(websocket.client[name], "function", "missing websocket.client:" .. name)
    end
  end)

  test.test("connects, negotiates protocols and exchanges frames", function(context)
    local url = start_websocket_server(context, "echo")

    local connect_info
    local close_info
    local close_requested = false
    local errors = {}
    local messages = {}
    local pings = {}
    local pongs = {}
    local send_results = {}

    local function request_close(client)
      if close_requested then return end
      close_requested = true
      send_results.close = { client:close(1000, "bye") }
    end

    local client = websocket.connect(url, {
      protocols = { "chat", "fallback" },
      timeout = 5,
      on_connect = function(current, info, session)
        connect_info = {
          status = current:get_status(),
          protocol = current.protocol,
          response_protocol = info.protocol,
          attempt = session.attempt,
          is_reconnect = session.is_reconnect,
        }
        send_results.text = { current:send("hello") }
        send_results.binary = { current:send_binary("\0\1") }
        send_results.ping = { current:ping("cli-ping") }
      end,
      on_message = function(current, message, is_binary)
        messages[#messages + 1] = {
          message = message,
          is_binary = is_binary,
        }
        if #messages >= 2 and #pongs >= 1 then
          request_close(current)
        end
      end,
      on_ping = function(_, payload)
        pings[#pings + 1] = payload
      end,
      on_pong = function(current, payload)
        pongs[#pongs + 1] = payload
        if #messages >= 2 then
          request_close(current)
        end
      end,
      on_error = function(_, err)
        errors[#errors + 1] = err
      end,
      on_close = function(_, code, reason, was_clean)
        close_info = {
          code = code,
          reason = reason,
          was_clean = was_clean,
        }
      end,
    })

    wait_until(function() return close_info ~= nil end, 5)

    test.same(errors, {})
    test.not_nil(connect_info)
    test.equal(connect_info.status, "open")
    test.equal(connect_info.protocol, "chat")
    test.equal(connect_info.response_protocol, "chat")
    test.equal(connect_info.attempt, 0)
    test.not_ok(connect_info.is_reconnect)

    test.ok(send_results.text[1], send_results.text[2])
    test.ok(send_results.binary[1], send_results.binary[2])
    test.ok(send_results.ping[1], send_results.ping[2])
    test.ok(send_results.close[1], send_results.close[2])

    if #pings > 0 then
      test.contains(pings, "srv-ping")
    end
    test.contains(pongs, "cli-ping")
    test.ok(has_message(messages, "echo:hello", false))
    test.ok(has_message(messages, "bin:\0\1", true))
    test.equal(select(1, client:get_status()), "closed")
    test.same(close_info, {
      code = 1000,
      reason = "bye",
      was_clean = true,
    })
  end)

  test.test("reconnects and restores the session", function(context)
    local url = start_websocket_server(context, "reconnect")

    local close_info
    local connects = {}
    local errors = {}
    local messages = {}
    local reconnects = {}
    local restore_calls = {}

    websocket.connect(url, {
      timeout = 5,
      reconnect = true,
      reconnect_delay = 0.05,
      reconnect_delay_max = 0.05,
      max_reconnect_attempts = 1,
      on_connect = function(client, _, session)
        connects[#connects + 1] = {
          attempt = session.attempt,
          is_reconnect = session.is_reconnect,
        }
        if not session.is_reconnect then
          client:send("hello")
        end
      end,
      on_reconnect = function(_, info)
        reconnects[#reconnects + 1] = {
          attempt = info.attempt,
          error = info.error,
          opened = info.opened,
        }
      end,
      restore_session = function(client, session)
        restore_calls[#restore_calls + 1] = session.attempt
        client:send("restored")
      end,
      on_message = function(client, message)
        messages[#messages + 1] = message
        client:close()
      end,
      on_error = function(_, err)
        errors[#errors + 1] = err
      end,
      on_close = function(_, code, reason, was_clean)
        close_info = {
          code = code,
          reason = reason,
          was_clean = was_clean,
        }
      end,
    })

    wait_until(function() return close_info ~= nil end, 5)

    test.same(connects, {
      { attempt = 0, is_reconnect = false },
      { attempt = 1, is_reconnect = true },
    })
    test.same(restore_calls, { 1 })
    test.same(messages, { "restored-ok" })
    test.equal(#reconnects, 1)
    test.equal(reconnects[1].attempt, 1)
    test.not_nil(reconnects[1].error)
    test.ok(reconnects[1].opened)
    test.contains(errors, reconnects[1].error)
    test.same(close_info, {
      code = 1000,
      reason = "",
      was_clean = true,
    })
  end)

  test.test("reports handshake validation failures", function(context)
    local url = start_websocket_server(context, "badaccept")

    local close_called = false
    local errors = {}
    local client = websocket.connect(url, {
      timeout = 5,
      on_error = function(_, err)
        errors[#errors + 1] = err
      end,
      on_close = function()
        close_called = true
      end,
    })

    wait_until(function()
      return select(1, client:get_status()) == "closed" and #errors > 0
    end, 5)

    local status, errmsg = client:get_status()
    test.equal(status, "closed")
    test.equal(errmsg, "websocket handshake validation failed")
    test.same(errors, { "websocket handshake validation failed" })
    test.not_ok(close_called)
  end)
end)
