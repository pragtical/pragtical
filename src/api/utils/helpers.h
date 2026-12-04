#ifndef API_UTILS_HELPERS_H
#define API_UTILS_HELPERS_H

#include "lua.h"
#include "renderer/cache.h"
#include <stdbool.h>

bool api_check_boolean(lua_State *L, int arg);
bool api_opt_boolean(lua_State *L, int arg, bool dflt);

RenColor api_check_color(lua_State *L, int idx, int def);

bool api_get_fonts(lua_State* L, RenFont** fonts, int idx);
RenTab api_check_tab(lua_State *L, int idx);

RenCache *api_push_canvas(lua_State *L, SDL_Surface *surface);

#endif
