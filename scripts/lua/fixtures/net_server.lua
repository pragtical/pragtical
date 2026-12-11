local core = require "core"
local net = require "net"

local Server = {}
Server.__index = Server
local next_port = system.get_process_id() % 10000

---Run a small loopback fixture alongside the client on the editor's scheduler.
---Use separate port ranges for HTTP and WebSocket, avoiding Windows port reuse.
function Server.new(handler, port_base)
  local address = assert(net.resolve_address("127.0.0.1"))
  assert(address:wait_until_resolved(1000) == "success")
  local listener, err
  for _ = 1, 64 do
    local port = (port_base or 20000) + next_port
    next_port = (next_port + 1) % 10000
    listener, err = net.create_server(address, port)
    if listener then break end
  end
  assert(listener, err)
  local self = setmetatable({ listener = listener, address = address }, Server)
  self.port = listener:get_port()
  core.add_thread(function()
    local ok, message = xpcall(function()
      local accepted = 0
      while self.listener do
        local connection, accept_err = self.listener:accept()
        assert(not accept_err, accept_err)
        if connection then
          self.connection, self.buffer = connection, ""
          self.deadline = system.get_time() + 5
          accepted = accepted + 1
          handler(self, accepted)
          self:flush()
          connection:close()
          self.connection = nil
        else
          coroutine.yield(0.001)
        end
      end
    end, debug.traceback)
    if not ok then
      self.error = message
      self:close()
    end
  end, self)
  return self
end

function Server:pause()
  assert(system.get_time() < self.deadline, "fixture connection timed out")
  coroutine.yield(0.001)
end

function Server:receive()
  local chunk, err = self.connection:read(65536)
  assert(chunk, err or "fixture client closed the connection")
  self.buffer = self.buffer .. chunk
  if chunk == "" then self:pause() end
end

function Server:read(size)
  while #self.buffer < size do self:receive() end
  local data = self.buffer:sub(1, size)
  self.buffer = self.buffer:sub(size + 1)
  return data
end

function Server:request()
  local stop = self.buffer:find("\r\n\r\n", 1, true)
  while not stop do
    self:receive()
    stop = self.buffer:find("\r\n\r\n", 1, true)
  end
  local header = self.buffer:sub(1, stop - 1)
  self.buffer = self.buffer:sub(stop + 4)
  local method, target = header:match("^(%S+) (%S+)")
  assert(method and target, "invalid fixture request")
  local headers = {}
  for key, value in header:gmatch("\r\n([^:]+):%s*([^\r\n]*)") do
    headers[key:lower()] = value
  end
  return method, target, headers
end

function Server:write(data)
  local offset = 1
  while offset <= #data do
    local count, err = self.connection:write(data:sub(offset))
    assert(count, err)
    offset = offset + count
    if count == 0 then self:pause() end
  end
end

function Server:flush()
  while true do
    local pending, err = self.connection:wait_until_drained(0)
    assert(pending, err)
    if pending == 0 then return end
    self:pause()
  end
end

function Server:close()
  core.threads[self] = nil
  if self.connection then self.connection:close() end
  -- net.server currently has no explicit close method; release it through GC.
  self.connection, self.listener, self.address = nil, nil, nil
  collectgarbage("collect")
end

return Server
