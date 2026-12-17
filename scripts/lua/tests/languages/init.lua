local test = require "core.test"
local common = require "core.common"
local syntax = require "core.syntax"
local tokenizer = require "core.tokenizer"

local source_path = debug.getinfo(1, "S").source:gsub("^@", "")
local source_root = common.dirname(
  common.dirname(common.dirname(common.dirname(common.dirname(source_path))))
)

local function source_file(relative_path)
  return source_root .. PATHSEP .. relative_path
end

local fixtures = dofile(source_file("scripts/lua/tests/languages/samples/manifest"))
local sample_dir = source_file("scripts/lua/tests/languages/samples") .. PATHSEP

local function copy_table(source)
  local copy = {}
  for key, value in pairs(source) do
    copy[key] = value
  end
  return copy
end

local function deep_copy(value, seen)
  if type(value) ~= "table" then
    return value
  end

  seen = seen or {}
  if seen[value] then
    return seen[value]
  end

  local copy = {}
  seen[value] = copy
  for key, item in pairs(value) do
    copy[deep_copy(key, seen)] = deep_copy(item, seen)
  end
  return copy
end

local function load_lua_tokenizer()
  local chunk = assert(loadfile(source_file("data/core/tokenizer.lua")))
  local env = setmetatable({}, { __index = _G })
  env.require = function(name)
    if name == "tokenizer" then
      return {}
    end
    if name == "core.config" then
      local config = copy_table(require(name))
      config.native_tokenizer = false
      return config
    end
    return require(name)
  end
  setfenv(chunk, env)
  return chunk()
end

local function list_dir(path)
  local files = system.list_dir(path) or {}
  table.sort(files)
  return files
end

local function load_language_plugins(path)
  for _, name in ipairs(list_dir(path)) do
    if name:match("^language_.*%.lua$") then
      local file = path .. PATHSEP .. name
      local ok, err = pcall(function()
        assert(loadfile(file))()
      end)
      test.ok(ok, string.format("failed to load %s: %s", file, err))
    end
  end
end

local function files_key(files)
  local function normalize(value)
    return tostring(value or ""):gsub("\\", "/")
  end

  if type(files) == "table" then
    local normalized = {}
    for i, value in ipairs(files) do
      normalized[i] = normalize(value)
    end
    return table.concat(normalized, "|")
  end
  return normalize(files)
end

local function syntax_key(name, files)
  return tostring(name or "") .. "\0" .. files_key(files)
end

local function read_file(path)
  local file = assert(io.open(path, "rb"))
  local text = file:read("*a")
  file:close()
  return text
end

