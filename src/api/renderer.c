#include <string.h>
#include <assert.h>
#include <lua.h>

#include "api.h"
#include "renderer/backend.h"
#include "renderer/renderer.h"
#include "renderer/cache.h"
#include "renderer/window.h"
#include "utils/helpers.h"

// a reference index to a table that stores fonts during a render cycle
int RENDERER_FONT_REF = LUA_NOREF;
// a reference index to a table that stores canvases during a render cycle
int RENDERER_CANVAS_REF = LUA_NOREF;

static int font_get_options(
  lua_State *L,
  ERenFontAntialiasing *antialiasing,
  ERenFontHinting *hinting,
  int *style,
  int *ligatures,
  int *system_fallback
) {
  if (lua_gettop(L) > 2 && lua_istable(L, 3)) {
    lua_getfield(L, 3, "antialiasing");
    if (lua_isstring(L, -1)) {
      const char *antialiasing_str = lua_tostring(L, -1);
      if (antialiasing_str) {
        if (strcmp(antialiasing_str, "none") == 0) {
          *antialiasing = FONT_ANTIALIASING_NONE;
        } else if (strcmp(antialiasing_str, "grayscale") == 0) {
          *antialiasing = FONT_ANTIALIASING_GRAYSCALE;
        } else if (strcmp(antialiasing_str, "subpixel") == 0) {
          *antialiasing = FONT_ANTIALIASING_SUBPIXEL;
        } else {
          return luaL_error(
            L,
            "error in font options, unknown antialiasing option: \"%s\"",
            antialiasing_str
          );
        }
      }
    }
    lua_getfield(L, 3, "hinting");
    if (lua_isstring(L, -1)) {
      const char *hinting_str = lua_tostring(L, -1);
      if (hinting_str) {
        if (strcmp(hinting_str, "slight") == 0) {
          *hinting = FONT_HINTING_SLIGHT;
        } else if (strcmp(hinting_str, "none") == 0) {
          *hinting = FONT_HINTING_NONE;
        } else if (strcmp(hinting_str, "full") == 0) {
          *hinting = FONT_HINTING_FULL;
        } else {
          return luaL_error(
            L,
            "error in font options, unknown hinting option: \"%s\"",
            hinting_str
          );
        }
      }
    }
    int style_local = 0;
    lua_getfield(L, 3, "italic");
    if (lua_toboolean(L, -1))
      style_local |= FONT_STYLE_ITALIC;
    lua_getfield(L, 3, "bold");
    if (lua_toboolean(L, -1))
      style_local |= FONT_STYLE_BOLD;
    lua_getfield(L, 3, "underline");
    if (lua_toboolean(L, -1))
      style_local |= FONT_STYLE_UNDERLINE;
    lua_getfield(L, 3, "smoothing");
    if (lua_toboolean(L, -1))
      style_local |= FONT_STYLE_SMOOTH;
    lua_getfield(L, 3, "strikethrough");
    if (lua_toboolean(L, -1))
      style_local |= FONT_STYLE_STRIKETHROUGH;
    lua_getfield(L, 3, "ligatures");
    if (lua_isboolean(L, -1))
      *ligatures = lua_toboolean(L, -1);
    lua_getfield(L, 3, "system_fallback");
    if (lua_isboolean(L, -1))
      *system_fallback = lua_toboolean(L, -1);

    lua_pop(L, 9);

    if (style_local != 0)
      *style = style_local;
  }

  return 0;
}

static int f_font_load(lua_State *L) {
  const char *filename  = luaL_checkstring(L, 1);
  float size = luaL_checknumber(L, 2);
  int style = 0;
  int ligatures = false;
  int system_fallback = true;
  ERenFontHinting hinting = FONT_HINTING_SLIGHT;
  ERenFontAntialiasing antialiasing = FONT_ANTIALIASING_SUBPIXEL;

  int ret_code = font_get_options(L, &antialiasing, &hinting, &style, &ligatures, &system_fallback);
  if (ret_code > 0)
    return ret_code;

  RenFont** font = lua_newuserdata(L, sizeof(RenFont*));
  *font = ren_font_load(filename, size, antialiasing, hinting, style, ligatures, system_fallback);
  if (!*font)
    return luaL_error(L, "failed to load font: %s", SDL_GetError());
  luaL_setmetatable(L, API_TYPE_FONT);
  return 1;
}

