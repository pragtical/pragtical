local test = require "core.test"

test.describe("string utf8 wrappers", function()
  test.test("export the documented string.u* helpers", function()
    local aliases = {
      ubyte = "byte",
      uchar = "char",
      ucompile = "compile",
      ufind = "find",
      ufind_offsets = "find_offsets",
      ugmatch = "gmatch",
      ugsub = "gsub",
      ulen = "len",
      ulower = "lower",
      umatch = "match",
      ureverse = "reverse",
      usub = "sub",
      uupper = "upper",
      uescape = "escape",
      ucharpos = "charpos",
      unext = "next",
      uinsert = "insert",
      uremove = "remove",
      uwidth = "width",
      uwidthindex = "widthindex",
      utitle = "title",
      ufold = "fold",
      uncasecmp = "ncasecmp",
      uisvalid = "isvalid",
      uclean = "clean",
      uinvalidoffset = "invalidoffset",
      uisnfc = "isnfc",
      unormalize_nfc = "normalize_nfc",
      uoffset = "offset",
      ucodepoint = "codepoint",
      ucodes = "codes"
    }

    for string_name, utf8_name in pairs(aliases) do
      test.type(string[string_name], "function", "missing string." .. string_name)
      test.equal(string[string_name], utf8extra[utf8_name])
    end
  end)

  test.test("finds UTF-8 patterns using inclusive byte offsets", function()
    local s = "😀 ÁÉ aba ΩΨ"
    test.same({s:ufind("(%u+)")}, {3, 4, "ÁÉ"})
    test.same({s:ufind_offsets("()(%u+)()")}, {6, 9})
    test.same({s:ufind_offsets("%u+", 10)}, {15, 18})
    test.same({s:ufind_offsets("^%u+", -4)}, {15, 18})
    test.same({s:ufind_offsets("$")}, {19, 18})
    test.same({string.ufind_offsets("é.a", ".", 1, true)}, {3, 3})
    test.is_nil(s:ufind_offsets("%u+", 1, true))
    test.error(function() s:ufind_offsets(".", 2) end, "continuation byte")
    test.error(function() s:ufind_offsets("[") end, "malformed pattern")
    for _, op in ipairs { "?", "*", "-" } do
      test.same({s:ufind_offsets("x" .. op .. "%u+")}, {6, 9})
    end
  end)

  test.test("matches ASCII classes like the Unicode matcher", function()
    for class in ("acdglpstuwxzACDGLPSTUWXZ"):gmatch(".") do
      local pattern = "%" .. class
      local compiled = string.ucompile(pattern)
      for i = 0, 127 do
        local s = string.char(i)
        test.equal(s:ufind_offsets(pattern), (s:ufind(pattern)))
        test.equal(compiled:find_offsets(s), (s:ufind(pattern)))
      end
    end
  end)

  test.test("reuses compiled patterns with the same UTF-8 byte ranges", function()
    for _, source in ipairs {
      "SQLITE_%u+", "%f[%a][%a_][%w_]*%f[%W]", "%u+%f[%z]", "a?b*c+",
      "a+ab", "^%u+", "()a+()", "%b()", "(%a+)%s+%1", "a.-b", "%z+", "%s*",
      "abcdefghijklmnop%u+", "abcdefghijklmno()", "()漢字仮名%d+"
    } do
      local p = utf8extra.compile(source)
      test.type(p:is_jit(), "boolean")
      for _, s in ipairs {
        "", "aab_1 abc", "XYZ", "a\0\0a", "xx (ab) abc abc", "SQLITE_X",
        "😀 SQLITE_ÁÉ", string.rep("x", 300) .. "ABC", string.rep("界", 110) .. "Ω",
        "abcdefghijklmno", "abcdefghijklmnopABC", "xabcdefghijklmnoQ",
        "xabcdefghijklmnXQ", "漢字仮", "é漢字仮名123"
      } do
        for _, init in ipairs { 1, s:uoffset(2) or 1, #s + 1 } do
          local expected = {s:ufind_offsets(source, init)}
          test.same({p:find_offsets(s, init)}, expected)
          test.same({s:ufind_offsets(p, init)}, expected)
        end
      end
    end
    local p = string.ucompile("%u+")
    test.same({string.ufind_offsets("A%u+", p, 1, true)}, {2, 4})
    test.same({p:find_offsets("éABC", -3)}, {3, 5})
    test.error(function() p:find_offsets("é", 2) end, "continuation byte")
    test.error(function() string.ucompile("["):find_offsets("a") end, "malformed pattern")
  end)

  test.test("compiled classes handle Unicode cache collisions and backtracking", function()
    -- U+00C1 and U+0101 share a cache slot but have different case.
    local upper = string.ucompile("%u+")
    test.same({upper:find("ÁāÁ")}, {1, 1})
    test.same({upper:find("āÁā")}, {2, 2})
    -- These classes overlap only outside the ASCII lookup table.
    local word = string.ucompile("[é]+()é%f[%A]")
    test.same({word:find("😀ééé!")}, {2, 4, 4})
    test.same({word:find_offsets("😀ééé!")}, {5, 10})
  end)

  test.test("compiled patterns preserve captures and UTF-8 character indices", function()
    local text = "😀 ÁÉ ÁÉ «α«β»»"
    local p = string.ucompile("()(%u+)%s+%2()")
    test.same({p:find(text)}, {3, 7, 3, "ÁÉ", 8})
    test.same({text:umatch(p)}, {3, "ÁÉ", 8})
    test.same({p:find_offsets(text)}, {6, 14})
    test.same({text:ugsub(p, "[%2]")}, {"😀 [ÁÉ] «α«β»»", 1})
    test.equal(string.ucompile("%b«»"):match(text), "«α«β»»")
    test.equal(string.ucompile("^(.-)%s+%u+$"):match("αβ Δ"), "αβ")
    test.same({string.ucompile("(%a+)()é"):match("café")}, {"caf", 4})
    for _, iterator in ipairs { string.ucompile("()"):gmatch("é😀"), ("é😀"):ugmatch("()") } do
      local positions = {}
      for i in iterator do positions[#positions + 1] = i end
      test.same(positions, {1, 2, 3})
    end
  end)

  test.test("handles UTF-8 strings by characters instead of bytes", function()
    test.equal(string.ulen("e"), 1)
    test.equal(string.ulen("e\204\129"), 2)
    test.equal(string.uchar(233), "é")
    test.equal(string.usub("héllo", 2, 4), "éll")
    test.equal(string.uinsert("hllo", 2, "e"), "hello")
    test.equal(string.uremove("héllo", 2, 4), "ho")
    test.equal(string.uoffset("éλ", 2), 3)
    test.equal(string.ulower("HELLO"), "hello")
    test.equal(string.uupper("hello"), "HELLO")
    test.equal(string.ulower("@AZ[É\0"), "@az[é\0")
    test.equal(string.uupper("`az{é\0"), "`AZ{É\0")
    test.equal(string.ufold("AZé"), "azé")
    test.equal(string.utitle("azÉ"), "AZÉ")
    test.equal(string.uncasecmp("Hello", "hello"), 0)
  end)

  test.test("supports matching and replacement helpers", function()
    local start_idx, end_idx = string.ufind("hello", "ll")
    test.equal(start_idx, 3)
    test.equal(end_idx, 4)

    local pieces = {}
    for part in string.ugmatch("a,b,c", "[^,]+") do
      table.insert(pieces, part)
    end
    test.same(pieces, {"a", "b", "c"})

    local replaced, count = string.ugsub("héllo", "é", "a", 1)
    test.equal(replaced, "hallo")
    test.equal(count, 1)
    test.equal(string.umatch("hello", "h(.*)o"), "ell")
  end)

  test.test("cleans invalid utf8 and normalizes basic text", function()
    local invalid = "\255abc"
    local cleaned, valid = string.uclean(invalid, "?")
    test.equal(cleaned, "?abc")
    test.not_ok(valid)
    test.equal(string.uinvalidoffset(invalid), 1)
    test.ok(string.uisvalid("héllo"))
    test.ok(string.uisnfc("Cafe"))

    local normalized, already_normal = string.unormalize_nfc("Cafe")
    test.equal(normalized, "Cafe")
    test.ok(already_normal)
  end)
end)

test.describe("utf8extra", function()
  test.test("keeps emoji tags and other format extenders in their graphemes", function()
    for _, suffix in ipairs { "gbeng", "gbsct", "gbwls" } do
      local tags = { "🏴" }
      for byte in suffix:gmatch(".") do tags[#tags + 1] = string.uchar(0xE0000 + byte:byte()) end
      tags[#tags + 1] = string.uchar(0xE007F)
      local flag = table.concat(tags)
      local text, spans = "a" .. flag .. "z", {}
      for first, last in utf8extra.grapheme_indices(text) do
        spans[#spans + 1] = text:sub(first, last)
      end
      test.same(spans, { "a", flag, "z" })
      local first, last = utf8extra.grapheme_indices(text, 2, #text - 1)()
      test.equal(first, 2)
      test.equal(last, #text - 1)
    end
    for _, case in ipairs {
      { "a" .. string.uchar(0x200C) .. "b", { "a" .. string.uchar(0x200C), "b" } },
      { "a" .. string.uchar(0x200B) .. "b", { "a", string.uchar(0x200B), "b" } },
      { "a" .. string.uchar(0xE0001) .. "b", { "a", string.uchar(0xE0001), "b" } }
    } do
      local spans = {}
      for first, last in utf8extra.grapheme_indices(case[1]) do
        spans[#spans + 1] = case[1]:sub(first, last)
      end
      test.same(spans, case[2])
    end
  end)

  test.test("keeps extended graphemes together within the supplied byte span", function()
    for _, cluster in ipairs {
      "e\204\129", "👨‍💻", "👩🏽‍💻", "🇺🇸", "⚙️", "क्‍ष", "각", "ᅟᅡ", "\r\n"
    } do
      local text = "a" .. cluster .. "z"
      local spans = {}
      for first, last in utf8extra.grapheme_indices(text) do
        spans[#spans + 1] = text:sub(first, last)
      end
      test.same(spans, { "a", cluster, "z" })
      local iter = utf8extra.grapheme_indices(text, 2, #text - 1)
      local first, last = iter()
      test.equal(first, 2)
      test.equal(last, #text - 1)
      test.equal(iter(), nil)
    end
    for _, invalid in ipairs { "\240\159", "e\204", "\255", "\237\160\128" } do
      test.not_ok(pcall(function()
        for _ in utf8extra.grapheme_indices(invalid) do end
      end))
    end
  end)

  test.test("keeps emoji extensions intact beside ASCII text", function()
    for _, expected in ipairs {
      { "a", "🚀", " ", "b" },
      { "🚀\204\129", " ", "b" },
      { "a" .. string.uchar(0x1F3FD), " ", "🚀" },
      { "1️⃣", " ", "🚀" },
      { "a", "🇺🇸", " ", "b" }
    } do
      local text, spans = table.concat(expected), {}
      for first, last in utf8extra.grapheme_indices(text) do
        spans[#spans + 1] = text:sub(first, last)
      end
      test.same(spans, expected)
    end
  end)

  test.test("exports the documented helpers", function()
    for _, name in ipairs({
      "byte", "find", "gmatch", "gsub", "lower", "match", "reverse",
      "sub", "upper", "escape", "charpos", "next", "insert", "remove",
      "width", "widthindex", "title", "fold", "ncasecmp", "isvalid",
      "clean", "invalidoffset", "isnfc", "normalize_nfc", "char",
      "codes", "codepoint", "len", "offset"
    }) do
      test.type(utf8extra[name], "function", "missing utf8extra." .. name)
    end
    test.type(utf8extra.charpattern, "string")
  end)

  test.test("provides codepoint and iterator helpers", function()
    local text = utf8extra.char(233, 955)
    test.equal(text, "éλ")

    local cp1, cp2 = utf8extra.codepoint(text, 1, -1, true)
    test.equal(cp1, 233)
    test.equal(cp2, 955)

    local seen = {}
    for pos, codepoint in utf8extra.codes(text, true) do
      table.insert(seen, {pos, codepoint})
    end
    test.same(seen, {{1, 233}, {3, 955}})
  end)

  test.test("supports escaping, indexing and width helpers", function()
    test.equal(utf8extra.escape("%u{233}%u{955}"), "éλ")

    local pos, codepoint = utf8extra.charpos("éλ", 1, 1)
    test.equal(pos, 3)
    test.equal(codepoint, 955)

    local next_pos, next_codepoint = utf8extra.next("éλ", 1)
    test.equal(next_pos, 3)
    test.equal(next_codepoint, 955)

    local width = utf8extra.width("ab")
    test.equal(width, 2)

    local idx, offset, glyph_width = utf8extra.widthindex("ab", 2)
    test.equal(idx, 2)
    test.equal(offset, 1)
    test.equal(glyph_width, 1)
  end)
end)