local function split_lines(text)
  local lines = {}
  local start = 1

  for i = 1, #text do
    if text:byte(i) == 10 then
      lines[#lines + 1] = text:sub(start, i)
      start = i + 1
    end
  end

  if start <= #text then
    lines[#lines + 1] = text:sub(start)
  end

  if #lines == 0 then
    lines[1] = ""
  end

  return lines
end

local function tokenize_line(engine, syn, state, text, first_line)
  local resume
  local options = first_line and { first_line = true } or nil
  local tokens
  local next_state = state

  repeat
    tokens, next_state, resume = engine.tokenize(syn, text, next_state, resume or options)
  until not resume

  return tokens or {}, next_state
end

local function format_tokens(tokens)
  local out = {}
  for i = 1, #tokens, 2 do
    out[#out + 1] = string.format("%s:%q", tostring(tokens[i]), tokens[i + 1])
  end
  return table.concat(out, " | ")
end

local function compare_tokens(context, actual, expected)
  test.equal(
    #actual,
    #expected,
    string.format(
      "%s token count: native=%d lua=%d\nnative=%s\nlua=%s",
      context,
      #actual,
      #expected,
      format_tokens(actual),
      format_tokens(expected)
    )
  )
  for i = 1, #expected do
    test.equal(
      actual[i],
      expected[i],
      string.format(
        "%s token %d\nnative=%s\nlua=%s",
        context,
        i,
        tostring(actual[i]),
        tostring(expected[i])
      )
    )
  end
end

local function token_ranges(tokens)
  local ranges = {}
  local col = 1
  for i = 1, #tokens, 2 do
    local text = tokens[i + 1]
    ranges[#ranges + 1] = {
      type = tokens[i],
      first = col,
      last = col + #text - 1,
      text = text
    }
    col = col + #text
  end
  return ranges
end

local function assert_range_type(context, tokens, first, last, expected_type)
  local covered_until = first - 1
  for _, range in ipairs(token_ranges(tokens)) do
    if range.last >= first and range.first <= last then
      test.equal(
        range.type,
        expected_type,
        string.format(
          "%s token %q at columns %d-%d",
          context,
          range.text,
          range.first,
          range.last
        )
      )
      covered_until = math.max(covered_until, range.last)
    end
  end
  test.ok(covered_until >= last, context .. " token coverage")
end

test.describe("language tokenizer fixtures", function()
  test.test("native tokenizer matches lua tokenizer", function()
    load_language_plugins(source_file("data/plugins"))
    load_language_plugins(source_file("subprojects/plugins/plugins"))

    local syntaxes = {}
    for _, syn in ipairs(syntax.items) do
      if syn.files then
        syntaxes[syntax_key(syn.name, syn.files)] = syn
      end
    end

    local lua_tokenizer = load_lua_tokenizer()
    local using_native = tokenizer.is_using_native()
    local covered = {}

    tokenizer.set_use_native(true)

    for _, fixture in ipairs(fixtures) do
      local key = syntax_key(fixture.name, fixture.files)
      local syn = syntaxes[key]
      test.ok(syn, "missing syntax for fixture " .. fixture.path)
      covered[key] = true

      local lines = split_lines(read_file(sample_dir .. fixture.path))
      local lua_syn = deep_copy(syn)
      local native_syn = deep_copy(syn)
      local lua_state = string.char(0)
      local native_state = string.char(0)

      tokenizer.clear_native_cache(native_syn)

      for line_idx, text in ipairs(lines) do
        local lua_tokens
        local native_tokens
        local context = string.format(
          "%s line %d (%s)",
          fixture.path,
          line_idx,
          fixture.name ~= "" and fixture.name or fixture.files
        )
        local ok, err = pcall(function()
          lua_tokens, lua_state = tokenize_line(lua_tokenizer, lua_syn, lua_state, text, line_idx == 1)
        end)
        test.ok(ok, context .. " lua tokenizer error: " .. tostring(err))

        ok, err = pcall(function()
          native_tokens, native_state = tokenize_line(
            tokenizer,
            native_syn,
            native_state,
            text,
            line_idx == 1
          )
        end)
        test.ok(ok, context .. " native tokenizer error: " .. tostring(err))

        compare_tokens(context, native_tokens, lua_tokens)
        test.equal(native_state, lua_state, context .. " state")
      end
    end

    tokenizer.set_use_native(using_native)

    for _, syn in ipairs(syntax.items) do
      if syn.files then
        local key = syntax_key(syn.name, syn.files)
        test.ok(covered[key], "missing language fixture for " .. files_key(syn.files))
      end
    end
  end)

  test.test("javascript regex literals can precede ternary colons", function()
    loadfile(source_file("data/plugins/language_js.lua"))()

    local line = 'var c = "<" === a || ">" === a ? /[(){}[\\]<>]/ : /[(){}[\\]]/;'
    local first_regex_start, first_regex_end = line:find("/[(){}[\\]<>]/", 1, true)
    local second_regex_start, second_regex_end = line:find("/[(){}[\\]]/", 1, true)
    local using_native = tokenizer.is_using_native()

    tokenizer.set_use_native(true)
    local tokens, state = tokenize_line(
      tokenizer,
      syntax.get("fixture.js"),
      string.char(0),
      line
    )
    tokenizer.set_use_native(using_native)

    test.equal(state, string.char(0))
    assert_range_type(
      "first regex literal before ternary colon",
      tokens,
      first_regex_start,
      first_regex_end,
      "string"
    )
    assert_range_type(
      "second regex literal before semicolon",
      tokens,
      second_regex_start,
      second_regex_end,
      "string"
    )
  end)

  test.test("javascript distinguishes comparisons, division, JSX and regex literals", function()
    assert(loadfile(source_file("data/plugins/language_html.lua")))()
    assert(loadfile(source_file("data/plugins/language_js.lua")))()
    local line = [=[if (k<12.11&&i<n.length&&m>0){var $x=(a+b)/2;require("../../lib");}]=]
      .. [=[let el=<Panel title="a > b">ok</Panel>,icon=<Icon size={12}/>;]=]
      .. [=[if(ok)/^abc/.test(s);]=]
      .. [=[return /a[()/]b\//gi.test($x-1e-3);]=]
    for _, engine in ipairs { require "tokenizer", load_lua_tokenizer() } do
      local syn = deep_copy(syntax.get("fixture.js"))
      local tokens, state = tokenize_line(engine, syn, string.char(0), line)
      test.equal(state, string.char(0))
      local function check(text, kind)
        local first, last = line:find(text, 1, true)
        assert_range_type(text, tokens, first, last, kind)
      end
      check("if", "keyword")
      check("12.11", "number")
      check("length", "symbol")
      check("$x", "symbol")
      check("/", "operator")
      check('"../../lib"', "string")
      check("Panel", "function")
      check("Icon", "function")
      check("/^abc/", "string")
      check([=[/a[()/]b\//gi]=], "string")
      check("-", "operator")
      check("1e-3", "number")
    end
  end)

  for _, sample in ipairs {
    { extension = "svg", language = "XML", plugin = "xml",
      header = '<svg xmlns="http://www.w3.org/2000/svg">' },
    { extension = "xhtml", language = "HTML", plugin = "html",
      header = '<html xmlns="http://www.w3.org/1999/xhtml">' },
  } do
    test.test(sample.extension .. " files are highlighted without an XML declaration", function()
      assert(loadfile(source_file("data/plugins/language_" .. sample.plugin .. ".lua")))()
      local syn = syntax.get("fixture." .. sample.extension, sample.header)
      test.equal(syn.name, sample.language)
    end)
  end
end)

for _, native in ipairs { false, true } do
  test.describe("Markdown multiline links native=" .. tostring(native), function()
    test.before_each(function(context)
      context.native = tokenizer.is_using_native()
      context.syntax = deep_copy(syntax.get("fixture.md"))
      tokenizer.set_use_native(native)
    end)

    test.after_each(function(context)
      tokenizer.clear_native_cache(context.syntax)
      tokenizer.set_use_native(context.native)
    end)

    test.test("link and image labels retain their colors across lines", function(context)
      for _, prefix in ipairs { "", "!" } do
        local first = prefix .. "[This is some very\n"
        local tokens, state = tokenize_line(tokenizer, context.syntax, "\0", first)
        test.ok(state ~= "\0")
        assert_range_type("opening delimiter", tokens, 1, #prefix + 1, "function")
        assert_range_type("first label line", tokens, #prefix + 2, #first - 1, "string")
        local last = "long link text](https://example.com/) tail\n"
        tokens, state = tokenize_line(tokenizer, context.syntax, state, last)
        test.equal(state, "\0")
        local url_first, url_last = last:find("https://example.com/", 1, true)
        assert_range_type("last label line", tokens, 1, 14, "string")
        assert_range_type("closing bracket and parenthesis", tokens, 15, url_first - 1, "function")
        assert_range_type("destination", tokens, url_first, url_last, "number")
        assert_range_type("closing parenthesis", tokens, url_last + 1, url_last + 1, "function")
        local tail = assert(last:find("tail", 1, true))
        assert_range_type("text after link", tokens, tail, tail + 3, "normal")
      end
    end)

    test.test("labels can span several lines with escaped brackets and Unicode", function(context)
      local _, state = tokenize_line(tokenizer, context.syntax, "\0", "[café \\] text\r\n")
      test.ok(state ~= "\0")
      local middle = "日本語 and \\[brackets\\]\r\n"
      local tokens
      tokens, state = tokenize_line(tokenizer, context.syntax, state, middle)
      assert_range_type("continued UTF-8 label", tokens, 1, #middle - 2, "string")
      test.ok(state ~= "\0")
      tokens, state = tokenize_line(tokenizer, context.syntax, state, "last](url)\r\n")
      test.equal(state, "\0")
      assert_range_type("last label", tokens, 1, 4, "string")
      assert_range_type("destination", tokens, 7, 9, "number")
    end)

    test.test("unfinished labels stop at blank lines or their first closing bracket", function(context)
      for _, blank in ipairs { "\n", " \t\r\n" } do
        local _, state = tokenize_line(tokenizer, context.syntax, "\0", "[unfinished label\n")
        local tokens
        tokens, state = tokenize_line(tokenizer, context.syntax, state, blank)
        test.equal(state, "\0")
        tokens, state = tokenize_line(tokenizer, context.syntax, state, "# Heading\n")
        assert_range_type("heading after broken link", tokens, 1, 9, "keyword")
      end
      local _, state = tokenize_line(tokenizer, context.syntax, "\0", "[plain bracketed\n")
      local tokens
      tokens, state = tokenize_line(tokenizer, context.syntax, state, "text] ordinary text\n")
      test.equal(state, "\0")
      assert_range_type("text after ordinary closing bracket", tokens, 7, 19, "normal")
    end)

    test.test("escaped openings and other bracket constructs keep their existing behavior", function(context)
      for _, line in ipairs {
        "\\[escaped opening\n", "[[unfinished wiki\n", "[^unfinished footnote\n"
      } do
        local _, state = tokenize_line(tokenizer, context.syntax, "\0", line)
        test.equal(state, "\0", line)
      end
      local single = "[label](url) [key::value] [[wiki]] [^note]\n"
      local tokens, state = tokenize_line(tokenizer, context.syntax, "\0", single)
      test.equal(state, "\0")
      assert_range_type("single-line label", tokens, 2, 6, "string")
      assert_range_type("single-line destination", tokens, 9, 11, "number")
      local metadata = assert(single:find("key", 1, true))
      assert_range_type("inline metadata", tokens, metadata, metadata + 2, "string")
      local wiki = assert(single:find("wiki", 1, true))
      assert_range_type("wikilink", tokens, wiki, wiki + 3, "number")
    end)

    test.test("code fences keep link-like text inside their code region", function(context)
      local _, state = tokenize_line(tokenizer, context.syntax, "\0", "```\n")
      for _, line in ipairs { "[text on\n", "two lines](url)\n" } do
        local tokens
        tokens, state = tokenize_line(tokenizer, context.syntax, state, line)
        assert_range_type("fenced text", tokens, 1, #line, "string")
      end
      local _, final_state = tokenize_line(tokenizer, context.syntax, state, "```\n")
      test.equal(final_state, "\0")
    end)
  end)
end