static int f_font_copy(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX];
  bool table = api_get_fonts(L, fonts, 1);
  float size = lua_gettop(L) >= 2 ? luaL_checknumber(L, 2) : ren_font_group_get_height(fonts);
  int style = -1;
  int ligatures = -1;
  int system_fallback = -1;
  ERenFontHinting hinting = -1;
  ERenFontAntialiasing antialiasing = -1;

  int ret_code = font_get_options(L, &antialiasing, &hinting, &style, &ligatures, &system_fallback);
  if (ret_code > 0)
    return ret_code;

  if (table) {
    lua_newtable(L);
    luaL_setmetatable(L, API_TYPE_FONT);
  }
  for (int i = 0; i < FONT_FALLBACK_MAX && fonts[i]; ++i) {
    RenFont** font = lua_newuserdata(L, sizeof(RenFont*));
    *font = ren_font_copy(fonts[i], size, antialiasing, hinting, style, ligatures, system_fallback);
    if (!*font)
      return luaL_error(L, "failed to copy font: %s", SDL_GetError());
    luaL_setmetatable(L, API_TYPE_FONT);
    if (table)
      lua_rawseti(L, -2, i+1);
  }
  return 1;
}

static int f_font_group(lua_State* L) {
  int table_size;
  luaL_checktype(L, 1, LUA_TTABLE);

  table_size = lua_rawlen(L, 1);
  if (table_size <= 0)
    return luaL_error(L, "failed to create font group: table is empty");
  if (table_size > FONT_FALLBACK_MAX)
    return luaL_error(L, "failed to create font group: table size too large");

  // we also need to ensure that there are no fontgroups inside it
  for (int i = 1; i <= table_size; i++) {
    if (lua_rawgeti(L, 1, i) != LUA_TUSERDATA)
      return luaL_typeerror(L, -1, API_TYPE_FONT "(userdata)");
    lua_pop(L, 1);
  }

  luaL_setmetatable(L, API_TYPE_FONT);
  return 1;
}

static int f_font_get_path(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX];
  bool table = api_get_fonts(L, fonts, 1);

  if (table) {
    lua_newtable(L);
  }
  for (int i = 0; i < FONT_FALLBACK_MAX && fonts[i]; ++i) {
    const char* path = ren_font_get_path(fonts[i]);
    lua_pushstring(L, path);
    if (table)
      lua_rawseti(L, -2, i+1);
  }
  return 1;
}

static int f_font_set_tab_size(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX]; api_get_fonts(L, fonts, 1);
  int n = luaL_checknumber(L, 2);
  ren_font_group_set_tab_size(fonts, n);
  return 0;
}

static int f_font_gc(lua_State *L) {
  if (lua_istable(L, 1)) return 0; // do not run if its FontGroup
  RenFont** self = luaL_checkudata(L, 1, API_TYPE_FONT);
  ren_font_free(*self);

  return 0;
}

static int f_font_has_ligatures(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX]; api_get_fonts(L, fonts, 1);
  lua_pushboolean(L, ren_font_group_has_ligatures(fonts));
  return 1;
}

static int f_font_get_width(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX]; api_get_fonts(L, fonts, 1);
  size_t len;
  const char *text = luaL_checklstring(L, 2, &len);
  RenTab tab = api_check_tab(L, 3);

  lua_pushnumber(L, ren_font_group_get_width(fonts, text, len, tab, NULL));
  return 1;
}

static int f_font_get_height(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX]; api_get_fonts(L, fonts, 1);
  lua_pushnumber(L, ren_font_group_get_height(fonts));
  return 1;
}

