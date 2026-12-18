---@meta

---
---Access SQLite databases from the editor and worker threads. Operations
---are synchronous. For expensive queries, open a connection in a worker
---and send ordinary Lua values back to the editor.
---
---```lua
---local db = require "db"
---local conn = assert(db.open(":memory:"))
---assert(conn:exec("CREATE TABLE notes (title TEXT, pinned INTEGER)"))
---assert(conn:exec("INSERT INTO notes VALUES (?, ?)", {"Welcome", true}))
---local count = assert(conn:query_single("SELECT count(*) FROM notes"))
---local sql = "SELECT title FROM notes WHERE pinned = :pinned"
---for row in assert(conn:query(sql, {pinned = true})) do
---  print(row.title)
---end
---assert(conn:close())
---```
---
---Database errors return nil, a message and the SQLite result code.
---Invalid Lua arguments raise an error. Use parameters for values supplied
---by users. Bind ? by position starting at 1 and :name, @name or $name
---by field name without the prefix. Supply every parameter on each call.
---Booleans bind as 1 or 0, strings as text and db.blob() values
---as binary data. Use db.NULL to preserve SQL NULL in a table. Read blobs
---as binary Lua strings.
---
---LuaJIT int64_t (LL) and uint64_t (ULL) parameters bind as SQLite integers.
---Unsigned values above 9223372036854775807 return SQLITE_RANGE. To keep
---all digits, bind `tostring(id):sub(1, -4)` to a TEXT column or
---wrap those digits in db.blob(). Numeric columns may round decimal text.
---
---On LuaJIT, SQLite integers between -(2^53 - 1) and 2^53 - 1 inclusive
---are returned as numbers. Larger magnitudes return signed int64_t (LL)
---cdata, even for values bound as ULL. SQLite stores signed integers.
---Runtimes without a suitable integer type fall back to decimal strings.
---@class db
---@field version string Version of the linked SQLite library.
---@field NULL lightuserdata Sentinel for a SQL NULL value.
db = {}

---@class db.blob_value

---LuaJIT int64_t or uint64_t cdata within the signed 64-bit range.
---@class db.int64

---@alias db.params table<integer|string, string|number|boolean|lightuserdata|db.blob_value|db.int64>
---@alias db.row table<string|integer, string|number|lightuserdata|db.int64>

---
---Open a UTF-8 filename or use ":memory:" for a private in-memory database.
---Use "ro" for read-only access, "rw" to open an existing file for writing
---or "rwc" to also create the file if missing.
---@param filename string
---@param mode? "ro"|"rw"|"rwc" Defaults to "rwc".
---@return db.connection? connection
---@return string? message
---@return integer? code
function db.open(filename, mode) end

---
---Bind a binary string as a BLOB, including empty strings and embedded zeros.
---@param data string
---@return db.blob_value
function db.blob(data) end

---@class db.connection
local conn = {}

---
---Execute SQL and discard any result rows. Without parameters, SQL may
---contain multiple statements. Use BEGIN, COMMIT and ROLLBACK for transactions.
---@param sql string
---@param params? db.params Values for a single statement.
---@return boolean? ok
---@return string? message
---@return integer? code
function conn:exec(sql, params) end

---
---Run one statement and stream the results. Iterate the returned cursor
---directly for named rows or use cursor:fetch() to read one row at a time.
---Iteration releases the cursor on exhaustion. Close it if stopping early.
---Errors during a for loop raise a Lua error. Use fetch() to handle them manually.
---@param sql string
---@param params? db.params
---@return db.statement? cursor
---@return string? message
---@return integer? code
function conn:query(sql, params) end

---
---Return the first column, or the first named row when entire_row is true.
---An empty result returns nil without an error. A SQL NULL returns db.NULL.
---
---```lua
---local note = conn:query_single("SELECT * FROM notes WHERE rowid = ?", {1}, true)
---local first = conn:query_single("SELECT * FROM notes ORDER BY rowid", true)
---```
---@param sql string
---@param params? db.params|boolean Pass entire_row here when omitting parameters.
---@param entire_row? boolean
---@return string|number|lightuserdata|db.int64|db.row|nil value
---@return string? message
---@return integer? code
function conn:query_single(sql, params, entire_row) end

---
---Compile a single reusable statement. Each execution takes fresh parameters.
---
---```lua
---local insert = assert(conn:prepare("INSERT INTO notes VALUES (:title, :pinned)"))
---assert(insert:execute({title = "One", pinned = true}))
---assert(insert:execute({title = "Two", pinned = false}))
---insert:close()
---```
---@param sql string
---@return db.statement? statement
---@return string? message
---@return integer? code
function conn:prepare(sql) end

---Return the number of rows affected by the last INSERT, UPDATE or DELETE.
---@return integer
function conn:changes() end

---Return the last inserted row ID on this connection.
---@return integer|db.int64|string
function conn:last_insert_rowid() end

---Set the wait for database locks in milliseconds. Zero disables waiting.
---@param milliseconds integer
---@return boolean? ok
---@return string? message
---@return integer? code
function conn:busy_timeout(milliseconds) end

---Close the database. Close any outstanding cursors and prepared statements
---first. If the database is busy it stays open and close can be retried.
---@return boolean? ok
---@return string? message
---@return integer? code
function conn:close() end

---@class db.statement
---@overload fun():db.row?
local statement = {}

---
---Run a prepared statement. Returns true for statements without result
---columns or the statement itself as a cursor. Executing it again discards
---any unread rows from the previous execution.
---@param params? db.params
---@return db.statement|true|nil result
---@return string? message
---@return integer? code
function statement:execute(params) end

---
---Read the next row. Returns nil without an error at the end.
---Use "num" for a one-based array when column names repeat.
---@param mode? "assoc"|"num" Defaults to "assoc" for named fields.
---@return db.row? row
---@return string? message
---@return integer? code
function statement:fetch(mode) end

---Get the result column names in order while the statement is open.
---@return string[]
function statement:columns() end

---Release the statement and discard any unread rows. Safe to call again.
---@return boolean? ok
---@return string? message
---@return integer? code
function statement:close() end

return db
