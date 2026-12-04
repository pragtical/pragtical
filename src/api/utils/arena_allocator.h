/**
 * An arena allocator using the Lua state; similar to luaL_Buffer.
 * Initialize the arena with api_arena_init(), and you can use api_arena_malloc(),
 * api_arena_zero() to allocate (and optionally zero) the memory.
 * api_arena_free() can be optionally used to free memory, but this is generally not needed.
 */

#ifndef API_UTILS_ARENA_ALLOCATOR_H
#define API_UTILS_ARENA_ALLOCATOR_H

#include <lua.h>

typedef struct ApiArena ApiArena;

ApiArena *api_arena_init(lua_State *L);
void *api_arena_malloc(ApiArena *arena, size_t size);
void *api_arena_zero(ApiArena *arena, size_t size);
char *api_arena_copy(ApiArena *arena, const void *ptr, size_t len);
char *api_arena_strdup(ApiArena *arena, const char *str);
void api_arena_free(ApiArena *arena, void *ptr);

#endif