static int f_font_get_size(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX]; api_get_fonts(L, fonts, 1);
  lua_pushnumber(L, ren_font_group_get_size(fonts));
  return 1;
}

static int f_font_set_size(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX]; api_get_fonts(L, fonts, 1);
  float size = luaL_checknumber(L, 2);
  ren_font_group_set_size(fonts, size);
  return 0;
}

static int f_font_get_metadata(lua_State *L) {
  const char* filenames[FONT_FALLBACK_MAX];
  int fonts_found = 0;
  bool table = false;
  if (lua_type(L, 1) == LUA_TSTRING) {
    fonts_found = 1;
    filenames[0] = luaL_checkstring(L, 1);
  } else {
    RenFont* fonts[FONT_FALLBACK_MAX];
    table = api_get_fonts(L, fonts, 1);
    if (table)
      lua_newtable(L);
    for (int i = 0; i < FONT_FALLBACK_MAX && fonts[i]; ++i) {
      filenames[i] = ren_font_get_path(fonts[i]);
      fonts_found++;
    }
  }

  int ret_count = 1;

  for(int f=0; f<fonts_found; f++) {
    int found = 0;
    FontMetaData *data;
    bool monospaced = false;
    int error = ren_font_get_metadata(filenames[f], &data, &found, &monospaced);

    if ((error == 0 && found > 0) || fonts_found > 1) {
      int meta_idx = table ? 3 : 2;
      lua_newtable(L);
      for (int i=0; i<found; i++) {
        switch(data[i].tag) {
          case FONT_FAMILY:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "family");
            break;
          case FONT_SUBFAMILY:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "subfamily");
            break;
          case FONT_ID:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "id");
            break;
          case FONT_FULLNAME:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "fullname");
            break;
          case FONT_VERSION:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "version");
            break;
          case FONT_PSNAME:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "psname");
            break;
          case FONT_TFAMILY:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "tfamily");
            break;
          case FONT_TSUBFAMILY:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "tsubfamily");
            break;
          case FONT_WWSFAMILY:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "wwsfamily");
            break;
          case FONT_WWSSUBFAMILY:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "wwssubfamily");
            break;
          case FONT_SAMPLETEXT:
            lua_pushlstring(L, data[i].value, data[i].len);
            lua_setfield(L, meta_idx, "sampletext");
            break;
        }
        free(data[i].value);
      }

      lua_pushboolean(L, monospaced);
      lua_setfield(L, meta_idx, "monospace");
      free(data);

      if (table)
        lua_rawseti(L, 2, f+1);
    } else if (error == 2) {
      lua_pushnil(L);
      lua_pushstring(L, "could not retrieve the font meta data");
      ret_count = 2;
      break;
    } else {
      lua_pushnil(L);
      lua_pushstring(L, "no meta data found");
      ret_count = 2;
      break;
    }
  }

  return ret_count;
}


static int f_show_debug(lua_State *L) {
  luaL_checkany(L, 1);
  rencache_show_debug(lua_toboolean(L, 1));
  return 0;
}


static int f_get_size(lua_State *L) {
  int w = 0, h = 0;
  RenWindow *window = ren_get_target_window();
  if (window) {
    RenSurface rs = rencache_get_surface(&window->cache);
    ren_get_size(&rs, &w, &h);
  }
  lua_pushnumber(L, w);
  lua_pushnumber(L, h);
  return 2;
}


static int f_begin_frame(UNUSED lua_State *L) {
  assert(ren_get_target_window() == NULL);
  RenWindow *window = *(RenWindow**)luaL_checkudata(L, 1, API_TYPE_RENWINDOW);
  ren_set_target_window(window);
  rencache_begin_frame(&window->cache);
  return 0;
}


static int f_end_frame(lua_State *L) {
  RenWindow *window = ren_get_target_window();
  assert(window != NULL);
  rencache_end_frame(&window->cache);
  ren_set_target_window(NULL);
#ifndef LUA_JITLIBNAME
  // clear the font reference table
  lua_newtable(L);
  lua_rawseti(L, LUA_REGISTRYINDEX, RENDERER_FONT_REF);
#endif
  // clear the canvas reference table
  lua_newtable(L);
  lua_rawseti(L, LUA_REGISTRYINDEX, RENDERER_CANVAS_REF);
  return 0;
}


