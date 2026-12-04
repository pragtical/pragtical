#include "arena_allocator.h"

#include <string.h>
#include <lauxlib.h>

struct ApiArena {
  lua_State *L;
  int ref;
};

ApiArena *api_arena_init(lua_State *L) {
  lua_newtable(L);
  ApiArena *arena = lua_newuserdata(L, sizeof(ApiArena));
  arena->L = L; arena->ref = lua_gettop(L)-1;
  lua_rawseti(L, -2, 1);
  return arena;
}

void *api_arena_malloc(ApiArena *arena, size_t size) {
  if (!arena || !arena->L) return NULL;
  if (!lua_istable(arena->L, arena->ref)) luaL_error(arena->L, "invalid arena reference");
  void *data = lua_newuserdata(arena->L, size);
  lua_pushlightuserdata(arena->L, data);
  lua_pushvalue(arena->L, -2);
  lua_settable(arena->L, arena->ref);
  lua_pop(arena->L, 1);
  return data;
}

void *api_arena_zero(ApiArena *arena, size_t size) {
  void *v = api_arena_malloc(arena, size);
  return v ? memset(v, 0, size) : NULL;
}

char *api_arena_strdup(ApiArena *arena, const char *str) {
  if (!str) return NULL;
  return api_arena_copy(arena, (void *) str, (strlen(str) + 1) * sizeof(char));
}

char *api_arena_copy(ApiArena *arena, const void *ptr, size_t len) {
  if (!ptr) return NULL;
  char *output = api_arena_malloc(arena, sizeof(char) * len);
  return output ? memcpy(output, ptr, len) : NULL;
}

void api_arena_free(ApiArena *arena, void *ptr) {
  if (!arena || !arena->L || !ptr) return;
  if (!lua_istable(arena->L, arena->ref)) luaL_error(arena->L, "invalid arena reference");
  lua_pushlightuserdata(arena->L, ptr);
  lua_pushnil(arena->L);
  lua_settable(arena->L, arena->ref);
}
