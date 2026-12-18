local test = require "core.test"
if not package.loaded.db then
  test.skip("db", "SQLite support is disabled")
  return
end
local db = require "db"
local has_int64 = LUAJIT and load("return 1LL") ~= nil

test.describe("db", function()
  test.before_each(function(context)
    context.conn = assert(db.open(":memory:"))
  end)

  test.after_each(function(context)
    context.conn:close()
    if context.path then os.remove(context.path) end
  end)

  test.test("executes SQL and streams named rows in order", function(context)
    local conn = context.conn
    assert(conn:exec("CREATE TABLE t (name TEXT); INSERT INTO t VALUES ('first')"))
    local name = "O'Connor'); DROP TABLE t; --"
    assert(conn:exec("INSERT INTO t VALUES (:name)", { name = name }))
    test.equal(conn:last_insert_rowid(), 2)
    test.equal(conn:changes(), 1)
    test.equal(conn:query_single("SELECT count(*) FROM t"), 2)
    test.is_nil(conn:exec("UPDATE t SET name = ?"))
    test.equal(conn:query_single("SELECT name FROM t WHERE rowid = 1", true).name, "first")
    local row = assert(conn:query_single("SELECT name FROM t WHERE rowid = ?", {2}, true))
    test.equal(row.name, name)
    local names = {}
    for result in assert(conn:query("SELECT name FROM t ORDER BY rowid")) do
      names[#names + 1] = result.name
    end
    test.same(names, {"first", name})
    test.ok(conn:close())
  end)

  test.test("preserves binary data, nulls, booleans and large integers", function(context)
    local conn = context.conn
    local bytes = "Á\0\255"
    local params = { "á\0é", db.blob(bytes), false, 0.25, db.NULL }
    local result = assert(conn:query("SELECT ? AS x, ? AS x, ?, ?, ?, typeof(?2)", params))
    local columns = result:columns()
    test.equal(columns[1], "x")
    test.equal(columns[2], "x")
    test.same(result:fetch("num"), { "á\0é", bytes, 0, 0.25, db.NULL, "blob" })
    test.is_nil(result:fetch())
    test.equal(conn:query_single("SELECT NULL"), db.NULL)
    test.is_nil(conn:query_single("SELECT 1 WHERE 0"))
    test.equal(conn:query_single("SELECT ?", {db.blob("")}), "")
    local max = conn:query_single("SELECT 9223372036854775807")
    test.equal(tostring(max), has_int64 and "9223372036854775807LL" or "9223372036854775807")
  end)

  test.test("round-trips LuaJIT LL and ULL parameters without rounding", function(context)
    test.skip_if(not has_int64, "requires LuaJIT integer literals")
    local ffi = require "ffi"
    -- Keep LuaJIT syntax out of the source parsed by standard Lua.
    local min, large, max, overflow = assert(load([[
      return -9223372036854775808LL, 9007199254740993LL,
             9223372036854775807ULL, 18446744073709551615ULL
    ]]))()
    local conn = context.conn
    assert(conn:exec("CREATE TABLE ids (id INTEGER PRIMARY KEY)"))
    assert(conn:exec("INSERT INTO ids VALUES (:id)", {id = min}))
    local id = conn:last_insert_rowid()
    test.ok(ffi.istype("int64_t", id))
    test.equal(conn:query_single("SELECT id FROM ids WHERE id = ?", {id}), min)
    test.equal(conn:query_single("SELECT ?", {large}), large)
    local row = assert(conn:query_single("SELECT 9007199254740991 AS small, 9007199254740992 AS big", true))
    test.type(row.small, "number")
    test.ok(ffi.istype("int64_t", row.big))
    local stmt = assert(conn:prepare("SELECT typeof(?1), ?1"))
    local result, err, code = stmt:execute({overflow})
    test.is_nil(result)
    test.match(err, "signed 64%-bit range")
    test.equal(code, 25) -- SQLITE_RANGE
    test.is_nil(stmt:execute({ffi.new("double", 1)}))
    local values = assert(stmt:execute({max})):fetch("num")
    test.equal(values[1], "integer")
    test.ok(ffi.istype("int64_t", values[2]))
    test.equal(values[2], max)
    stmt:close()
  end)

  test.test("reuses prepared statements without stale rows or bindings", function(context)
    local conn = context.conn
    assert(conn:exec("CREATE TABLE t (id INTEGER PRIMARY KEY)"))
    local insert = assert(conn:prepare("INSERT INTO t VALUES (?)"))
    test.equal(insert:execute({1}), true)
    local ok, err, code = insert:execute({1})
    test.is_nil(ok)
    test.type(err, "string")
    test.type(code, "number")
    assert(insert:execute({2}))
    insert:close()
    local stmt = assert(conn:prepare("SELECT id FROM t WHERE id >= :min ORDER BY id"))
    local cursor = assert(stmt:execute({min = 1}))
    test.equal(cursor:fetch().id, 1)
    test.is_nil(stmt:execute({}))
    test.is_nil(stmt:execute({min = {}}))
    test.equal(assert(stmt:execute({min = 2})):fetch().id, 2)
    test.is_nil(stmt:fetch())
    test.is_nil(stmt:fetch())
    test.is_nil(conn:close())
    stmt:close()
    test.ok(conn:close())
    test.error(function() conn:query("SELECT 1") end, "closed database")
  end)

  test.test("reports bad SQL and errors encountered while iterating", function(context)
    local conn = context.conn
    test.is_nil(conn:query("SELECT * FROM missing"))
    test.is_nil(conn:query("SELECT 1; SELECT 2"))
    test.error(function() conn:exec("SELECT 1\0;") end, "embedded NUL")
    local sql = "SELECT 1 AS n UNION ALL SELECT abs(-9223372036854775808)"
    local rows = assert(conn:query(sql))
    test.equal(rows:fetch().n, 1)
    local row, err = rows:fetch()
    test.is_nil(row)
    test.type(err, "string")
    test.error(function()
      for _ in assert(conn:query(sql)) do end
    end, "overflow")
    test.ok(conn:close())
  end)

  test.test("opens a file read-only from a worker with its own connection", function(context)
    local path = require("core").temp_filename("-测试.db")
    context.path = path
    test.is_nil(db.open(path, "ro"))
    local conn = assert(db.open(path))
    assert(conn:busy_timeout(100))
    assert(conn:exec("CREATE TABLE t (id); INSERT INTO t VALUES (42)"))
    assert(conn:close())
    local worker = assert(thread.create("sqlite-reader", function(...)
      assert(select("#", ...) == 1)
      local reader = assert(require("db").open(..., "ro"))
      assert(not reader:exec("DELETE FROM t"))
      local id = assert(reader:query_single("SELECT id FROM t"))
      assert(reader:close())
      return id
    end, path))
    test.equal(worker:wait(), 42)
  end)

  test.test("reports a failed commit after the first RETURNING row", function(context)
    local major, minor = db.version:match("^(%d+)%.(%d+)")
    test.skip_if(major == "3" and tonumber(minor) < 35, "RETURNING requires SQLite 3.35")
    context.path = require("core").temp_filename(".db")
    local writer = assert(db.open(context.path))
    assert(writer:exec("PRAGMA journal_mode=DELETE; CREATE TABLE t (id); INSERT INTO t VALUES (1)"))
    local reader = assert(db.open(context.path, "ro"))
    local cursor = assert(reader:query("SELECT id FROM t"))
    local id, err, code = writer:query_single("INSERT INTO t VALUES (2) RETURNING id")
    cursor:close()
    reader:close()
    test.is_nil(id)
    test.type(err, "string")
    test.equal(code, 5) -- SQLITE_BUSY
    test.equal(writer:query_single("SELECT count(*) FROM t"), 1)
    writer:close()
  end)
end)