static RenRect rect_to_grid(lua_Number x, lua_Number y, lua_Number w, lua_Number h) {
  int x1 = (int) (x + 0.5), y1 = (int) (y + 0.5);
  int x2 = (int) (x + w + 0.5), y2 = (int) (y + h + 0.5);
  return (RenRect) {x1, y1, x2 - x1, y2 - y1};
}


static int f_set_clip_rect(lua_State *L) {
  lua_Number x = luaL_checknumber(L, 1);
  lua_Number y = luaL_checknumber(L, 2);
  lua_Number w = luaL_checknumber(L, 3);
  lua_Number h = luaL_checknumber(L, 4);
  RenRect rect = rect_to_grid(x, y, w, h);
  RenWindow *window = ren_get_target_window();
  if (!window) {
    return luaL_error(L, "no target window found");
  } else {
    rencache_set_clip_rect(&window->cache, rect);
  }
  return 0;
}


static int f_draw_rect(lua_State *L) {
  lua_Number x = luaL_checknumber(L, 1);
  lua_Number y = luaL_checknumber(L, 2);
  lua_Number w = luaL_checknumber(L, 3);
  lua_Number h = luaL_checknumber(L, 4);
  RenRect rect = rect_to_grid(x, y, w, h);
  RenColor color = api_check_color(L, 5, 255);
  RenWindow *window = ren_get_target_window();
  if (!window) {
    return luaL_error(L, "no target window found");
  } else {
    rencache_draw_rect(&window->cache, rect, color, false);
  }
  return 0;
}

static int f_draw_pixels(lua_State *L) {
  size_t len;
  const char *bytes = luaL_checklstring(L, 1, &len);

  lua_Integer x = luaL_checkinteger(L, 2);
  lua_Integer y = luaL_checkinteger(L, 3);
  lua_Integer w = luaL_checkinteger(L, 4);
  lua_Integer h = luaL_checkinteger(L, 5);
  luaL_argcheck(L, w > 0, 4, "must be a positive non-zero integer");
  luaL_argcheck(L, h > 0, 5, "must be a positive non-zero integer");

  RenWindow *window = ren_get_target_window();
  if (!window) {
    return luaL_error(L, "no target window found");
  }

  RenRect rect = { .x = x, .y = y, .width = w, .height = h };
  rencache_draw_pixels(&window->cache, rect, bytes, len);
  return 0;
}


