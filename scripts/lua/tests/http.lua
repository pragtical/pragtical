local common = require "core.common"
local http = require "core.http"
local json = require "core.json"
local test = require "core.test"
local Server = dofile(debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]")
  .. "/../fixtures/net_server.lua")

local temp_root

local function read_file(path)
  local file, err = io.open(path, "rb")
  test.not_nil(file, err)
  local content = file:read("*a")
  file:close()
  return content
end

local function respond(server, status, headers, body)
  body, headers = body or "", headers or {}
  if not headers["Transfer-Encoding"] then headers["Content-Length"] = #body end
  headers.Connection = "close"
  local lines = { "HTTP/1.1 " .. status .. " Fixture" }
  for key, value in pairs(headers) do
    lines[#lines + 1] = key .. ": " .. value
  end
  server:write(table.concat(lines, "\r\n") .. "\r\n\r\n" .. body)
end

local function json_response(server, value)
  respond(server, 200, { ["Content-Type"] = "application/json" }, json.encode(value))
end

local function urldecode(value)
  return (value:gsub("+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function handle_request(server)
  local method, target, headers = server:request()
  local path, query_string = target:match("^([^?]*)%??(.*)$")
  local query = {}
  for key, value in query_string:gmatch("([^&=]+)=([^&]*)") do
    query[urldecode(key)] = urldecode(value)
  end
  local body = server:read(tonumber(headers["content-length"]) or 0)
  if method == "GET" and path == "/json" then
    json_response(server, {
      method = method, path = path, query = query, header = headers["x-test"]
    })
  elseif method == "GET" and path == "/redirect" then
    respond(server, 303, { Location = "/json?from=redirect" })
  elseif method == "GET" and path == "/chunked" then
    respond(server, 200, { ["Content-Type"] = "text/plain", ["Transfer-Encoding"] = "chunked" })
    for _, chunk in ipairs { "hello ", "world" } do
      server:write(string.format("%X\r\n%s\r\n", #chunk, chunk))
      server:flush()
      coroutine.yield(0.01)
    end
    server:write("0\r\n\r\n")
  elseif method == "GET" and path == "/download" then
    respond(server, 200, {
      ["Content-Type"] = "application/octet-stream",
      ["Content-Disposition"] = 'attachment; filename="payload.txt"'
    }, "downloaded-data")
  elseif method == "GET" and path == "/sse" then
    respond(server, 200, {
      ["Content-Type"] = "text/event-stream", ["Cache-Control"] = "no-cache"
    }, ": comment\nid: 42\nevent: notice\nretry: 1500\ndata: hello\ndata: world\n\ndata: final\n\n")
  elseif method == "HEAD" and path == "/head" then
    respond(server, 204, { ["X-Head"] = "ok" })
  elseif method == "OPTIONS" and path == "/options" then
    respond(server, 204, { Allow = "GET, HEAD, OPTIONS, POST, PUT, DELETE, PATCH" })
  elseif path == "/echo-body" then
    local content_type = headers["content-type"]
    json_response(server, {
      method = method, content_type = content_type, body = body,
      json = content_type and content_type:find("application/json", 1, true) and json.decode(body) or nil,
      request_id = headers["x-request-id"]
    })
  else
    respond(server, 404)
  end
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

local function await_callback(start, timeout)
  local result
  start(function(...)
    result = { n = select("#", ...), ... }
  end)
  wait_until(function() return result ~= nil end, timeout)
  return table.unpack(result, 1, result.n)
end

local function start_http_server(context)
  context.server = Server.new(handle_request)
  return "http://127.0.0.1:" .. context.server.port
end

test.describe("http", function()
  test.before_each(function(context)
    temp_root = USERDIR
      .. PATHSEP .. "http-tests-"
      .. system.get_process_id() .. "-"
      .. math.floor(system.get_time() * 1000000)
    local ok, err = common.mkdirp(temp_root)
    test.ok(ok, err)
    context.temp_root = temp_root
  end)

  test.after_each(function(context)
    if context.server then
      context.server:close()
      test.is_nil(context.server.error, context.server.error)
    end

    if context.temp_root and system.get_file_info(context.temp_root) then
      local ok, err = common.rm(context.temp_root, true)
      test.ok(ok, err)
    end
  end)

  test.test("exports the documented functions", function()
    for _, name in ipairs({
      "request", "sse", "get", "head", "options",
      "post", "put", "delete", "patch", "download",
    }) do
      test.type(http[name], "function", "missing http." .. name)
    end
    test.type(http.user_agent, "string")
  end)

  test.test("follows redirects and handles request helpers", function(context)
    local base_url = start_http_server(context)

    local redirects = {}
    local ok, err, result, info = await_callback(function(done)
      http.get(base_url .. "/redirect", { q = "hello world" }, {
        headers = {
          ["X-Test"] = "redirected",
        },
        on_redirect = function(redirect_info)
          redirects[#redirects + 1] = redirect_info
        end,
        on_done = done,
      })
    end, 5)

    test.ok(ok, err)
    test.equal(info.status, 200)
    test.equal(result.method, "GET")
    test.equal(result.path, "/json")
    test.equal(result.query.from, "redirect")
    test.equal(result.header, "redirected")
    test.equal(#redirects, 2)
    test.equal(redirects[1].status, 303)
    test.equal(redirects[2].status, 200)
    test.contains(redirects[1].url, "/redirect")
    test.contains(info.url, "/json?from=redirect")

    local post_ok, post_err, post_result, post_info = await_callback(function(done)
      http.post(base_url .. "/echo-body", "application/json", {
        name = "pragtical",
      }, {
        headers = {
          ["X-Request-ID"] = "req-123",
        },
        on_done = done,
      })
    end, 5)

    test.ok(post_ok, post_err)
    test.equal(post_info.status, 200)
    test.equal(post_result.method, "POST")
    test.equal(post_result.request_id, "req-123")
    test.contains(post_result.content_type, "application/json")
    test.equal(post_result.json.name, "pragtical")

    local head_ok, head_err, head_result, head_info = await_callback(function(done)
      http.head(base_url .. "/head", nil, {
        decode_json = false,
        on_done = done,
      })
    end, 5)

    test.ok(head_ok, head_err)
    test.equal(head_info.status, 204)
    test.equal(head_result, "")
    test.equal(head_info.headers["x-head"], "ok")

    local options_ok, options_err, options_result, options_info = await_callback(function(done)
      http.options(base_url .. "/options", nil, {
        decode_json = false,
        on_done = done,
      })
    end, 5)

    test.ok(options_ok, options_err)
    test.equal(options_info.status, 204)
    test.equal(options_result, "")
    test.contains(options_info.headers.allow, "POST")
  end)

  test.test("streams chunked responses and downloads files", function(context)
    local base_url = start_http_server(context)

    local chunks = {}
    local ok, err, result, info = await_callback(function(done)
      http.request("GET", base_url .. "/chunked", {
        on_chunk = function(chunk)
          chunks[#chunks + 1] = chunk
        end,
        on_done = done,
      })
    end, 5)

    test.ok(ok, err)
    test.is_nil(result)
    test.equal(info.status, 200)
    test.same(chunks, { "hello ", "world" })

    local progress = {}
    local download_ok, download_err, filename, download_info = await_callback(function(done)
      http.download(base_url .. "/download", {
        directory = context.temp_root .. PATHSEP .. "downloads",
        on_progress = function(downloaded, total)
          progress[#progress + 1] = { downloaded, total }
        end,
        on_done = done,
      })
    end, 5)

    test.ok(download_ok, download_err)
    test.equal(download_info.status, 200)
    test.not_nil(filename)
    test.contains(filename, "payload.txt")
    test.equal(read_file(filename), "downloaded-data")
    test.ok(#progress >= 1)
    test.same(progress[#progress], { 15, 15 })
  end)

  test.test("parses server-sent events", function(context)
    local base_url = start_http_server(context)

    local header_info
    local events = {}
    local ok, err, info = await_callback(function(done)
      http.sse(base_url .. "/sse", {
        last_event_id = "initial",
        on_header = function(current_info)
          header_info = current_info
        end,
        on_event = function(event, current_info)
          events[#events + 1] = {
            event = event.event,
            data = event.data,
            id = event.id,
            retry = event.retry,
            status = current_info and current_info.status,
          }
        end,
        on_done = done,
      })
    end, 5)

    test.ok(ok, err)
    test.equal(header_info.status, 200)
    test.equal(info.status, 200)
    test.same(events, {
      {
        event = "notice",
        data = "hello\nworld",
        id = "42",
        retry = 1500,
        status = 200,
      },
      {
        event = "message",
        data = "final",
        id = "42",
        retry = nil,
        status = 200,
      },
    })
  end)
end)
