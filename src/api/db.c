#include "api.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sqlite3.h>

static char sql_null;

// A prepared statement owns its cursor. Queries prepared by db:query()
// are single-use and release the native statement at the end of iteration.
typedef struct {
  sqlite3_stmt *handle;
  int state;
  bool reusable;
} Statement;

static int failure(lua_State *L, int code, const char *message) {
  lua_pushnil(L);
  lua_pushstring(L, message);
  lua_pushinteger(L, code);
  return 3;
}

static int status(lua_State *L, sqlite3 *db, int code) {
  if (code != SQLITE_OK)
    return failure(L, code, sqlite3_errmsg(db));
  lua_pushboolean(L, 1);
  return 1;
}

static const char *check_string(lua_State *L, int index) {
  size_t length;
  const char *text = luaL_checklstring(L, index, &length);
  luaL_argcheck(L, !memchr(text, 0, length), index, "embedded NUL");
  return text;
}

static sqlite3 *check_db(lua_State *L) {
  sqlite3 **db = luaL_checkudata(L, 1, API_TYPE_DB_CONNECTION);
  luaL_argcheck(L, *db, 1, "closed database");
  return *db;
}

static int f_open(lua_State *L) {
  static const char *const modes[] = { "ro", "rw", "rwc", NULL };
  static const int flags[] = {
    SQLITE_OPEN_READONLY, SQLITE_OPEN_READWRITE, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
  };
  const char *path = check_string(L, 1);
  int mode = luaL_checkoption(L, 2, "rwc", modes);
  sqlite3 **db = lua_newuserdata(L, sizeof(*db));
  *db = NULL;
  luaL_setmetatable(L, API_TYPE_DB_CONNECTION);
  int rc = sqlite3_open_v2(path, db, flags[mode], NULL);
  if (rc == SQLITE_OK) return 1;
  failure(L, rc, *db ? sqlite3_errmsg(*db) : sqlite3_errstr(rc));
  sqlite3_close(*db);
  *db = NULL;
  return 3;
}

static int f_close(lua_State *L) {
  sqlite3 **db = luaL_checkudata(L, 1, API_TYPE_DB_CONNECTION);
  int rc = sqlite3_close(*db);
  if (rc == SQLITE_OK) *db = NULL;
  return status(L, *db, rc);
}

static int f_gc(lua_State *L) {
  sqlite3 **db = luaL_checkudata(L, 1, API_TYPE_DB_CONNECTION);
  // Lua may finalize the connection before its statements during shutdown.
  sqlite3_close_v2(*db);
  *db = NULL;
  return 0;
}

static int f_busy_timeout(lua_State *L) {
  sqlite3 *db = check_db(L);
  lua_Integer ms = luaL_checkinteger(L, 2);
  luaL_argcheck(L, ms >= 0 && ms <= INT_MAX, 2, "invalid timeout");
  return status(L, db, sqlite3_busy_timeout(db, (int) ms));
}

static int f_changes(lua_State *L) {
  lua_pushinteger(L, sqlite3_changes(check_db(L)));
  return 1;
}

#ifdef LUA_JIT
// LuaJIT has no public C API for creating cdata. Pass two exact parts
// and let LL arithmetic rebuild the signed integer, including INT64_MIN.
static bool push_int64_cdata(lua_State *L, sqlite3_int64 value) {
  static const char join[] = "local hi, lo = ...\nreturn hi * 4294967296LL + lo";
  lua_rawgetp(L, LUA_REGISTRYINDEX, join);
  if (lua_isnil(L, -1)) {
    lua_pop(L, 1);
    if (luaL_loadbuffer(L, join, sizeof(join) - 1, "=db.int64") != LUA_OK) {
      lua_pop(L, 1);
      return false; // LuaJIT built without FFI.
    }
    lua_pushvalue(L, -1);
    lua_rawsetp(L, LUA_REGISTRYINDEX, join);
  }
  lua_pushnumber(L, (lua_Number) (value / 4294967296LL));
  lua_pushnumber(L, (lua_Number) (value % 4294967296LL));
  lua_call(L, 2, 1);
  return true;
}
#endif