static int f_draw_poly(lua_State *L) {
  static const char normal_tag[] = { POLY_NORMAL };
  static const char conic_bezier_tag[] = { POLY_NORMAL, POLY_CONTROL_CONIC, POLY_NORMAL };
  static const char cubic_bezier_tag[] = { POLY_NORMAL, POLY_CONTROL_CUBIC, POLY_CONTROL_CUBIC, POLY_NORMAL };

  RenWindow *window = ren_get_target_window();
  if (!window) {
    return luaL_error(L, "no target window found");
  }

  luaL_checktype(L, 1, LUA_TTABLE);
  RenColor color = api_check_color(L, 2, 255);
  lua_settop(L, 2);

  luaL_checkstack(L, 3, "not enough stack slots for polygon");
  /* Read arrays directly so no Lua callback can bypass native cleanup. */
  size_t len = lua_rawlen(L, 1);
  if (len > MAX_POLY_POINTS) return luaL_error(L, "too many points");
  /* Each array entry contributes at most four points. Reserve once. */
  size_t capacity = len > MAX_POLY_POINTS / 4 ? MAX_POLY_POINTS : len * 4;
  RenPoint *points = len ? SDL_malloc(capacity * sizeof(*points)) : NULL;
  if (len && !points) return luaL_error(L, "polygon allocation failed");
  int npoints = 0;
  for (size_t i = 1; i <= len; i++) {
    lua_rawgeti(L, 1, i);
    if (!lua_istable(L, -1)) {
      SDL_free(points);
      return luaL_error(L, "polygon point must be a table");
    }
    const char *current_tag;
    size_t coord_len = lua_rawlen(L, -1);
    switch (coord_len) {
      case 2: current_tag = normal_tag;       break; // 1 curve point
      case 6: current_tag = conic_bezier_tag; break; // a conic bezier with 2 curve points and 1 control point
      case 8: current_tag = cubic_bezier_tag; break; // a cubic bezier with 2 curve points and 2 control points
      default:
        SDL_free(points);
        return luaL_error(L, "invalid number of points, expected 2, 6 and 8, got %d", (int)coord_len);
    }
    if (coord_len / 2 > MAX_POLY_POINTS - npoints) {
      SDL_free(points);
      return luaL_error(L, "too many points");
    }
    int table_idx = lua_gettop(L);
    for (int j = 1; j <= coord_len; j += 2) {
      lua_rawgeti(L, table_idx, j);
      if (!lua_isnumber(L, -1)) {
        SDL_free(points);
        return luaL_error(L, "polygon coordinate must be a number");
      }
      points[npoints].x = lua_tonumber(L, -1);
      lua_pop(L, 1);
      lua_rawgeti(L, table_idx, j + 1);
      if (!lua_isnumber(L, -1)) {
        SDL_free(points);
        return luaL_error(L, "polygon coordinate must be a number");
      }
      points[npoints].y = lua_tonumber(L, -1);
      lua_pop(L, 1);
      points[npoints++].tag = current_tag[(j - 1) / 2];
    }
    lua_pop(L, 1);
  }
  RenRect res = rencache_draw_poly(&window->cache, points, npoints, color);
  SDL_free(points);
  lua_pushinteger(L, res.x);     lua_pushinteger(L, res.y);
  lua_pushinteger(L, res.width); lua_pushinteger(L, res.height);
  return 4;
}


static int f_draw_text(lua_State *L) {
  RenFont* fonts[FONT_FALLBACK_MAX];
  api_get_fonts(L, fonts, 1);

#ifndef LUA_JITLIBNAME
  // stores a reference to this font to the reference table
  lua_rawgeti(L, LUA_REGISTRYINDEX, RENDERER_FONT_REF);
  if (lua_istable(L, -1))
  {
    lua_pushvalue(L, 1);
    lua_pushboolean(L, 1);
    lua_rawset(L, -3);
  } else {
    fprintf(stderr, "warning: failed to reference count fonts\n");
  }
  lua_pop(L, 1);
#endif

  size_t len;
  const char *text = luaL_checklstring(L, 2, &len);
  double x = luaL_checknumber(L, 3);
  double y = luaL_checknumber(L, 4);
  RenColor color = api_check_color(L, 5, 255);
  RenTab tab = api_check_tab(L, 6);
  RenWindow *window = ren_get_target_window();
  if (!window) {
    return luaL_error(L, "no target window found");
  } else {
    x = rencache_draw_text(&window->cache, fonts, text, len, x, y, color, tab);
  }
  lua_pushnumber(L, x);
  return 1;
}

static int f_draw_canvas(lua_State *L) {
  RenCache* canvas = luaL_checkudata(L, 1, API_TYPE_CANVAS);
  lua_Number x = luaL_checknumber(L, 2);
  lua_Number y = luaL_checknumber(L, 3);

  // Queued draws hold a raw pointer; retain the canvas until end_frame,
  // including LuaJIT builds where fonts and other draw calls use FFI.
  lua_rawgeti(L, LUA_REGISTRYINDEX, RENDERER_CANVAS_REF);
  if (lua_istable(L, -1))
  {
    lua_pushvalue(L, 1);
    lua_pushboolean(L, 1);
    lua_rawset(L, -3);
  } else {
    fprintf(stderr, "warning: failed to reference count canvas\n");
  }
  lua_pop(L, 1);

  int canvas_w, canvas_h;
  canvas->backend->get_canvas_size(canvas, &canvas_w, &canvas_h);
  RenRect rect = {
    .x = x, .y = y,
    .width = canvas_w,
    .height = canvas_h
  };
  RenWindow *window = ren_get_target_window();
  if (!window) {
    return luaL_error(L, "no target window found");
  } else {
    rencache_draw_canvas(&window->cache, rect, canvas);
  }
  return 0;
}

