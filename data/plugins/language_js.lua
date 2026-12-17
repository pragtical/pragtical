-- mod-version:3
local syntax = require "core.syntax"

-- Match a regex literal in one pass. A slash inside a character class
-- or after a backslash does not end the literal.
local regex_literal = [=[/(?![/*])(?x:
  (?: [^/\\[\r\n]++ | \\. | \[ (?: [^\\\]\r\n]++ | \\. )*+ \] )++
  / [dgimsuvy]*
)]=]

-- Tokenizer regexes see only the remaining text. Match the prefix too
-- so we can distinguish an expression starting with / from division.
local function regex_after(prefix, kind, suffix)
  return {
    regex = prefix .. [=[()\s*]=] .. regex_literal .. (suffix or ""),
    type = { kind, "string" }
  }
end

-- Check only the current JSX tag. A comparison like a<b or i<10 must
-- not turn into markup just because there is a '>' later on the line.
local tag_name = [=[[a-zA-Z_$][\w$.-]*+]=]
local attributes = [=[(?x:
  (?(DEFINE) (?<expr> \{ (?: [^{}]++ | (?&expr) )*+ \} ) )
  (?: \s++ (?:
      [\w$:-]++ (?: \s*+ = \s*+ (?: "[^"]*" | '[^']*' | (?&expr) ) )?
    | (?&expr)
  ) )*+ \s*+
)]=]
local closing_tag = "</()" .. tag_name .. [=[()\s*>]=]

syntax.add {
  name = "JavaScript",
  files = { "%.js$", "%.json$", "%.cson$", "%.mjs$", "%.cjs$" },
  comment = "//",
  block_comment = { "/*", "*/" },
  patterns = {
    -- Comments
    { pattern = "//.*",                      type = "comment"  },
    { pattern = { "/%*", "%*/" },            type = "comment"  },
    -- Strings
    { pattern = { '"', '"', '\\' },          type = "string"   },
    { pattern = { "'", "'", '\\' },          type = "string"   },
    { pattern = { "`", "`", '\\' },          type = "string"   },
    -- Numbers
    { regex = [[0(?:[xX][\da-fA-F_]+|[bB][01_]+|[oO][0-7_]+)n?]], type = "number" },
    { regex = [[\d[\d_]*(?:n|(?:\.[\d_]*)?(?:[eE][+-]?[\d_]+)?)]], type = "number" },
    { regex = [[\.\d[\d_]*(?:[eE][+-]?[\d_]+)?]], type = "number" },
    -- Embedded HTML (JSX)
    { pattern = { "<%s*>", "<%s*/%s*>" },
      type = "operator", syntax = ".html"
    },
    { regex = closing_tag,
      type = { "operator", "function", "operator" }
    },
    { regex = "<()" .. tag_name .. "(?=" .. attributes .. "/>)",
      type = { "operator", "function" }
    },
    { regex = { "<()" .. tag_name .. "()(?=" .. attributes .. ">)", closing_tag },
      type = { "operator", "function", "operator" }, syntax = ".html"
    },
    { regex = { [=[^\s*<()]=] .. tag_name .. "()(?=" .. attributes .. "$)", closing_tag },
      type = { "operator", "function", "operator" }, syntax = ".html"
    },
    -- Regex literals
    { regex = [=[^\s*]=] .. regex_literal, type = "string" },
    regex_after([=[[(\[{,;:?]]=], "normal"),
    regex_after([=[[=+!*%^&|~<>/-]]=], "operator"),
    regex_after(
      [=[(?:return|throw|yield|await|typeof|void|case|delete|in|of|instanceof|else|do)\b]=],
      "keyword"
    ),
    -- Allow statements like if (ok) /re/.test(s) without treating
    -- (a+b)/2 followed by a slash in a path as a regex.
    regex_after([=[\)]=], "normal", [=[(?=\s*\.[a-zA-Z_$])]=]),
    -- Operators
    { pattern = "[%+%-=/%*%^%%<>!~|&]",      type = "operator" },
    -- Functions
    { pattern = "[%a_$][%w_$]*()%s*%f[(]",   type = { "function", "normal" } },
    { pattern = "[%a_$][%w_$]*",             type = "symbol"   },
  },
  symbols = {
    ["async"]      = "keyword",
    ["await"]      = "keyword",
    ["break"]      = "keyword",
    ["case"]       = "keyword",
    ["catch"]      = "keyword",
    ["class"]      = "keyword",
    ["const"]      = "keyword",
    ["continue"]   = "keyword",
    ["debugger"]   = "keyword",
    ["default"]    = "keyword",
    ["delete"]     = "keyword",
    ["do"]         = "keyword",
    ["else"]       = "keyword",
    ["export"]     = "keyword",
    ["extends"]    = "keyword",
    ["finally"]    = "keyword",
    ["for"]        = "keyword",
    ["from"]       = "keyword",
    ["function"]   = "keyword",
    ["get"]        = "keyword",
    ["if"]         = "keyword",
    ["import"]     = "keyword",
    ["in"]         = "keyword",
    ["of"]         = "keyword",
    ["instanceof"] = "keyword",
    ["let"]        = "keyword",
    ["new"]        = "keyword",
    ["return"]     = "keyword",
    ["set"]        = "keyword",
    ["static"]     = "keyword",
    ["super"]      = "keyword",
    ["switch"]     = "keyword",
    ["throw"]      = "keyword",
    ["try"]        = "keyword",
    ["typeof"]     = "keyword",
    ["var"]        = "keyword",
    ["void"]       = "keyword",
    ["while"]      = "keyword",
    ["with"]       = "keyword",
    ["yield"]      = "keyword",
    ["true"]       = "literal",
    ["false"]      = "literal",
    ["null"]       = "literal",
    ["undefined"]  = "literal",
    ["arguments"]  = "keyword2",
    ["Infinity"]   = "keyword2",
    ["NaN"]        = "keyword2",
    ["this"]       = "keyword2",
  },
}