static void push_integer(lua_State *L, sqlite3_int64 value) {
#if LUA_VERSION_NUM < 503
  // LuaJIT stores numbers as doubles. Never silently round a 64-bit ID.
  if (value >= -9007199254740991LL && value <= 9007199254740991LL) {
    lua_pushnumber(L, (lua_Number) value);
#else
  if (value >= LUA_MININTEGER && value <= LUA_MAXINTEGER) {
    lua_pushinteger(L, (lua_Integer) value);
#endif
  } else {
#ifdef LUA_JIT
    if (push_int64_cdata(L, value)) return;
#endif
    char buf[24];
    snprintf(buf, sizeof(buf), "%lld", (long long) value);
    lua_pushstring(L, buf);
  }
}

static int f_last_insert_rowid(lua_State *L) {
  push_integer(L, sqlite3_last_insert_rowid(check_db(L)));
  return 1;
}

static int f_blob(lua_State *L) {
  size_t size;
  const char *data = luaL_checklstring(L, 1, &size);
  memcpy(lua_newuserdata(L, size), data, size);
  luaL_setmetatable(L, API_TYPE_DB_BLOB);
  return 1;
}

#ifdef LUA_JIT
static bool is_ctype(lua_State *L, int index, const char *name) {
  lua_getfield(L, -1, "istype");
  lua_pushstring(L, name);
  lua_pushvalue(L, index);
  lua_call(L, 2, 1);
  bool matches = lua_toboolean(L, -1);
  lua_pop(L, 1);
  return matches;
}

static int bind_cdata(lua_State *L, sqlite3_stmt *stmt, int i) {
  int index = lua_gettop(L);
  lua_getfield(L, LUA_REGISTRYINDEX, "_LOADED");
  lua_getfield(L, -1, "ffi");
  bool integer = lua_istable(L, -1)
    && (is_ctype(L, index, "int64_t") || is_ctype(L, index, "uint64_t"));
  lua_pop(L, 2);
  if (!integer) return SQLITE_MISMATCH;

  // LuaJIT exposes cdata through the FFI. Its LL/ULL representation keeps
  // all 64 bits, whereas converting through a Lua number can lose precision.
  const char *text = luaL_tolstring(L, index, NULL);
  char *suffix;
  errno = 0;
  sqlite3_int64 value = strtoll(text, &suffix, 10);
  bool overflow = errno == ERANGE;
  bool valid = suffix != text && (!strcmp(suffix, "LL") || !strcmp(suffix, "ULL"));
  lua_pop(L, 1);
  if (!valid) return SQLITE_MISMATCH;
  if (overflow) return SQLITE_RANGE;
  return sqlite3_bind_int64(stmt, i, value);
}
#endif

static int bind_value(lua_State *L, sqlite3_stmt *stmt, int i) {
  switch (lua_type(L, -1)) {
    case LUA_TBOOLEAN:
      return sqlite3_bind_int(stmt, i, lua_toboolean(L, -1));
    case LUA_TNUMBER: {
#if LUA_VERSION_NUM >= 503
      if (lua_isinteger(L, -1))
        return sqlite3_bind_int64(stmt, i, lua_tointeger(L, -1));
#else
      lua_Number n = lua_tonumber(L, -1);
      if (n >= -9007199254740991.0 && n <= 9007199254740991.0 && (sqlite3_int64) n == n)
        return sqlite3_bind_int64(stmt, i, (sqlite3_int64) n);
#endif
      return sqlite3_bind_double(stmt, i, lua_tonumber(L, -1));
    }
    case LUA_TSTRING: {
      size_t size;
      const char *s = lua_tolstring(L, -1, &size);
      return sqlite3_bind_text64(stmt, i, s, size, SQLITE_TRANSIENT, SQLITE_UTF8);
    }
    case LUA_TLIGHTUSERDATA:
      if (lua_touserdata(L, -1) == &sql_null)
        return sqlite3_bind_null(stmt, i);
      break;
    case LUA_TUSERDATA:
      if (luaL_testudata(L, -1, API_TYPE_DB_BLOB))
        return sqlite3_bind_blob64(stmt, i, lua_touserdata(L, -1), lua_rawlen(L, -1), SQLITE_TRANSIENT);
      break;
#ifdef LUA_JIT
    default:
      if (!strcmp(luaL_typename(L, -1), "cdata"))
        return bind_cdata(L, stmt, i);
#endif
  }
  return SQLITE_MISMATCH;
}

static int bind_params(lua_State *L, sqlite3_stmt *stmt, int params) {
  int count = sqlite3_bind_parameter_count(stmt);
  for (int i = 1; i <= count; i++) {
    if (!lua_istable(L, params))
      return failure(L, SQLITE_RANGE, "expected a table of SQL parameters");
    lua_rawgeti(L, params, i);
    const char *name = sqlite3_bind_parameter_name(stmt, i);
    if (lua_isnil(L, -1) && name) {
      lua_pop(L, 1);
      lua_pushstring(L, name + 1);
      lua_rawget(L, params);
    }
    if (lua_isnil(L, -1))
      return failure(L, SQLITE_RANGE, lua_pushfstring(L, "missing SQL parameter %d", i));
    int rc = bind_value(L, stmt, i);
    lua_pop(L, 1);
    if (rc == SQLITE_MISMATCH)
      return failure(L, rc, lua_pushfstring(L, "invalid SQL parameter %d", i));
    if (rc == SQLITE_RANGE)
      return failure(L, rc, lua_pushfstring(L,
        "SQL parameter %d exceeds the signed 64-bit range, use TEXT or BLOB", i));
    if (rc != SQLITE_OK)
      return failure(L, rc, sqlite3_errmsg(sqlite3_db_handle(stmt)));
  }
  return 0;
}

static void push_column(lua_State *L, sqlite3_stmt *stmt, int i) {
  switch (sqlite3_column_type(stmt, i)) {
    case SQLITE_INTEGER: push_integer(L, sqlite3_column_int64(stmt, i)); break;
    case SQLITE_FLOAT: lua_pushnumber(L, sqlite3_column_double(stmt, i)); break;
    case SQLITE_NULL: lua_pushlightuserdata(L, &sql_null); break;
    case SQLITE_BLOB: {
      const void *data = sqlite3_column_blob(stmt, i);
      lua_pushlstring(L, data ? data : "", sqlite3_column_bytes(stmt, i));
      break;
    }
    case SQLITE_TEXT: {
      const char *text = (const char *) sqlite3_column_text(stmt, i);
      lua_pushlstring(L, text, sqlite3_column_bytes(stmt, i));
      break;
    }
  }
}

static void push_row(lua_State *L, sqlite3_stmt *stmt, bool numeric) {
  int count = sqlite3_column_count(stmt);
  lua_createtable(L, numeric ? count : 0, numeric ? 0 : count);
  for (int i = 0; i < count; i++) {
    push_column(L, stmt, i);
    if (numeric)
      lua_rawseti(L, -2, i + 1);
    else
      lua_setfield(L, -2, sqlite3_column_name(stmt, i));
  }
}

// A write with RETURNING can still fail to commit after yielding a row.
// Both reset and finalize report that error when a cursor is stopped early.
static int finish(Statement *stmt) {
  int rc;
  if (stmt->reusable) {
    rc = sqlite3_reset(stmt->handle);
    sqlite3_clear_bindings(stmt->handle);
  } else {
    rc = sqlite3_finalize(stmt->handle);
    stmt->handle = NULL;
  }
  stmt->state = SQLITE_DONE;
  return rc;
}

static int f_statement_close(lua_State *L) {
  Statement *stmt = luaL_checkudata(L, 1, API_TYPE_DB_STATEMENT);
  stmt->reusable = false;
  int rc = finish(stmt);
  if (rc != SQLITE_OK) return failure(L, rc, sqlite3_errstr(rc));
  lua_pushboolean(L, 1);
  return 1;
}

static int f_prepare(lua_State *L) {
  sqlite3 *db = check_db(L);
  const char *sql = check_string(L, 2);
  Statement *stmt = lua_newuserdata(L, sizeof(*stmt));
  *stmt = (Statement) { .state = SQLITE_DONE, .reusable = true };
  luaL_setmetatable(L, API_TYPE_DB_STATEMENT);
  // A Lua 5.1 userdata environment must be a table. Keep the connection
  // reachable even if only the cursor survives between iterations.
  lua_createtable(L, 1, 0);
  lua_pushvalue(L, 1);
  lua_rawseti(L, -2, 1);
  lua_setuservalue(L, -2);

  const char *tail;
  int rc = sqlite3_prepare_v2(db, sql, -1, &stmt->handle, &tail);
  if (rc != SQLITE_OK) return failure(L, rc, sqlite3_errmsg(db));
  if (!stmt->handle || tail[strspn(tail, " \t\r\n\f;")]) {
    sqlite3_finalize(stmt->handle);
    stmt->handle = NULL;
    return failure(L, SQLITE_ERROR, "expected one SQL statement");
  }
  return 1;
}

typedef enum { EXEC, QUERY, SINGLE_VALUE, SINGLE_ROW, EXECUTE } Operation;

static int run(lua_State *L, Operation op) {
  int params = op == EXECUTE ? 2 : 3;
  lua_settop(L, params);
  if (!lua_isnil(L, params)) luaL_checktype(L, params, LUA_TTABLE);

  Statement *stmt;
  if (op == EXECUTE) {
    stmt = luaL_checkudata(L, 1, API_TYPE_DB_STATEMENT);
    luaL_argcheck(L, stmt->handle && stmt->reusable, 1, "expected an open prepared statement");
    int rc = finish(stmt);
    if (rc != SQLITE_OK) return failure(L, rc, sqlite3_errstr(rc));
    lua_pushvalue(L, 1);
  } else {
    int n = f_prepare(L);
    if (n != 1) return n;
    stmt = lua_touserdata(L, -1);
    stmt->reusable = false;
  }

  sqlite3_stmt *handle = stmt->handle;
  int n = bind_params(L, handle, params);
  if (n) {
    finish(stmt);
    return n;
  }
  // Step once here to report SQL errors immediately. Fetch consumes this
  // first row before advancing, including for writes with RETURNING.
  int rc = sqlite3_step(handle);
  if (op == EXEC) {
    while (rc == SQLITE_ROW) rc = sqlite3_step(handle);
  }
  if (rc != SQLITE_ROW && rc != SQLITE_DONE) {
    failure(L, rc, sqlite3_errmsg(sqlite3_db_handle(handle)));
    finish(stmt);
    return 3;
  }
  if (op == QUERY || (op == EXECUTE && sqlite3_column_count(handle))) {
    stmt->state = rc;
    return 1;
  }
  if (op == SINGLE_VALUE || op == SINGLE_ROW) {
    if (rc == SQLITE_DONE) lua_pushnil(L);
    else if (op == SINGLE_ROW) push_row(L, handle, false);
    else push_column(L, handle, 0);
  } else {
    lua_pushboolean(L, 1);
  }
  rc = finish(stmt);
  if (rc != SQLITE_OK) return failure(L, rc, sqlite3_errstr(rc));
  return 1;
}

static int f_exec(lua_State *L) {
  if (!lua_isnoneornil(L, 3)) return run(L, EXEC);
  sqlite3 *db = check_db(L);
  const char *sql = check_string(L, 2);
  // sqlite3_exec would silently treat missing parameters as NULL.
  while (*sql) {
    sqlite3_stmt *stmt;
    int rc = sqlite3_prepare_v2(db, sql, -1, &stmt, &sql);
    if (rc != SQLITE_OK) return failure(L, rc, sqlite3_errmsg(db));
    if (!stmt) continue;
    if (sqlite3_bind_parameter_count(stmt)) {
      sqlite3_finalize(stmt);
      return failure(L, SQLITE_RANGE, "expected a table of SQL parameters");
    }
    while (sqlite3_step(stmt) == SQLITE_ROW) {}
    rc = sqlite3_finalize(stmt);
    if (rc != SQLITE_OK) return failure(L, rc, sqlite3_errmsg(db));
  }
  lua_pushboolean(L, 1);
  return 1;
}

static int f_query(lua_State *L) { return run(L, QUERY); }
static int f_statement_execute(lua_State *L) { return run(L, EXECUTE); }

static int f_query_single(lua_State *L) {
  if (lua_isboolean(L, 3)) {
    lua_pushnil(L);
    lua_insert(L, 3);
  }
  if (!lua_isnoneornil(L, 4)) luaL_checktype(L, 4, LUA_TBOOLEAN);
  return run(L, lua_toboolean(L, 4) ? SINGLE_ROW : SINGLE_VALUE);
}

static int fetch(lua_State *L, bool numeric, bool iterator) {
  Statement *stmt = luaL_checkudata(L, 1, API_TYPE_DB_STATEMENT);
  if (stmt->state == SQLITE_OK) stmt->state = sqlite3_step(stmt->handle);
  if (stmt->state == SQLITE_ROW) {
    push_row(L, stmt->handle, numeric);
    stmt->state = SQLITE_OK;
    return 1;
  }
  if (stmt->state != SQLITE_DONE) {
    failure(L, stmt->state, sqlite3_errmsg(sqlite3_db_handle(stmt->handle)));
    finish(stmt);
    if (iterator) {
      lua_pop(L, 1);
      return lua_error(L);
    }
    return 3;
  }
  if (stmt->handle) finish(stmt);
  lua_pushnil(L);
  return 1;
}

static int f_statement_fetch(lua_State *L) {
  static const char *const modes[] = { "assoc", "num", NULL };
  return fetch(L, luaL_checkoption(L, 2, "assoc", modes) == 1, false);
}

static int f_statement_iterate(lua_State *L) {
  return fetch(L, false, true);
}

static int f_statement_columns(lua_State *L) {
  Statement *stmt = luaL_checkudata(L, 1, API_TYPE_DB_STATEMENT);
  luaL_argcheck(L, stmt->handle, 1, "closed statement");
  int count = sqlite3_column_count(stmt->handle);
  lua_createtable(L, count, 0);
  for (int i = 0; i < count; i++) {
    lua_pushstring(L, sqlite3_column_name(stmt->handle, i));
    lua_rawseti(L, -2, i + 1);
  }
  return 1;
}

static const luaL_Reg database_methods[] = {
  { "exec",              f_exec              },
  { "query",             f_query             },
  { "query_single",      f_query_single      },
  { "prepare",           f_prepare           },
  { "changes",           f_changes           },
  { "last_insert_rowid", f_last_insert_rowid },
  { "busy_timeout",      f_busy_timeout      },
  { "close",             f_close             },
  { "__close",           f_close             },
  { "__gc",              f_gc                },
  { NULL, NULL }
};

static const luaL_Reg statement_methods[] = {
  { "execute", f_statement_execute },
  { "fetch",   f_statement_fetch   },
  { "columns", f_statement_columns },
  { "close",   f_statement_close   },
  { "__call",  f_statement_iterate },
  { "__close", f_statement_close   },
  { "__gc",    f_statement_close   },
  { NULL, NULL }
};

static const luaL_Reg functions[] = {
  { "open", f_open },
  { "blob", f_blob },
  { NULL, NULL }
};

static void register_type(lua_State *L, const char *name, const luaL_Reg *methods) {
  luaL_newmetatable(L, name);
  luaL_setfuncs(L, methods, 0);
  lua_pushvalue(L, -1);
  lua_setfield(L, -2, "__index");
  lua_pop(L, 1);
}

int luaopen_db(lua_State *L) {
  register_type(L, API_TYPE_DB_CONNECTION, database_methods);
  register_type(L, API_TYPE_DB_STATEMENT, statement_methods);
  luaL_newmetatable(L, API_TYPE_DB_BLOB);
  lua_pop(L, 1);
  luaL_newlib(L, functions);
  lua_pushlightuserdata(L, &sql_null);
  lua_setfield(L, -2, "NULL");
  lua_pushstring(L, sqlite3_libversion());
  lua_setfield(L, -2, "version");
  return 1;
}