static int f_to_canvas(lua_State *L) {
  int arg = 1;
  RenWindow *window = NULL;
  RenWindow **window_arg = luaL_testudata(L, arg, API_TYPE_RENWINDOW);
  bool explicit_window = window_arg != NULL;
  if (window_arg) {
    window = *window_arg;
    arg++;
  }

  lua_Number x = luaL_checknumber(L, arg++);
  lua_Number y = luaL_checknumber(L, arg++);
  lua_Number w = luaL_checknumber(L, arg++);
  lua_Number h = luaL_checknumber(L, arg++);

  // TODO: this is duplicated code from canvas.f_new, maybe add this to the utils?
  SDL_Surface *dst = SDL_CreateSurface(w, h, SDL_PIXELFORMAT_RGBA32);
  RenSurface rs;
  if (!window)
    window = ren_get_target_window();
  if (!window) {
    return luaL_error(L, "no target window found");
  } else {
    rs = rencache_get_surface(&window->cache);
  }
  RenRect capture_rect = { .x = x, .y = y, .width = w, .height = h };
  if (explicit_window && window->cache.backend->capture_window) {
    SDL_DestroySurface(dst);
    dst = window->cache.backend->capture_window(&window->cache, capture_rect);
    if (!dst)
      return luaL_error(L, "error capturing renderer target: %s", SDL_GetError());
  } else {
    SDL_Rect rect = { .x = x, .y = y, .w = w, .h = h };
    SDL_BlitSurface(rs.surface, &rect, dst, NULL);
  }

  api_push_canvas(L, dst);

  return 1;
}

static const luaL_Reg lib[] = {
  { "show_debug",         f_show_debug         },
  { "get_size",           f_get_size           },
  { "begin_frame",        f_begin_frame        },
  { "end_frame",          f_end_frame          },
  { "set_clip_rect",      f_set_clip_rect      },
  { "draw_rect",          f_draw_rect          },
  { "draw_pixels",        f_draw_pixels        },
  { "draw_text",          f_draw_text          },
  { "draw_poly",          f_draw_poly          },
  { "draw_canvas",        f_draw_canvas        },
  { "to_canvas",          f_to_canvas          },
  { NULL,                 NULL                 }
};

static const luaL_Reg fontLib[] = {
  { "__gc",               f_font_gc                 },
  { "load",               f_font_load               },
  { "copy",               f_font_copy               },
  { "group",              f_font_group              },
  { "set_tab_size",       f_font_set_tab_size       },
  { "has_ligatures",      f_font_has_ligatures      },
  { "get_width",          f_font_get_width          },
  { "get_height",         f_font_get_height         },
  { "get_size",           f_font_get_size           },
  { "set_size",           f_font_set_size           },
  { "get_path",           f_font_get_path           },
  { "get_metadata",       f_font_get_metadata       },
  { NULL, NULL }
};

int luaopen_renderer(lua_State *L) {
#ifndef LUA_JITLIBNAME
  // gets a reference on the registry to store font data
  lua_newtable(L);
  RENDERER_FONT_REF = luaL_ref(L, LUA_REGISTRYINDEX);
#endif

  // gets a reference on the registry to store canvas data
  lua_newtable(L);
  RENDERER_CANVAS_REF = luaL_ref(L, LUA_REGISTRYINDEX);

  luaL_newlib(L, lib);
  luaL_newmetatable(L, API_TYPE_FONT);
  luaL_setfuncs(L, fontLib, 0);
  lua_pushvalue(L, -1);
  lua_setfield(L, -2, "__index");
  lua_setfield(L, -2, "font");
  return 1;
}
