#include "api.h"
#include "../tokenizer/lutf8.h"
#include "../tokenizer/regex.h"
#include "../tokenizer/arena.h"

#include <SDL3/SDL.h>

#include <ctype.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define API_TYPE_TOKENIZER_SYNTAX "TokenizerSyntax"
#define API_TYPE_TOKENIZER_ARENA "TokenizerArena"
#define API_TYPE_TOKENIZER_RESUME "TokenizerResume"
#define TOKENIZER_SYNTAX_CACHE_FIELD "_tokenizer_native_cache"
#define TOKENIZER_ARENA_FIELD "_tokenizer_native_arena"

static char tokenizer_syntax_map_key;
static char tokenizer_syntax_get_key;
static char tokenizer_arena_key;

typedef struct {
  char *data;
  size_t len;
} TokenizerString;

/* Keep each imported type alive for the lifetime of the syntax. Reusing
 * the Lua string avoids re-interning its name for every output token. */
typedef struct {
  const char *name;
  int ref;
} TokenizerType;

static const TokenizerType normal_type = { "normal", LUA_NOREF };
static const TokenizerType incomplete_type = { "incomplete", LUA_NOREF };

typedef struct {
  size_t count;
  TokenizerType *items;
} TokenizerTypeList;

typedef struct {
  TokenizerString key;
  TokenizerType value;
} TokenizerSymbol;

typedef struct {
  size_t count;
  TokenizerSymbol *items;
  uint64_t lengths[256];
} TokenizerSymbolTable;

typedef struct {
  unsigned char bytes[32];
  bool any;
  bool maybe_non_ascii;
  bool unknown;
} TokenizerStarterSet;

typedef enum {
  TOKENIZER_FAST_NONE,
  TOKENIZER_FAST_LITERAL,
  TOKENIZER_FAST_LINE_COMMENT,
  TOKENIZER_FAST_COMPILED
} TokenizerFastKind;

struct TokenizerSyntax;

typedef struct {
  bool disabled;
  bool is_regex;
  bool has_pair;
  bool has_subsyntax;
  bool first_line;
  bool reported_bad_pattern;
  bool whole_line[2];
  regex_pattern regex[2];
  bool regex_ready[2];
  const uint8_t *regex_starters;
  TokenizerStarterSet starters[2];
  TokenizerFastKind fast_kind[2];
  utf8_pattern *compiled[2];
  utf8_jit_fn ascii_matcher;
  size_t captures;
  TokenizerString fast_literal[2];
  TokenizerString code[2];
  TokenizerString anchored_code[2];
  TokenizerString escape;
  TokenizerString display_pattern;
  TokenizerTypeList types;
  struct TokenizerSyntax *subsyntax;
  uint64_t fallback_match_calls;
  uint64_t attempted, accepted;
} TokenizerPattern;

typedef struct TokenizerSyntax {
  bool importing;
  bool imported;
  bool has_unknown_starters;
  unsigned char starter_bytes[32];
  TokenizerString name;
  size_t pattern_count;
  TokenizerPattern *patterns;
  TokenizerSymbolTable symbols;
  size_t compiled_patterns;
  size_t fallback_patterns;
  /* Rule indices in declaration order for each ASCII byte, all non-ASCII
   * characters (128), and end of line (129). */
  size_t offsets[131];
  unsigned *candidates;
  uint64_t starts;
  uint64_t normal_run_skips;
} TokenizerSyntax;

typedef struct {
  TokenizerSyntax syntax;
} TokenizerSyntaxUserdata;

typedef struct {
  Arena arena;
  bool initialized;
} TokenizerArenaUserdata;

typedef struct {
  const char *text;
  size_t byte_len;
  size_t char_len;
  size_t *char_offsets;
  bool is_ascii;
  bool utf8_valid;
} TokenizerText;

typedef struct {
  unsigned char *data;
  size_t len;
  size_t cap;
  unsigned char local[8];
} TokenizerState;

typedef struct {
  TokenizerSyntax *current_syntax;
  TokenizerPattern *subsyntax_info;
  int current_pattern_idx;
  int current_level;
} TokenizerCursor;

typedef struct {
  lua_Integer *values;
  int count;
  int cap;
  lua_Integer local[8];
} TokenizerFindResults;

typedef struct {
  TokenizerType type;
  lua_Integer start;
  lua_Integer end;
  bool is_space;
} TokenizerTokenSpan;

typedef struct {
  lua_State *L;
  Arena *arena;
} TokenizerScratch;

typedef struct {
  TokenizerScratch *scratch;
  TokenizerTokenSpan local[16];
  TokenizerTokenSpan *items;
  size_t count;
  size_t cap;
} TokenizerTokenBuffer;

/* Only unfinished lines own an index between calls. Token prefixes stay in
 * the public result table; the last span is all we need to continue merging. */
typedef struct {
  TokenizerText text;
  lua_Integer next;
  lua_Integer last_start;
  lua_Integer last_end;
  size_t complete_count;
  size_t result_count;
} TokenizerResume;

static bool tokenizer_text_is_space(const char *text, size_t len);
static TokenizerType tokenizer_symbol_or_type(
  const TokenizerSyntax *syntax,
  TokenizerType default_type,
  const char *text,
  size_t len
);
static TokenizerType tokenizer_pattern_type(const TokenizerPattern *pattern, int idx);

static TokenizerString tokenizer_string_dup(const char *data, size_t len) {
  TokenizerString out = {NULL, 0};
  out.data = (char *) malloc(len + 1);
  if (!out.data) return out;
  if (len > 0) memcpy(out.data, data, len);
  out.data[len] = '\0';
  out.len = len;
  return out;
}

static TokenizerString tokenizer_string_dup_lua(lua_State *L, int idx) {
  size_t len = 0;
  const char *data = lua_tolstring(L, idx, &len);
  if (!data) {
    TokenizerString out = {NULL, 0};
    return out;
  }
  return tokenizer_string_dup(data, len);
}

static TokenizerString tokenizer_string_dup_anchored(const char *data, size_t len) {
  TokenizerString out = {NULL, 0};
  out.data = (char *) malloc(len + 2);
  if (!out.data) return out;
  out.data[0] = '^';
  if (len > 0) memcpy(out.data + 1, data, len);
  out.data[len + 1] = '\0';
  out.len = len + 1;
  return out;
}

static void tokenizer_string_free(TokenizerString *self) {
  free(self->data);
  self->data = NULL;
  self->len = 0;
}

static int tokenizer_string_compare(
  const char *left,
  size_t left_len,
  const char *right,
  size_t right_len
) {
  size_t common = left_len < right_len ? left_len : right_len;
  int cmp = common > 0 ? memcmp(left, right, common) : 0;
  if (cmp != 0) return cmp;
  if (left_len < right_len) return -1;
  if (left_len > right_len) return 1;
  return 0;
}

static void tokenizer_types_free(lua_State *L, TokenizerTypeList *self) {
  for (size_t i = 0; i < self->count; i++) {
    luaL_unref(L, LUA_REGISTRYINDEX, self->items[i].ref);
  }
  free(self->items);
  self->items = NULL;
  self->count = 0;
}

static void tokenizer_symbols_free(lua_State *L, TokenizerSymbolTable *self) {
  for (size_t i = 0; i < self->count; i++) {
    tokenizer_string_free(&self->items[i].key);
    luaL_unref(L, LUA_REGISTRYINDEX, self->items[i].value.ref);
  }
  free(self->items);
  self->items = NULL;
  self->count = 0;
}

static void tokenizer_pattern_free(lua_State *L, TokenizerPattern *self) {
  for (int i = 0; i < 2; i++) {
    Lutf8_free_pattern(self->compiled[i]);
    self->compiled[i] = NULL;
    tokenizer_string_free(&self->code[i]);
    tokenizer_string_free(&self->anchored_code[i]);
    tokenizer_string_free(&self->fast_literal[i]);
    if (self->regex_ready[i]) {
      regex_pattern_uninit(&self->regex[i]);
      self->regex_ready[i] = false;
    }
  }
  tokenizer_string_free(&self->escape);
  tokenizer_string_free(&self->display_pattern);
  tokenizer_types_free(L, &self->types);
  self->subsyntax = NULL;
}

static void tokenizer_syntax_free(lua_State *L, TokenizerSyntax *self) {
  tokenizer_string_free(&self->name);
  for (size_t i = 0; i < self->pattern_count; i++) {
    tokenizer_pattern_free(L, &self->patterns[i]);
  }
  free(self->candidates);
  self->candidates = NULL;
  free(self->patterns);
  self->patterns = NULL;
  self->pattern_count = 0;
  tokenizer_symbols_free(L, &self->symbols);
  self->importing = false;
  self->imported = false;
}

static int tokenizer_syntax_gc(lua_State *L) {
  TokenizerSyntaxUserdata *ud =
    (TokenizerSyntaxUserdata *) luaL_checkudata(L, 1, API_TYPE_TOKENIZER_SYNTAX);
  tokenizer_syntax_free(L, &ud->syntax);
  return 0;
}

static int tokenizer_arena_gc(lua_State *L) {
  TokenizerArenaUserdata *ud =
    (TokenizerArenaUserdata *) luaL_checkudata(L, 1, API_TYPE_TOKENIZER_ARENA);
  if (ud->initialized) {
    arena_free(&ud->arena);
    ud->initialized = false;
  }
  return 0;
}

static int tokenizer_resume_gc(lua_State *L) {
  TokenizerResume *resume = luaL_checkudata(L, 1, API_TYPE_TOKENIZER_RESUME);
  free(resume->text.char_offsets);
  memset(&resume->text, 0, sizeof(resume->text));
  return 0;
}

static size_t utf8_char_size(unsigned char c) {
  if (c < 0x80) return 1;
  if ((c & 0xE0) == 0xC0) return 2;
  if ((c & 0xF0) == 0xE0) return 3;
  if ((c & 0xF8) == 0xF0) return 4;
  return 1;
}

static void tokenizer_text_uninit(TokenizerText *self) {
  self->char_offsets = NULL;
  self->text = NULL;
  self->byte_len = 0;
  self->char_len = 0;
  self->is_ascii = false;
}

static Arena *tokenizer_runtime_arena(lua_State *L);

/* Short ASCII lines need no heap storage or Lua registry lookups for
 * scratch space. Share one arena for UTF-8 offsets and longer token lists. */
static void *tokenizer_alloc(TokenizerScratch *scratch, size_t size) {
  if (!scratch->arena) scratch->arena = tokenizer_runtime_arena(scratch->L);
  return arena_alloc(scratch->arena, size);
}

static bool tokenizer_text_init(
  TokenizerText *self,
  TokenizerScratch *scratch,
  const char *text,
  size_t byte_len
) {
  self->text = text;
  self->byte_len = byte_len;
  self->char_offsets = NULL;
  self->char_len = 0;
  self->is_ascii = Lutf8_is_ascii(text, byte_len);
  self->utf8_valid = self->is_ascii || Lutf8_isvalid(text, byte_len);
  if (self->is_ascii) {
    self->char_len = byte_len;
    return true;
  }

  self->char_offsets = (size_t *) tokenizer_alloc(scratch, sizeof(size_t) * (byte_len + 2));
  if (!self->char_offsets) return false;
  size_t byte_pos = 1;
  while (byte_pos <= byte_len) {
    self->char_offsets[++self->char_len] = byte_pos;
    byte_pos += utf8_char_size((unsigned char) text[byte_pos - 1]);
  }
  self->char_offsets[self->char_len + 1] = byte_len + 1;
  return true;
}

static size_t tokenizer_text_byte_at(const TokenizerText *self, lua_Integer char_index) {
  if (char_index <= 1) return 1;
  if ((size_t) char_index > self->char_len) return self->byte_len + 1;
  if (self->is_ascii) return (size_t) char_index;
  return self->char_offsets[char_index];
}

/* Return the first character boundary at or after byte_pos. Most matches
 * span only ASCII even on UTF-8 lines. Check the equivalent character
 * offset from the search start before falling back to a binary search. */
static size_t tokenizer_text_char_from_boundary(
  const TokenizerText *self, size_t byte_pos, size_t start
) {
  if (byte_pos <= 1) return 1;
  if (byte_pos > self->byte_len) return self->char_len + 1;
  if (self->is_ascii) return byte_pos;

  size_t lo = 1, hi = self->char_len + 1;
  if (start >= 1 && start < hi && self->char_offsets[start] <= byte_pos) {
    lo = start;
    size_t guess = start + (byte_pos - self->char_offsets[start]);
    if (guess < hi) {
      if (self->char_offsets[guess] == byte_pos) return guess;
      hi = guess;
    }
  }
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (self->char_offsets[mid] < byte_pos) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

static void tokenizer_text_slice(
  const TokenizerText *self,
  lua_Integer start,
  lua_Integer finish,
  const char **text,
  size_t *len
  ) {
  if (start < 1) start = 1;
  if (finish < start || (size_t) start > self->char_len) {
    *text = self->text;
    *len = 0;
    return;
  }
  if ((size_t) finish > self->char_len) finish = (lua_Integer) self->char_len;
  size_t byte_start = self->is_ascii ? (size_t) start : self->char_offsets[start];
  size_t byte_end = self->is_ascii
    ? (size_t) finish
    : self->char_offsets[finish + 1] - 1;
  *text = self->text + byte_start - 1;
  *len = byte_end >= byte_start ? byte_end - byte_start + 1 : 0;
}

static size_t tokenizer_text_count_chars(const char *text, size_t byte_len) {
  size_t char_len = 0;
  size_t byte_pos = 0;
  while (byte_pos < byte_len) {
    char_len++;
    byte_pos += utf8_char_size((unsigned char) text[byte_pos]);
  }
  return char_len;
}

static void tokenizer_state_uninit(TokenizerState *self) {
  if (self->data != self->local) free(self->data);
  self->data = NULL;
  self->len = 0;
  self->cap = 0;
}

static void tokenizer_state_reserve(TokenizerState *self, size_t cap) {
  if (cap <= self->cap) return;
  unsigned char *data = realloc(self->data == self->local ? NULL : self->data, cap);
  if (!data) return;
  if (self->data == self->local) memcpy(data, self->local, self->len);
  self->data = data;
  self->cap = cap;
}

static void tokenizer_state_init_from_lua(
  lua_State *L,
  int idx,
  TokenizerState *self,
  bool default_zero
) {
  size_t len = 0;
  const char *state = NULL;
  self->data = self->local;
  self->len = 0;
  self->cap = sizeof(self->local);

  if (!lua_isnoneornil(L, idx) && !lua_isboolean(L, idx)) {
    state = luaL_checklstring(L, idx, &len);
  } else if (default_zero) {
    len = 1;
    state = "\0";
  }

  tokenizer_state_reserve(self, len > 0 ? len : 1);
  if (state && len > 0) memcpy(self->data, state, len);
  self->len = len;
}

static void tokenizer_state_push(lua_State *L, const TokenizerState *self) {
  lua_pushlstring(L, (const char *) self->data, self->len);
}

static void tokenizer_state_set_pattern_idx(
  TokenizerState *self,
  int current_level,
  int pattern_idx
) {
  size_t level = (size_t) current_level;
  if (level > self->len) {
    tokenizer_state_reserve(self, level);
    self->data[self->len++] = (unsigned char) pattern_idx;
  } else if (self->len == 1) {
    self->data[0] = (unsigned char) pattern_idx;
  } else {
    self->data[level - 1] = (unsigned char) pattern_idx;
  }
}

static void tokenizer_cursor_init(TokenizerCursor *self) {
  self->current_syntax = NULL;
  self->subsyntax_info = NULL;
  self->current_pattern_idx = 0;
  self->current_level = 1;
}

static void tokenizer_find_results_uninit(TokenizerFindResults *self) {
  if (self->values != self->local) free(self->values);
  self->values = NULL;
  self->count = 0;
  self->cap = 0;
}

static void tokenizer_find_results_reset(TokenizerFindResults *self) {
  self->count = 0;
}

static bool tokenizer_find_results_push(TokenizerFindResults *self, lua_Integer value) {
  if (self->cap == 0) {
    self->values = self->local;
    self->cap = 8;
  } else if (self->count == self->cap) {
    int next_cap = self->cap * 2;
    lua_Integer *values = realloc(self->values == self->local ? NULL : self->values,
                                  sizeof(*values) * next_cap);
    if (!values) return false;
    if (self->values == self->local) memcpy(values, self->local, self->count * sizeof(*values));
    self->values = values;
    self->cap = next_cap;
  }
  self->values[self->count++] = value;
  return true;
}

static bool tokenizer_find_results_push_int64(void *ctx, int64_t value) {
  return tokenizer_find_results_push((TokenizerFindResults *) ctx, (lua_Integer) value);
}

static bool tokenizer_find_results_push_size(void *ctx, size_t value) {
  return tokenizer_find_results_push((TokenizerFindResults *) ctx, (lua_Integer) value);
}

static bool tokenizer_token_buffer_reserve(TokenizerTokenBuffer *self, size_t cap) {
  if (cap <= self->cap) return true;
  TokenizerTokenSpan *items = tokenizer_alloc(self->scratch, sizeof(TokenizerTokenSpan) * cap);
  if (!items) return false;
  if (self->items && self->count > 0) {
    memcpy(items, self->items, sizeof(TokenizerTokenSpan) * self->count);
  }
  self->items = items;
  self->cap = cap;
  return true;
}

static bool tokenizer_token_buffer_append(
  TokenizerTokenBuffer *self,
  TokenizerType type,
  lua_Integer start,
  lua_Integer end,
  bool is_space
) {
  if (start > end) return true;
  if (self->count == self->cap) {
    size_t next_cap = self->cap * 2;
    if (!tokenizer_token_buffer_reserve(self, next_cap)) return false;
  }
  self->items[self->count].type = type;
  self->items[self->count].start = start;
  self->items[self->count].end = end;
  self->items[self->count].is_space = is_space;
  self->count++;
  return true;
}

static bool tokenizer_token_buffer_push_slice(
  TokenizerTokenBuffer *self,
  TokenizerType type,
  lua_Integer start,
  lua_Integer end,
  size_t segment_len,
  bool is_space
) {
  if (start > end) return true;
  if (!type.name) type = normal_type;
  if (segment_len == 0) return true;

  if (self->count > 0) {
    TokenizerTokenSpan *prev = &self->items[self->count - 1];
    if (
      prev->type.name == type.name ||
      (prev->type.name[0] == type.name[0] && strcmp(prev->type.name, type.name) == 0) ||
      (prev->is_space && strcmp(type.name, "incomplete") != 0)
    ) {
      prev->type = type;
      prev->end = end;
      prev->is_space = prev->is_space && is_space;
      return true;
    }
  }

  return tokenizer_token_buffer_append(self, type, start, end, is_space);
}

static bool tokenizer_token_buffer_push(
  TokenizerTokenBuffer *self,
  const TokenizerText *text,
  TokenizerType type,
  lua_Integer start,
  lua_Integer end
) {
  const char *segment = NULL;
  size_t segment_len = 0;
  tokenizer_text_slice(text, start, end, &segment, &segment_len);
  bool is_space = tokenizer_text_is_space(segment, segment_len) &&
    (!type.name || strcmp(type.name, "incomplete") != 0);
  return tokenizer_token_buffer_push_slice(self, type, start, end, segment_len, is_space);
}

static void tokenizer_token_buffer_push_tokens(
  TokenizerTokenBuffer *buffer,
  const TokenizerSyntax *syntax,
  const TokenizerPattern *pattern,
  const TokenizerText *text,
  const TokenizerFindResults *results
) {
  if (results->count < 2) return;
  lua_Integer current = results->values[0];
  for (int segment_idx = 2; segment_idx <= results->count; segment_idx++) {
    lua_Integer next = segment_idx < results->count
      ? results->values[segment_idx]
      : results->values[1] + 1;
    lua_Integer finish = next - 1;
    if (finish >= current) {
      const char *segment = NULL;
      size_t segment_len = 0;
      tokenizer_text_slice(text, current, finish, &segment, &segment_len);
      TokenizerType type = tokenizer_pattern_type(pattern, segment_idx - 1);
      type = tokenizer_symbol_or_type(syntax, type, segment, segment_len);
      tokenizer_token_buffer_push_slice(
        buffer,
        type,
        current,
        finish,
        segment_len,
        tokenizer_text_is_space(segment, segment_len)
      );
    }
    current = next;
  }
}

static int tokenizer_token_buffer_to_lua(
  lua_State *L,
  const TokenizerTokenBuffer *buffer,
  const TokenizerText *text,
  int existing,
  size_t prefix
) {
  if (existing) lua_pushvalue(L, existing);
  else lua_createtable(L, (int) (buffer->count * 2), 0);
  int table_idx = lua_gettop(L);
  size_t old_count = existing ? lua_rawlen(L, table_idx) : 0;
  for (size_t i = 0; i < buffer->count; i++) {
    const TokenizerTokenSpan *span = &buffer->items[i];
    const char *segment = NULL;
    size_t segment_len = 0;
    tokenizer_text_slice(text, span->start, span->end, &segment, &segment_len);
    if (span->type.ref > 0) lua_rawgeti(L, LUA_REGISTRYINDEX, span->type.ref);
    else lua_pushstring(L, span->type.name);
    lua_rawseti(L, table_idx, (int) (prefix + i * 2) + 1);
    if (segment_len == text->byte_len) lua_pushvalue(L, 2);
    else lua_pushlstring(L, segment, segment_len);
    lua_rawseti(L, table_idx, (int) (prefix + i * 2) + 2);
  }
  for (size_t i = prefix + buffer->count * 2 + 1; i <= old_count; i++) {
    lua_pushnil(L);
    lua_rawseti(L, table_idx, (int) i);
  }
  return table_idx;
}

static void tokenizer_token_buffer_init_from_resume(
  lua_State *L,
  TokenizerTokenBuffer *buffer,
  const TokenizerText *text,
  int res_idx
) {
  res_idx = lua_absindex(L, res_idx);
  size_t count = lua_rawlen(L, res_idx);
  while (count >= 2) {
    lua_rawgeti(L, res_idx, count - 1);
    bool incomplete = lua_isstring(L, -1) && strcmp(lua_tostring(L, -1), "incomplete") == 0;
    lua_pop(L, 1);
    if (!incomplete) break;
    count -= 2;
  }

  lua_Integer cursor = 1;
  for (size_t idx = 1; idx + 1 <= count; idx += 2) {
    lua_rawgeti(L, res_idx, (int) idx);
    TokenizerType type = { lua_tostring(L, -1), LUA_NOREF };
    lua_pop(L, 1);
    lua_rawgeti(L, res_idx, (int) idx + 1);
    size_t segment_len = 0;
    const char *segment = lua_tolstring(L, -1, &segment_len);
    size_t char_len = text->is_ascii ? segment_len : tokenizer_text_count_chars(segment, segment_len);
    lua_pop(L, 1);
    tokenizer_token_buffer_append(
      buffer,
      type,
      cursor,
      cursor + (lua_Integer) char_len - 1,
      tokenizer_text_is_space(segment, segment_len)
    );
    cursor += (lua_Integer) char_len;
  }
}

static void tokenizer_push_syntax_map(lua_State *L) {
  lua_pushlightuserdata(L, (void *) &tokenizer_syntax_map_key);
  lua_rawget(L, LUA_REGISTRYINDEX);
  if (lua_istable(L, -1)) return;
  lua_pop(L, 1);
  lua_newtable(L);
  lua_newtable(L);
  lua_pushliteral(L, "v");
  lua_setfield(L, -2, "__mode");
  lua_setmetatable(L, -2);
  lua_pushlightuserdata(L, (void *) &tokenizer_syntax_map_key);
  lua_pushvalue(L, -2);
  lua_rawset(L, LUA_REGISTRYINDEX);
}

static void tokenizer_syntax_map_set(lua_State *L, TokenizerSyntax *syntax, int syntax_idx) {
  syntax_idx = lua_absindex(L, syntax_idx);
  tokenizer_push_syntax_map(L);
  lua_pushlightuserdata(L, syntax);
  lua_pushvalue(L, syntax_idx);
  lua_rawset(L, -3);
  lua_pop(L, 1);
}

static bool tokenizer_push_lua_syntax(lua_State *L, TokenizerSyntax *syntax) {
  tokenizer_push_syntax_map(L);
  lua_pushlightuserdata(L, syntax);
  lua_rawget(L, -2);
  lua_remove(L, -2);
  return !lua_isnil(L, -1);
}

static void tokenizer_push_syntax_get(lua_State *L) {
  lua_pushlightuserdata(L, (void *) &tokenizer_syntax_get_key);
  lua_rawget(L, LUA_REGISTRYINDEX);
  if (lua_isfunction(L, -1)) return;
  lua_pop(L, 1);
  lua_getglobal(L, "require");
  lua_pushliteral(L, "core.syntax");
  lua_call(L, 1, 1);
  lua_getfield(L, -1, "get");
  lua_remove(L, -2);
  lua_pushlightuserdata(L, (void *) &tokenizer_syntax_get_key);
  lua_pushvalue(L, -2);
  lua_rawset(L, LUA_REGISTRYINDEX);
}

static int tokenizer_call_log(lua_State *L, const char *field, const char *message) {
  lua_getglobal(L, "core");
  lua_getfield(L, -1, field);
  lua_remove(L, -2);
  lua_pushstring(L, message);
  lua_call(L, 1, 0);
  return 0;
}

static double tokenizer_get_time(void) {
  return SDL_GetPerformanceCounter() / (double) SDL_GetPerformanceFrequency();
}

static double tokenizer_get_max_time(lua_State *L) {
  lua_getglobal(L, "core");
  lua_getfield(L, -1, "co_max_time");
  double value = lua_tonumber(L, -1) / 2.0;
  lua_pop(L, 2);
  return floor(10000.0 * value) / 10000.0;
}

static bool tokenizer_text_is_space(const char *text, size_t len) {
  if (len == 0) return true;
  for (size_t i = 0; i < len; i++) {
    if (!isspace((unsigned char) text[i])) return false;
  }
  return true;
}

static int tokenizer_symbol_compare_item(const void *left, const void *right) {
  const TokenizerSymbol *a = (const TokenizerSymbol *) left;
  const TokenizerSymbol *b = (const TokenizerSymbol *) right;
  return tokenizer_string_compare(a->key.data, a->key.len, b->key.data, b->key.len);
}

static const TokenizerType *tokenizer_lookup_symbol(
  const TokenizerSymbolTable *table,
  const char *text,
  size_t len
) {
  /* Most tokens cannot be keywords. Reject them before binary search. */
  if (!len || !(table->lengths[(unsigned char)*text] & (UINT64_C(1) << (len % 64))))
    return NULL;
  size_t lo = 0;
  size_t hi = table->count;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    int cmp = tokenizer_string_compare(
      table->items[mid].key.data,
      table->items[mid].key.len,
      text,
      len
    );
    if (cmp == 0) return &table->items[mid].value;
    if (cmp < 0) lo = mid + 1;
    else hi = mid;
  }
  return NULL;
}

static TokenizerType tokenizer_symbol_or_type(
  const TokenizerSyntax *syntax,
  TokenizerType default_type,
  const char *text,
  size_t len
) {
  const TokenizerType *symbol = tokenizer_lookup_symbol(&syntax->symbols, text, len);
  return symbol ? *symbol : default_type;
}

static TokenizerType tokenizer_pattern_type(const TokenizerPattern *pattern, int idx) {
  if ((size_t) idx == 0 || (size_t) idx > pattern->types.count) return normal_type;
  return pattern->types.items[idx - 1];
}

static void tokenizer_report_bad_pattern(
  lua_State *L,
  const TokenizerSyntax *syntax,
  TokenizerPattern *pattern,
  int pattern_idx,
  const char *log_field,
  const char *fmt,
  ...
) {
  if (pattern->reported_bad_pattern) return;
  pattern->reported_bad_pattern = true;

  char detail[512];
  va_list args;
  va_start(args, fmt);
  vsnprintf(detail, sizeof(detail), fmt, args);
  va_end(args);

  const char *pattern_text = pattern->display_pattern.data ? pattern->display_pattern.data : "<table>";
  const char *syntax_name = syntax->name.data ? syntax->name.data : "unnamed";

  char message[1024];
  snprintf(
    message,
    sizeof(message),
    "Malformed pattern #%d <%s> in %s language plugin.\n%s",
    pattern_idx,
    pattern_text,
    syntax_name,
    detail
  );
  tokenizer_call_log(L, log_field, message);
}

static TokenizerSyntax *tokenizer_get_syntax_cache(lua_State *L, int syntax_idx);

static TokenizerType tokenizer_import_type(lua_State *L) {
  const char *name = lua_tostring(L, -1);
  if (!name) return normal_type;
  lua_pushvalue(L, -1);
  return (TokenizerType) { name, luaL_ref(L, LUA_REGISTRYINDEX) };
}

static void tokenizer_import_types(lua_State *L, int pattern_idx, TokenizerPattern *pattern) {
  pattern_idx = lua_absindex(L, pattern_idx);
  lua_getfield(L, pattern_idx, "type");
  if (lua_istable(L, -1)) {
    size_t count = lua_rawlen(L, -1);
    pattern->types.items = calloc(count, sizeof(TokenizerType));
    pattern->types.count = count;
    for (size_t i = 0; i < count; i++) {
      lua_rawgeti(L, -1, (int) i + 1);
      pattern->types.items[i] = tokenizer_import_type(L);
      lua_pop(L, 1);
    }
  } else if (lua_isstring(L, -1)) {
    pattern->types.items = calloc(1, sizeof(TokenizerType));
    pattern->types.count = 1;
    pattern->types.items[0] = tokenizer_import_type(L);
  }
  lua_pop(L, 1);
}

/* Text offsets and token spans live for exactly one call. Both can share
 * the same chunked arena. Standalone native callers use the registry. */
static Arena *tokenizer_runtime_arena(lua_State *L) {
  lua_getfield(L, LUA_REGISTRYINDEX, "_LOADED");
  lua_getfield(L, -1, "core.tokenizer");
  bool module = lua_istable(L, -1);
  if (module) lua_getfield(L, -1, TOKENIZER_ARENA_FIELD);
  else lua_rawgetp(L, LUA_REGISTRYINDEX, &tokenizer_arena_key);
  TokenizerArenaUserdata *ud = luaL_testudata(L, -1, API_TYPE_TOKENIZER_ARENA);
  if (!ud) {
    lua_pop(L, 1);
    ud = lua_newuserdata(L, sizeof(*ud));
    ud->initialized = arena_init(&ud->arena, 4096);
    if (!ud->initialized) luaL_error(L, "failed to initialize tokenizer arena");
    luaL_setmetatable(L, API_TYPE_TOKENIZER_ARENA);
    lua_pushvalue(L, -1);
    if (module) lua_setfield(L, -3, TOKENIZER_ARENA_FIELD);
    else lua_rawsetp(L, LUA_REGISTRYINDEX, &tokenizer_arena_key);
  }
  lua_pop(L, 3);
  arena_reset(&ud->arena);
  return &ud->arena;
}

static void tokenizer_import_symbols(lua_State *L, int syntax_idx, TokenizerSyntax *syntax) {
  syntax_idx = lua_absindex(L, syntax_idx);
  lua_getfield(L, syntax_idx, "symbols");
  if (!lua_istable(L, -1)) {
    lua_pop(L, 1);
    return;
  }

  lua_pushnil(L);
  while (lua_next(L, -2) != 0) {
    if (lua_isstring(L, -2) && lua_isstring(L, -1)) {
      size_t next_count = syntax->symbols.count + 1;
      TokenizerSymbol *items = (TokenizerSymbol *) realloc(
        syntax->symbols.items,
        sizeof(TokenizerSymbol) * next_count
      );
      if (items) {
        syntax->symbols.items = items;
        TokenizerSymbol *symbol = &syntax->symbols.items[syntax->symbols.count];
        memset(symbol, 0, sizeof(*symbol));
        symbol->key = tokenizer_string_dup_lua(L, -2);
        if (symbol->key.len)
          syntax->symbols.lengths[(unsigned char)*symbol->key.data] |= UINT64_C(1) << (symbol->key.len % 64);
        symbol->value = tokenizer_import_type(L);
        syntax->symbols.count = next_count;
      }
    }
    lua_pop(L, 1);
  }
  lua_pop(L, 1);

  if (syntax->symbols.count > 1) {
    qsort(
      syntax->symbols.items,
      syntax->symbols.count,
      sizeof(TokenizerSymbol),
      tokenizer_symbol_compare_item
    );
  }
}

static bool tokenizer_starter_has(const TokenizerStarterSet *set, unsigned char ch);
static void tokenizer_byte_set_add(unsigned char bytes[32], unsigned char ch);
static void tokenizer_byte_set_add_range(
  unsigned char bytes[32],
  unsigned char first,
  unsigned char last
);

static bool tokenizer_pattern_part_has_known_starter(
  const TokenizerPattern *pattern,
  int part
) {
  if (pattern->disabled) return false;
  if (pattern->whole_line[part]) return true;
  return !pattern->starters[part].unknown &&
    (pattern->starters[part].any || pattern->starters[part].maybe_non_ascii);
}

static bool tokenizer_byte_set_has(const unsigned char bytes[32], unsigned char ch) {
  return (bytes[ch / 8] & (unsigned char) (1u << (ch % 8))) != 0;
}

static bool tokenizer_pattern_can_start_at(
  const TokenizerPattern *pattern,
  int ch
) {
  if (pattern->disabled) return false;
  const TokenizerStarterSet *set = &pattern->starters[0];
  if (ch < 0) return set->unknown;
  if (ch >= 128) return set->unknown || set->maybe_non_ascii;
  if (set->unknown)
    return !pattern->regex_starters || tokenizer_byte_set_has(pattern->regex_starters, ch);
  return tokenizer_starter_has(set, ch);
}

static void tokenizer_syntax_finalize(TokenizerSyntax *syntax) {
  memset(syntax->starter_bytes, 0, sizeof(syntax->starter_bytes));
  syntax->has_unknown_starters = false;
  syntax->compiled_patterns = 0;
  syntax->fallback_patterns = 0;

  for (size_t i = 0; i < syntax->pattern_count; i++) {
    TokenizerPattern *pattern = &syntax->patterns[i];
    if (pattern->disabled) continue;
    if (tokenizer_pattern_part_has_known_starter(pattern, 0)) {
      syntax->compiled_patterns++;
      for (unsigned int ch = 0; ch < 256; ch++) {
        if (tokenizer_starter_has(&pattern->starters[0], (unsigned char) ch)) {
          tokenizer_byte_set_add(syntax->starter_bytes, (unsigned char) ch);
        }
      }
    } else {
      syntax->fallback_patterns++;
      syntax->has_unknown_starters = true;
    }
  }

  if (syntax->has_unknown_starters) {
    tokenizer_byte_set_add_range(syntax->starter_bytes, 0, 255);
  }

  /* Build compact candidate lists once. Keep first-line rules in every
   * list so their counters can exclude ordinary lines. */
  if (!syntax->pattern_count) return;
  unsigned *rules = malloc(130 * sizeof(*rules) * syntax->pattern_count);
  if (!rules) return;
  size_t count = 0;
  for (int c = 0; c < 130; c++) {
    syntax->offsets[c] = count;
    for (size_t n = 0; n < syntax->pattern_count; n++) {
      TokenizerPattern *p = &syntax->patterns[n];
      if (p->first_line || tokenizer_pattern_can_start_at(p, c == 129 ? -1 : c))
        rules[count++] = (unsigned)n;
    }
  }
  syntax->offsets[130] = count;
  if (count) {
    unsigned *compact = realloc(rules, sizeof(*rules) * count);
    syntax->candidates = compact ? compact : rules;
  } else {
    free(rules);
  }
}

static void tokenizer_starter_add(TokenizerStarterSet *set, unsigned char ch) {
  set->bytes[ch / 8] |= (unsigned char) (1u << (ch % 8));
  set->any = true;
}

static void tokenizer_starter_add_range(
  TokenizerStarterSet *set,
  unsigned char first,
  unsigned char last
) {
  for (unsigned int ch = first; ch <= last; ch++) {
    tokenizer_starter_add(set, (unsigned char) ch);
  }
}

static bool tokenizer_starter_has(const TokenizerStarterSet *set, unsigned char ch) {
  return (set->bytes[ch / 8] & (unsigned char) (1u << (ch % 8))) != 0;
}


static void tokenizer_byte_set_add(unsigned char bytes[32], unsigned char ch) {
  bytes[ch / 8] |= (unsigned char) (1u << (ch % 8));
}

static void tokenizer_byte_set_add_range(
  unsigned char bytes[32],
  unsigned char first,
  unsigned char last
) {
  for (unsigned int ch = first; ch <= last; ch++) {
    tokenizer_byte_set_add(bytes, (unsigned char) ch);
  }
}

static void tokenizer_starter_add_regex_class(TokenizerStarterSet *set, char ch) {
  switch (ch) {
    case 'd':
      tokenizer_starter_add_range(set, '0', '9');
      break;
    case 's':
      tokenizer_starter_add(set, ' ');
      tokenizer_starter_add(set, '\t');
      tokenizer_starter_add(set, '\r');
      tokenizer_starter_add(set, '\n');
      tokenizer_starter_add(set, '\f');
      tokenizer_starter_add(set, '\v');
      break;
    case 'w':
      tokenizer_starter_add_range(set, 'A', 'Z');
      tokenizer_starter_add_range(set, 'a', 'z');
      tokenizer_starter_add_range(set, '0', '9');
      tokenizer_starter_add(set, '_');
      set->maybe_non_ascii = true;
      break;
    default:
      set->unknown = true;
      break;
  }
}

static bool tokenizer_regex_atom_starter(
  const char *code,
  size_t code_len,
  size_t *idx,
  TokenizerStarterSet *set
) {
  if (*idx >= code_len) return false;

  unsigned char ch = (unsigned char) code[*idx];
  if (ch == '\\') {
    if (*idx + 1 >= code_len) {
      set->unknown = true;
      return false;
    }
    char esc = code[*idx + 1];
    if (strchr("dsw", esc)) {
      tokenizer_starter_add_regex_class(set, esc);
    } else if (esc == 'p' || esc == 'P') {
      set->maybe_non_ascii = true;
      set->unknown = true;
    } else {
      tokenizer_starter_add(set, (unsigned char) esc);
    }
    *idx += 2;
    return true;
  }

  if (ch == '[') {
    (*idx)++;
    if (*idx < code_len && code[*idx] == '^') {
      set->unknown = true;
      return false;
    }
    while (*idx < code_len && code[*idx] != ']') {
      if (code[*idx] == '\\' && *idx + 1 < code_len) {
        char esc = code[*idx + 1];
        if (strchr("dsw", esc)) tokenizer_starter_add_regex_class(set, esc);
        else if (esc == 'p' || esc == 'P') {
          set->maybe_non_ascii = true;
          set->unknown = true;
          return false;
        } else {
          tokenizer_starter_add(set, (unsigned char) esc);
        }
        *idx += 2;
      } else if (*idx + 2 < code_len && code[*idx + 1] == '-' && code[*idx + 2] != ']') {
        unsigned char first = (unsigned char) code[*idx];
        unsigned char last = (unsigned char) code[*idx + 2];
        if (first > last || first >= 128 || last >= 128) {
          set->unknown = true;
          return false;
        }
        tokenizer_starter_add_range(set, first, last);
        *idx += 3;
      } else {
        if ((unsigned char) code[*idx] >= 128) set->maybe_non_ascii = true;
        else tokenizer_starter_add(set, (unsigned char) code[*idx]);
        (*idx)++;
      }
    }
    if (*idx >= code_len) {
      set->unknown = true;
      return false;
    }
    (*idx)++;
    return true;
  }

  if (ch == '(') {
    if (*idx + 1 < code_len && code[*idx + 1] == ')') {
      *idx += 2;
      return tokenizer_regex_atom_starter(code, code_len, idx, set);
    }
    set->unknown = true;
    return false;
  }

  if (ch == '.' || ch == '^' || ch == '$' || ch == '|') {
    set->unknown = true;
    return false;
  }

  tokenizer_starter_add(set, ch);
  (*idx)++;
  return true;
}

static void tokenizer_compute_regex_starters(
  const char *code,
  size_t code_len,
  TokenizerStarterSet *set
) {
  memset(set, 0, sizeof(*set));
  size_t i = 0;
  while (i < code_len) {
    TokenizerStarterSet atom = {0};
    size_t atom_start = i;
    if (!tokenizer_regex_atom_starter(code, code_len, &i, &atom)) {
      /* Earlier atoms are optional, so their starters alone are insufficient. */
      set->unknown = true;
      return;
    }

    for (size_t n = 0; n < sizeof(set->bytes); n++) set->bytes[n] |= atom.bytes[n];
    set->any = set->any || atom.any;
    set->maybe_non_ascii = set->maybe_non_ascii || atom.maybe_non_ascii;
    if (atom.unknown) {
      set->unknown = true;
      return;
    }

    bool optional = false;
    if (i < code_len && (code[i] == '?' || code[i] == '*')) {
      optional = true;
      i++;
    } else if (
      i + 2 < code_len &&
      code[i] == '{' &&
      code[i + 1] == '0' &&
      (code[i + 2] == ',' || code[i + 2] == '}')
    ) {
      optional = true;
      while (i < code_len && code[i] != '}') i++;
      if (i < code_len) i++;
    }

    if (!optional) return;
    if (i == atom_start) {
      set->unknown = true;
      return;
    }
  }

  if (!set->any && !set->maybe_non_ascii) set->unknown = true;
}

static bool tokenizer_lua_pattern_literal(
  const char *code,
  size_t code_len,
  TokenizerString *out
) {
  char *data = (char *) malloc(code_len + 1);
  if (!data) return false;
  size_t len = 0;
  for (size_t i = 0; i < code_len; i++) {
    unsigned char ch = (unsigned char) code[i];
    if (ch == '%') {
      if (++i >= code_len || strchr("aAcCdDgGlLpPsStTuUwWxXzZbf0123456789", code[i])) {
        free(data);
        return false;
      }
      data[len++] = code[i];
    } else if (strchr("^$*+?.([%-", ch)) {
      free(data);
      return false;
    } else {
      data[len++] = (char) ch;
    }
  }
  data[len] = '\0';
  if (len == 0) {
    free(data);
    return false;
  }
  out->data = data;
  out->len = len;
  return true;
}

static void tokenizer_import_fast_info(TokenizerPattern *pattern, int part) {
  const TokenizerString *code = &pattern->code[part];
  pattern->fast_kind[part] = TOKENIZER_FAST_NONE;
  if (pattern->is_regex) {
    tokenizer_compute_regex_starters(code->data, code->len, &pattern->starters[part]);
    return;
  }

  TokenizerString literal = {0};
  if (tokenizer_lua_pattern_literal(code->data, code->len, &literal)) {
    pattern->fast_literal[part] = literal;
    pattern->fast_kind[part] = TOKENIZER_FAST_LITERAL;
  } else if (code->len > 2 && memcmp(code->data + code->len - 2, ".*", 2) == 0) {
    TokenizerString prefix = {0};
    if (tokenizer_lua_pattern_literal(code->data, code->len - 2, &prefix)) {
      pattern->fast_literal[part] = prefix;
      pattern->fast_kind[part] = TOKENIZER_FAST_LINE_COMMENT;
    }
  }

  TokenizerStarterSet *set = &pattern->starters[part];
  if (pattern->fast_literal[part].data) {
    unsigned char first = (unsigned char)pattern->fast_literal[part].data[0];
    if (first < 128) tokenizer_starter_add(set, first);
    else set->maybe_non_ascii = true;
    return;
  }

  utf8_pattern *program = Lutf8_compile_pattern(code->data, code->len);
  if (!program) {
    set->unknown = true;
    return;
  }
  pattern->compiled[part] = program;
  pattern->fast_kind[part] = TOKENIZER_FAST_COMPILED;
  /* Use the parsed atoms for both normal-run skipping and dispatch. A
   * non-ASCII first byte alone cannot determine Unicode class membership. */
  set->maybe_non_ascii = true;
  for (int c = 0; c < 128; c++) {
    if (Lutf8_can_start(program, (unsigned char)c)) tokenizer_starter_add(set, c);
  }
}

static void tokenizer_import_code_part(
  lua_State *L,
  TokenizerPattern *pattern,
  int part,
  const char *raw,
  size_t raw_len
) {
  bool whole_line = raw_len > 0 && raw[0] == '^';
  pattern->whole_line[part] = whole_line;

  const char *code = whole_line ? raw + 1 : raw;
  size_t code_len = whole_line ? raw_len - 1 : raw_len;
  pattern->code[part] = tokenizer_string_dup(code, code_len);
  pattern->anchored_code[part] = tokenizer_string_dup_anchored(code, code_len);
  tokenizer_import_fast_info(pattern, part);

  if (pattern->is_regex) {
    /* PCRE2 bypasses JIT when ANCHORED is passed at match time. Openers
     * always match at the cursor, while closers may also search ahead. */
    regex_pattern_result result = regex_pattern_init(code, code_len, part == 0);
    if (!result.err) {
      pattern->regex[part] = result.val;
      pattern->regex_ready[part] = true;
      /* PCRE2 can rule out bytes even for complex prefixes that our
       * conservative starter analysis leaves to the regex engine. */
      uint32_t matches_empty;
      if (part == 0 && pattern->starters[0].unknown &&
          pcre2_pattern_info(result.val.re, PCRE2_INFO_MATCHEMPTY, &matches_empty) == 0 &&
          !matches_empty) {
        pcre2_pattern_info(result.val.re, PCRE2_INFO_FIRSTBITMAP, &pattern->regex_starters);
      }
    } else {
      pattern->disabled = true;
    }
  }
}

static TokenizerSyntax *tokenizer_resolve_subsyntax(lua_State *L, int syntax_field_idx) {
  syntax_field_idx = lua_absindex(L, syntax_field_idx);
  if (lua_istable(L, syntax_field_idx)) {
    return tokenizer_get_syntax_cache(L, syntax_field_idx);
  }
  if (!lua_isstring(L, syntax_field_idx)) {
    return NULL;
  }

  tokenizer_push_syntax_get(L);
  lua_pushvalue(L, syntax_field_idx);
  lua_call(L, 1, 1);
  TokenizerSyntax *syntax = lua_istable(L, -1) ? tokenizer_get_syntax_cache(L, -1) : NULL;
  lua_pop(L, 1);
  return syntax;
}

static void tokenizer_import_pattern(lua_State *L, int pattern_idx, TokenizerPattern *pattern) {
  pattern_idx = lua_absindex(L, pattern_idx);

  lua_getfield(L, pattern_idx, "disabled");
  pattern->disabled = lua_toboolean(L, -1);
  lua_pop(L, 1);

  lua_getfield(L, pattern_idx, "first_line");
  pattern->first_line = lua_toboolean(L, -1);
  lua_pop(L, 1);

  lua_getfield(L, pattern_idx, "pattern");
  if (!lua_isnil(L, -1)) {
    pattern->is_regex = false;
  } else {
    lua_pop(L, 1);
    lua_getfield(L, pattern_idx, "regex");
    if (lua_isnil(L, -1)) {
      lua_pop(L, 1);
      pattern->disabled = true;
      return;
    }
    pattern->is_regex = true;
  }

  int target_idx = lua_gettop(L);
  pattern->has_pair = lua_istable(L, target_idx);
  pattern->display_pattern = pattern->has_pair
    ? tokenizer_string_dup("<table>", sizeof("<table>") - 1)
    : tokenizer_string_dup_lua(L, target_idx);

  int parts = pattern->has_pair ? 2 : 1;
  for (int part = 0; part < parts; part++) {
    if (pattern->has_pair) lua_rawgeti(L, target_idx, part + 1);
    else lua_pushvalue(L, target_idx);
    if (lua_isstring(L, -1)) {
      size_t raw_len = 0;
      const char *raw = lua_tolstring(L, -1, &raw_len);
      tokenizer_import_code_part(L, pattern, part, raw, raw_len);
    } else {
      pattern->disabled = true;
    }
    lua_pop(L, 1);
  }

  if (pattern->has_pair) {
    lua_rawgeti(L, target_idx, 3);
    if (lua_isstring(L, -1)) {
      pattern->escape = tokenizer_string_dup_lua(L, -1);
    }
    lua_pop(L, 1);
  }
  lua_pop(L, 1);

  tokenizer_import_types(L, pattern_idx, pattern);

  lua_getfield(L, pattern_idx, "syntax");
  if (!lua_isnil(L, -1)) {
    pattern->has_subsyntax = true;
    pattern->subsyntax = tokenizer_resolve_subsyntax(L, -1);
  }
  lua_pop(L, 1);
}

static TokenizerSyntax *tokenizer_get_syntax_cache(lua_State *L, int syntax_idx) {
  syntax_idx = lua_absindex(L, syntax_idx);

  lua_getfield(L, syntax_idx, TOKENIZER_SYNTAX_CACHE_FIELD);
  if (luaL_testudata(L, -1, API_TYPE_TOKENIZER_SYNTAX)) {
    TokenizerSyntaxUserdata *ud = (TokenizerSyntaxUserdata *) lua_touserdata(L, -1);
    lua_pop(L, 1);
    return &ud->syntax;
  }
  lua_pop(L, 1);

  TokenizerSyntaxUserdata *ud =
    (TokenizerSyntaxUserdata *) lua_newuserdata(L, sizeof(TokenizerSyntaxUserdata));
  memset(ud, 0, sizeof(*ud));
  luaL_setmetatable(L, API_TYPE_TOKENIZER_SYNTAX);
  lua_pushvalue(L, -1);
  lua_setfield(L, syntax_idx, TOKENIZER_SYNTAX_CACHE_FIELD);
  tokenizer_syntax_map_set(L, &ud->syntax, syntax_idx);

  TokenizerSyntax *syntax = &ud->syntax;
  syntax->importing = true;

  lua_getfield(L, syntax_idx, "name");
  if (lua_isstring(L, -1)) syntax->name = tokenizer_string_dup_lua(L, -1);
  lua_pop(L, 1);

  lua_getfield(L, syntax_idx, "patterns");
  if (lua_istable(L, -1)) {
    syntax->pattern_count = lua_rawlen(L, -1);
    syntax->patterns = (TokenizerPattern *) calloc(syntax->pattern_count, sizeof(TokenizerPattern));
    for (size_t i = 0; i < syntax->pattern_count; i++) {
      lua_rawgeti(L, -1, (int) i + 1);
      if (lua_istable(L, -1)) {
        tokenizer_import_pattern(L, -1, &syntax->patterns[i]);
      } else {
        syntax->patterns[i].disabled = true;
      }
      lua_pop(L, 1);
    }
  }
  lua_pop(L, 1);

  tokenizer_import_symbols(L, syntax_idx, syntax);
  tokenizer_syntax_finalize(syntax);

  syntax->importing = false;
  syntax->imported = true;
  lua_pop(L, 1);
  return syntax;
}

static void tokenizer_retrieve_syntax_state(
  TokenizerSyntax *incoming_syntax,
  const TokenizerState *state,
  TokenizerCursor *cursor
) {
  tokenizer_cursor_init(cursor);
  cursor->current_syntax = incoming_syntax;
  cursor->current_pattern_idx = state->len > 0 ? state->data[0] : 0;
  if (cursor->current_pattern_idx <= 0) return;
  if ((size_t) cursor->current_pattern_idx > cursor->current_syntax->pattern_count) {
    cursor->current_pattern_idx = 0;
    return;
  }

  for (size_t i = 0; i < state->len; i++) {
    int target = state->data[i];
    if (target == 0) break;
    if ((size_t) target > cursor->current_syntax->pattern_count) break;
    TokenizerPattern *pattern = &cursor->current_syntax->patterns[target - 1];
    if (pattern->subsyntax) {
      cursor->subsyntax_info = pattern;
      cursor->current_syntax = pattern->subsyntax;
      cursor->current_pattern_idx = 0;
      cursor->current_level = (int) i + 2;
    } else {
      cursor->current_pattern_idx = target;
      break;
    }
  }
}

static bool tokenizer_match_is_escaped(
  const TokenizerText *text,
  lua_Integer start,
  const TokenizerString *escape
) {
  if (!escape->data || escape->len == 0) return false;

  int count = 0;
  for (lua_Integer i = start - 1; i >= 1; i--) {
    const char *segment = NULL;
    size_t segment_len = 0;
    tokenizer_text_slice(text, i, i, &segment, &segment_len);
    if (segment_len != escape->len || memcmp(segment, escape->data, escape->len) != 0) break;
    count++;
  }
  return (count % 2) != 0;
}

static const char *tokenizer_memfind(
  const char *haystack,
  size_t haystack_len,
  const char *needle,
  size_t needle_len
) {
  if (needle_len == 0) return haystack;
  if (needle_len > haystack_len) return NULL;
  const char *end = haystack + haystack_len - needle_len;
  for (const char *p = haystack; p <= end; p++) {
    if (*p == *needle && memcmp(p, needle, needle_len) == 0) return p;
  }
  return NULL;
}

static bool tokenizer_fast_match_text(
  const TokenizerText *text,
  const TokenizerPattern *pattern,
  int part,
  lua_Integer next,
  bool anchored,
  TokenizerFindResults *out
) {
  TokenizerFastKind kind = pattern->fast_kind[part];
  if (kind == TOKENIZER_FAST_NONE) return false;

  size_t byte_pos = tokenizer_text_byte_at(text, next);
  if (byte_pos == 0 || byte_pos > text->byte_len + 1) return false;
  const char *start = text->text + byte_pos - 1;
  size_t remaining = byte_pos <= text->byte_len ? text->byte_len - byte_pos + 1 : 0;

  const TokenizerString *literal = &pattern->fast_literal[part];
  const char *match = NULL;
  if (anchored) {
    if (remaining >= literal->len && memcmp(start, literal->data, literal->len) == 0) {
      match = start;
    }
  } else {
    match = tokenizer_memfind(start, remaining, literal->data, literal->len);
  }
  if (!match) return false;

  size_t match_byte = (size_t) (match - text->text) + 1;
  lua_Integer match_char = tokenizer_text_char_from_boundary(text, match_byte, next);
  lua_Integer end_char;
  if (kind == TOKENIZER_FAST_LINE_COMMENT) {
    end_char = (lua_Integer) text->char_len;
  } else {
    end_char = tokenizer_text_char_from_boundary(text, match_byte + literal->len, match_char) - 1;
  }
  tokenizer_find_results_push(out, match_char);
  tokenizer_find_results_push(out, end_char);
  return true;
}

static lua_Integer tokenizer_next_possible_start(
  const TokenizerSyntax *syntax,
  const TokenizerText *text,
  lua_Integer char_pos
) {
  if (syntax->has_unknown_starters || !text->is_ascii) return char_pos;

  size_t byte_pos = tokenizer_text_byte_at(text, char_pos);
  if (byte_pos == 0 || byte_pos > text->byte_len) return char_pos;

  size_t idx = byte_pos - 1;
  while (idx < text->byte_len) {
    unsigned char ch = (unsigned char) text->text[idx];
    if (tokenizer_byte_set_has(syntax->starter_bytes, ch)) {
      return (lua_Integer) idx + 1;
    }
    idx++;
  }
  return (lua_Integer) text->char_len + 1;
}

static bool tokenizer_find_text(
  lua_State *L,
  const TokenizerText *text,
  TokenizerPattern *pattern,
  lua_Integer offset,
  bool at_start,
  bool close,
  TokenizerFindResults *out,
  TokenizerFindResults *scratch
) {
  if (pattern->disabled) return false;

  int part = close && pattern->has_pair ? 1 : 0;
  lua_Integer current_end = offset - 1;
  for (;;) {
    lua_Integer next = current_end + 1;
    if (pattern->whole_line[part] && next > 1) {
      tokenizer_find_results_reset(out);
      return false;
    }

    bool anchored = at_start || pattern->whole_line[part];
    tokenizer_find_results_reset(out);

    utf8_pattern *program = pattern->compiled[part];
    if (program && text->utf8_valid && Lutf8_prepare_pattern(program, text->is_ascii)) {
      if (!part && text->is_ascii && !pattern->escape.len)
        pattern->ascii_matcher = Lutf8_ascii_matcher(program, &pattern->captures);
      utf8_match m;
      if (!Lutf8_find_compiled(program, text->text, text->byte_len,
          tokenizer_text_byte_at(text, next), anchored, text->is_ascii, &m)) return false;
      tokenizer_find_results_push(out, tokenizer_text_char_from_boundary(text, m.first, next));
      tokenizer_find_results_push(out, tokenizer_text_char_from_boundary(text, m.last + 1, next) - 1);
      for (size_t i = 0; i < m.count; i++) {
        if (!m.captures[i].end) {
          size_t pos = tokenizer_text_char_from_boundary(text, m.captures[i].start, next);
          tokenizer_find_results_push(out, pos);
        }
      }
    } else if (pattern->fast_literal[part].data) {
      if (!tokenizer_fast_match_text(text, pattern, part, next, anchored, out)) return false;
    } else {
      pattern->fallback_match_calls++;
      tokenizer_find_results_reset(scratch);
      bool found;
      if (!pattern->is_regex) {
        const TokenizerString *code = anchored ? &pattern->anchored_code[part] : &pattern->code[part];
        found = Lutf8_find_byte_offsets(
          text->text, text->byte_len, code->data, code->len,
          tokenizer_text_byte_at(text, next), false,
          tokenizer_find_results_push_int64, scratch, NULL
        );
      } else {
        RegexOption options = anchored && part != 0 ? REGEX_OPTION_ANCHORED : 0;
        if (text->utf8_valid) options |= REGEX_OPTION_NO_UTF_CHECK;
        found = regex_pattern_find_noalloc(
          &pattern->regex[part],
          text->text, text->byte_len,
          (int64_t) tokenizer_text_byte_at(text, next), options,
          tokenizer_find_results_push_size, scratch, NULL
        );
      }
      if (!found || scratch->count < 2) {
        return false;
      }

      lua_Integer start_char = tokenizer_text_char_from_boundary(text, scratch->values[0], next);
      lua_Integer end_char = scratch->values[1] < scratch->values[0]
        ? start_char - 1
        : tokenizer_text_char_from_boundary(text, scratch->values[1] + 1, start_char) - 1;

      tokenizer_find_results_push(out, start_char);
      tokenizer_find_results_push(out, end_char);
      for (int i = 2; i < scratch->count; i++) {
        size_t pos = tokenizer_text_char_from_boundary(text, scratch->values[i], next);
        tokenizer_find_results_push(out, pos);
      }
    }

    if (out->count < 2) return false;
    if (anchored && out->values[0] != next) {
      tokenizer_find_results_reset(out);
      return false;
    }
    current_end = out->values[1];
    /* Escapes apply to opening delimiters too, matching the Lua tokenizer. */
    if (!tokenizer_match_is_escaped(text, out->values[0], &pattern->escape)) {
      return true;
    }
    if (at_start) {
      tokenizer_find_results_reset(out);
      return false;
    }
  }
}

static void tokenizer_push_subsyntax(
  TokenizerState *state,
  TokenizerCursor *cursor,
  TokenizerPattern *pattern,
  int pattern_idx
) {
  tokenizer_state_set_pattern_idx(state, cursor->current_level, pattern_idx);
  cursor->current_level++;
  cursor->subsyntax_info = pattern;
  cursor->current_syntax = pattern->subsyntax;
  cursor->current_pattern_idx = 0;
}

static void tokenizer_pop_subsyntax(
  TokenizerSyntax *incoming_syntax,
  TokenizerState *state,
  TokenizerCursor *cursor
) {
  cursor->current_level--;
  if ((size_t) cursor->current_level < state->len) {
    state->len = cursor->current_level;
  }
  tokenizer_state_set_pattern_idx(state, cursor->current_level, 0);
  tokenizer_retrieve_syntax_state(incoming_syntax, state, cursor);
}

static int f_tokenizer_extract_subsyntaxes(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  TokenizerSyntax *incoming_syntax = tokenizer_get_syntax_cache(L, 1);
  TokenizerState state;
  tokenizer_state_init_from_lua(L, 2, &state, false);

  lua_newtable(L);
  int out_idx = lua_gettop(L);
  int n = 0;

  do {
    TokenizerCursor cursor;
    tokenizer_retrieve_syntax_state(incoming_syntax, &state, &cursor);
    if (cursor.current_syntax && tokenizer_push_lua_syntax(L, cursor.current_syntax)) {
      lua_rawseti(L, out_idx, ++n);
    } else {
      lua_pop(L, 1);
    }

    if (state.len > 0) {
      memmove(state.data, state.data + 1, state.len - 1);
      state.len--;
    }
  } while (state.len > 0);

  tokenizer_state_uninit(&state);
  return 1;
}

static int f_tokenizer_get_syntax_stats(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  TokenizerSyntax *syntax = tokenizer_get_syntax_cache(L, 1);

  lua_newtable(L);
  lua_pushinteger(L, (lua_Integer) syntax->pattern_count);
  lua_setfield(L, -2, "patterns");
  lua_pushinteger(L, (lua_Integer) syntax->compiled_patterns);
  lua_setfield(L, -2, "compiled_patterns");
  lua_pushinteger(L, (lua_Integer) syntax->fallback_patterns);
  lua_setfield(L, -2, "fallback_patterns");
  lua_pushboolean(L, syntax->has_unknown_starters);
  lua_setfield(L, -2, "has_unknown_starters");
  lua_pushinteger(L, (lua_Integer) syntax->normal_run_skips);
  lua_setfield(L, -2, "normal_run_skips");

  /* Each successful rule ends one scan. Derive the skipped counts here
   * without touching excluded rules in the tokenizer's inner loop. */
  uint64_t reached = syntax->starts, skipped = 0;
  uint64_t fallback_match_calls = 0;
  lua_newtable(L);
  for (size_t i = 0; i < syntax->pattern_count; i++) {
    TokenizerPattern *pattern = &syntax->patterns[i];
    fallback_match_calls += pattern->fallback_match_calls;
    lua_newtable(L);
    lua_pushinteger(L, (lua_Integer) pattern->fast_kind[0]);
    lua_setfield(L, -2, "fast_kind");
    lua_pushinteger(L, (lua_Integer) pattern->fast_kind[1]);
    lua_setfield(L, -2, "close_fast_kind");
    lua_pushboolean(L, Lutf8_has_jit(pattern->compiled[0]) || Lutf8_has_jit(pattern->compiled[1]));
    lua_setfield(L, -2, "jit");
    lua_pushboolean(L, pattern->starters[0].unknown);
    lua_setfield(L, -2, "unknown_starter");
    lua_pushinteger(L, (lua_Integer) pattern->fallback_match_calls);
    lua_setfield(L, -2, "fallback_match_calls");
    skipped += reached - pattern->attempted;
    lua_pushinteger(L, (lua_Integer) (reached - pattern->attempted));
    reached -= pattern->accepted;
    lua_setfield(L, -2, "skipped_by_starter");
    if (pattern->display_pattern.data) {
      lua_pushlstring(L, pattern->display_pattern.data, pattern->display_pattern.len);
      lua_setfield(L, -2, "pattern");
    }
    if (pattern->code[0].data) {
      lua_pushlstring(L, pattern->code[0].data, pattern->code[0].len);
      lua_setfield(L, -2, "code");
    }
    if (pattern->code[1].data) {
      lua_pushlstring(L, pattern->code[1].data, pattern->code[1].len);
      lua_setfield(L, -2, "close_code");
    }
    lua_rawseti(L, -2, (int) i + 1);
  }
  lua_setfield(L, -2, "pattern_stats");
  lua_pushinteger(L, (lua_Integer) skipped);
  lua_setfield(L, -2, "skipped_by_starter");
  lua_pushinteger(L, (lua_Integer) fallback_match_calls);
  lua_setfield(L, -2, "fallback_match_calls");
  return 1;
}

/* Validate the private cache without trusting optional fields supplied by Lua.
 * Legacy resumes and changed inputs continue through the ordinary import path. */
static TokenizerResume *tokenizer_resume_get(
  lua_State *L, int resume_idx, const char *text, size_t len, int *cache_idx
) {
  if (!resume_idx) return NULL;
  lua_getfield(L, resume_idx, "_native");
  int idx = lua_gettop(L);
  TokenizerResume *cache = luaL_testudata(L, idx, API_TYPE_TOKENIZER_RESUME);
  if (!cache || cache->text.text != text || cache->text.byte_len != len) {
    lua_pop(L, 1);
    return NULL;
  }
  lua_getfield(L, resume_idx, "i");
  bool valid = lua_isnumber(L, -1) && lua_tointeger(L, -1) == cache->next;
  lua_pop(L, 1);
  lua_getuservalue(L, idx);
  int refs = lua_gettop(L);
  lua_getfield(L, resume_idx, "res");
  int res_idx = lua_gettop(L);
  lua_rawgeti(L, refs, 2);
  valid = valid && lua_rawequal(L, -1, res_idx) &&
    lua_rawlen(L, res_idx) == cache->result_count;
  lua_pop(L, 1);
  lua_getfield(L, resume_idx, "state");
  lua_rawgeti(L, refs, 3);
  valid = valid && lua_rawequal(L, -1, -2);
  lua_pop(L, 2);
  if (valid && cache->complete_count) {
    lua_rawgeti(L, res_idx, (int) cache->complete_count - 1);
    lua_rawgeti(L, refs, 4);
    valid = lua_rawequal(L, -1, -2);
    lua_pop(L, 2);
    lua_rawgeti(L, res_idx, (int) cache->complete_count);
    lua_rawgeti(L, refs, 5);
    valid = valid && lua_rawequal(L, -1, -2);
    lua_pop(L, 2);
  }
  lua_pop(L, 2); /* refs, res */
  if (!valid) {
    lua_pop(L, 1);
    return NULL;
  }
  *cache_idx = idx;
  return cache;
}

static void tokenizer_resume_save(
  lua_State *L, int resume_idx, int result_idx, int cache_idx,
  const TokenizerText *text, lua_Integer next,
  size_t complete_count, const TokenizerTokenSpan *last
) {
  if (!cache_idx) {
    TokenizerResume *cache = lua_newuserdata(L, sizeof(*cache));
    memset(cache, 0, sizeof(*cache));
    cache_idx = lua_gettop(L);
    luaL_setmetatable(L, API_TYPE_TOKENIZER_RESUME);
    cache->text = *text;
    cache->text.char_offsets = NULL;
    if (text->char_offsets) {
      size_t bytes = sizeof(size_t) * (text->char_len + 2);
      cache->text.char_offsets = malloc(bytes);
      if (!cache->text.char_offsets) luaL_error(L, "failed to save tokenizer text offsets");
      memcpy(cache->text.char_offsets, text->char_offsets, bytes);
    }
  }
  TokenizerResume *cache = lua_touserdata(L, cache_idx);
  cache->next = next;
  cache->complete_count = complete_count;
  cache->result_count = lua_rawlen(L, result_idx);
  cache->last_start = last ? last->start : 0;
  cache->last_end = last ? last->end : 0;
  lua_newtable(L);
  lua_pushvalue(L, 2); lua_rawseti(L, -2, 1); /* keep text alive */
  lua_pushvalue(L, result_idx); lua_rawseti(L, -2, 2);
  lua_getfield(L, resume_idx, "state"); lua_rawseti(L, -2, 3);
  if (complete_count) {
    lua_rawgeti(L, result_idx, (int) complete_count - 1); lua_rawseti(L, -2, 4);
    lua_rawgeti(L, result_idx, (int) complete_count); lua_rawseti(L, -2, 5);
  }
  lua_setuservalue(L, cache_idx);
  lua_pushvalue(L, cache_idx);
  lua_setfield(L, resume_idx, "_native");
  /* A newly allocated cache sits above the returned resume table. */
  if (cache_idx > resume_idx) lua_pop(L, 1);
}

static int f_tokenizer_tokenize(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  int resume_idx = 0;
  bool first_line = false;
  if (lua_istable(L, 4)) {
    lua_getfield(L, 4, "res");
    bool legacy_resume = lua_toboolean(L, -1);
    lua_pop(L, 1);
    if (legacy_resume) {
      resume_idx = 4;
    } else {
      lua_getfield(L, 4, "resume");
      if (lua_istable(L, -1)) resume_idx = lua_gettop(L);
      else lua_pop(L, 1);
    }
    if (resume_idx) {
      lua_getfield(L, resume_idx, "first_line");
      first_line = lua_toboolean(L, -1);
      lua_pop(L, 1);
    }
    lua_getfield(L, 4, "first_line");
    if (!lua_isnil(L, -1)) first_line = lua_toboolean(L, -1);
    lua_pop(L, 1);
  }
  TokenizerSyntax *incoming_syntax = tokenizer_get_syntax_cache(L, 1);

  size_t text_len_bytes = 0;
  const char *text_value = luaL_checklstring(L, 2, &text_len_bytes);
  int cache_idx = 0;
  TokenizerResume *cache = tokenizer_resume_get(
    L, resume_idx, text_value, text_len_bytes, &cache_idx
  );

  TokenizerScratch scratch = { .L = L };
  TokenizerText text;
  if (cache) {
    text = cache->text;
  } else if (!tokenizer_text_init(&text, &scratch, text_value, text_len_bytes)) {
    return luaL_error(L, "failed to allocate tokenizer text offsets");
  }

  TokenizerState state;
  tokenizer_state_init_from_lua(L, 3, &state, true);

  TokenizerTokenBuffer tokens;
  tokens.scratch = &scratch;
  tokens.items = tokens.local;
  tokens.count = 0;
  tokens.cap = sizeof(tokens.local) / sizeof(tokens.local[0]);

  if (incoming_syntax->pattern_count == 0) {
    tokenizer_token_buffer_append(
      &tokens,
      normal_type,
      1,
      (lua_Integer) text.char_len,
      tokenizer_text_is_space(text.text, text.byte_len)
    );
    tokenizer_token_buffer_to_lua(L, &tokens, &text, 0, 0);
    tokenizer_state_push(L, &state);
    tokenizer_state_uninit(&state);
    tokenizer_text_uninit(&text);
    return 2;
  }

  lua_Integer i = 1;
  int existing_result = 0;
  size_t prefix = 0;
  if (resume_idx) {
    lua_getfield(L, resume_idx, "res");
    int res_idx = lua_gettop(L);
    lua_getfield(L, resume_idx, "i");
    i = luaL_checkinteger(L, -1);
    lua_pop(L, 1);
    lua_getfield(L, resume_idx, "state");
    tokenizer_state_uninit(&state);
    tokenizer_state_init_from_lua(L, -1, &state, true);
    lua_pop(L, 1);
    if (cache) {
      existing_result = res_idx;
      if (cache->complete_count) {
        prefix = cache->complete_count - 2;
        lua_rawgeti(L, res_idx, (int) cache->complete_count - 1);
        TokenizerType type = { lua_tostring(L, -1), LUA_NOREF };
        lua_rawgeti(L, res_idx, (int) cache->complete_count);
        size_t len;
        const char *segment = lua_tolstring(L, -1, &len);
        tokenizer_token_buffer_append(&tokens, type, cache->last_start,
          cache->last_end, tokenizer_text_is_space(segment, len));
        lua_pop(L, 2);
      }
    } else {
      tokenizer_token_buffer_init_from_resume(L, &tokens, &text, res_idx);
    }
  }

  TokenizerCursor cursor;
  tokenizer_retrieve_syntax_state(incoming_syntax, &state, &cursor);

  TokenizerFindResults find_results = {0};
  TokenizerFindResults raw_find_results = {0};
  bool check_time = text.char_len > 200;
  double deadline = check_time ? tokenizer_get_time() + tokenizer_get_max_time(L) : 0;

  while ((size_t) i <= text.char_len) {
    if (check_time && tokenizer_get_time() > deadline) {
      size_t complete_count = prefix + tokens.count * 2;
      TokenizerTokenSpan last = {0};
      if (tokens.count) last = tokens.items[tokens.count - 1];
      tokenizer_token_buffer_push(&tokens, &text, incomplete_type, i, (lua_Integer) text.char_len);
      int result_idx = tokenizer_token_buffer_to_lua(L, &tokens, &text, existing_result, prefix);
      lua_pushliteral(L, "\0");
      lua_newtable(L);
      lua_pushvalue(L, -3);
      lua_setfield(L, -2, "res");
      lua_pushinteger(L, i);
      lua_setfield(L, -2, "i");
      tokenizer_state_push(L, &state);
      lua_setfield(L, -2, "state");
      lua_pushboolean(L, first_line);
      lua_setfield(L, -2, "first_line");
      tokenizer_resume_save(L, lua_gettop(L), result_idx, cache_idx,
        &text, i, complete_count, complete_count ? &last : NULL);
      tokenizer_find_results_uninit(&find_results);
      tokenizer_find_results_uninit(&raw_find_results);
      tokenizer_state_uninit(&state);
      tokenizer_text_uninit(&text);
      return 3;
    }

    if (cursor.current_pattern_idx > 0 &&
        (size_t) cursor.current_pattern_idx <= cursor.current_syntax->pattern_count) {
      TokenizerPattern *pattern = &cursor.current_syntax->patterns[cursor.current_pattern_idx - 1];
      bool found = tokenizer_find_text(
        L, &text, pattern, i, false, true, &find_results, &raw_find_results
      );
      TokenizerType token_type = tokenizer_pattern_type(pattern, 1);
      bool cont = true;

      if (cursor.subsyntax_info && !found) {
        TokenizerFindResults subsyntax_results = {0};
        bool sub_found = tokenizer_find_text(
          L,
          &text,
          cursor.subsyntax_info,
          i,
          false,
          true,
          &subsyntax_results,
          &raw_find_results
        );
        if (sub_found) {
          tokenizer_token_buffer_push(
            &tokens, &text, token_type, i, subsyntax_results.values[0] - 1
          );
          i = subsyntax_results.values[0];
          cont = false;
        }
        tokenizer_find_results_uninit(&subsyntax_results);
      }

      if (cont) {
        if (found) {
          if (find_results.values[0] > i) {
            tokenizer_token_buffer_push(
              &tokens, &text, token_type, i, find_results.values[0] - 1
            );
          }
          tokenizer_token_buffer_push_tokens(
            &tokens, cursor.current_syntax, pattern, &text, &find_results
          );
          cursor.current_pattern_idx = 0;
          tokenizer_state_set_pattern_idx(&state, cursor.current_level, 0);
          i = find_results.values[1] + 1;
        } else {
          tokenizer_token_buffer_push(
            &tokens, &text, token_type, i, (lua_Integer) text.char_len
          );
          break;
        }
      }
    }

    while (cursor.subsyntax_info) {
      bool found = tokenizer_find_text(
        L, &text, cursor.subsyntax_info, i, true, true, &find_results, &raw_find_results
      );
      if (!found) break;
      tokenizer_token_buffer_push_tokens(
        &tokens, cursor.current_syntax, cursor.subsyntax_info, &text, &find_results
      );
      tokenizer_pop_subsyntax(incoming_syntax, &state, &cursor);
      i = find_results.values[1] + 1;
    }

    bool matched = false;
    lua_Integer next_possible = cursor.subsyntax_info
      ? i
      : tokenizer_next_possible_start(cursor.current_syntax, &text, i);
    if (next_possible > i) {
      tokenizer_token_buffer_push(&tokens, &text, normal_type, i, next_possible - 1);
      cursor.current_syntax->normal_run_skips++;
      i = next_possible;
      if ((size_t) i > text.char_len) break;
    }

    size_t byte_pos = tokenizer_text_byte_at(&text, i);
    int ch = byte_pos <= text.byte_len ? (unsigned char) text.text[byte_pos - 1] : -1;
    TokenizerSyntax *syntax = cursor.current_syntax;
    unsigned key = ch < 0 ? 129 : ch >= 128 ? 128 : (unsigned)ch;
    size_t from = syntax->candidates ? syntax->offsets[key] : 0;
    size_t to = syntax->candidates ? syntax->offsets[key + 1] : syntax->pattern_count;
    syntax->starts++;
    for (size_t k = from; k < to; k++) {
      size_t n = syntax->candidates ? syntax->candidates[k] : k;
      TokenizerPattern *pattern = &syntax->patterns[n];
      if (pattern->first_line && !first_line) {
        pattern->attempted++;
        continue;
      }
      if (pattern->whole_line[0] && i > 1) continue;
      if ((!syntax->candidates || pattern->first_line) && !tokenizer_pattern_can_start_at(pattern, ch))
        continue;
      pattern->attempted++;
      /* Most attempts are anchored failures. Once a rule has been prepared,
       * call it directly when character indices coincide with byte offsets. */
      if (text.is_ascii && pattern->ascii_matcher) {
        utf8_capture captures[LUA_MAXCAPTURES];
        const char *end = pattern->ascii_matcher(
          text.text + (i - 1), text.text + text.byte_len, text.text, captures
        );
        if (!end) continue;
        tokenizer_find_results_reset(&find_results);
        tokenizer_find_results_push(&find_results, i);
        tokenizer_find_results_push(&find_results, end - text.text);
        for (size_t j = 0; j < pattern->captures; j++) {
          if (!captures[j].end) tokenizer_find_results_push(&find_results, captures[j].start);
        }
      } else if (!tokenizer_find_text(
        L, &text, pattern, i, true, false, &find_results, &raw_find_results
      )) continue;
      if (find_results.values[0] > find_results.values[1] && !pattern->has_subsyntax) {
        tokenizer_report_bad_pattern(
          L,
          cursor.current_syntax,
          pattern,
          (int) n + 1,
          "warn",
          "Pattern successfully matched, but nothing was captured."
        );
        continue;
      }

      int n_types = (int) pattern->types.count;
      if (find_results.count == 2 && n_types > 1) {
        tokenizer_report_bad_pattern(
          L,
          cursor.current_syntax,
          pattern,
          (int) n + 1,
          "warn",
          "Token type is a table, but a string was expected."
        );
      } else if (find_results.count - 1 > n_types) {
        tokenizer_report_bad_pattern(
          L,
          cursor.current_syntax,
          pattern,
          (int) n + 1,
          "error",
          "Not enough token types: got %d needed %d.",
          n_types,
          find_results.count - 1
        );
      } else if (find_results.count - 1 < n_types) {
        tokenizer_report_bad_pattern(
          L,
          cursor.current_syntax,
          pattern,
          (int) n + 1,
          "warn",
          "Too many token types: got %d needed %d.",
          n_types,
          find_results.count - 1
        );
      }

      tokenizer_token_buffer_push_tokens(
        &tokens, cursor.current_syntax, pattern, &text, &find_results
      );
      if (pattern->has_pair) {
        if (pattern->has_subsyntax && pattern->subsyntax) {
          tokenizer_push_subsyntax(&state, &cursor, pattern, (int) n + 1);
        } else {
          cursor.current_pattern_idx = (int) n + 1;
          tokenizer_state_set_pattern_idx(&state, cursor.current_level, (int) n + 1);
        }
      }
      i = find_results.values[1] + 1;
      pattern->accepted++;
      matched = true;
      break;
    }

    if (!matched) {
      tokenizer_token_buffer_push(&tokens, &text, normal_type, i, i);
      i++;
    }
  }

  tokenizer_token_buffer_to_lua(L, &tokens, &text, existing_result, prefix);
  if (cache) {
    free(cache->text.char_offsets);
    memset(&cache->text, 0, sizeof(cache->text));
    lua_newtable(L);
    lua_setuservalue(L, cache_idx);
  }
  tokenizer_state_push(L, &state);
  tokenizer_find_results_uninit(&find_results);
  tokenizer_find_results_uninit(&raw_find_results);
  tokenizer_state_uninit(&state);
  tokenizer_text_uninit(&text);
  return 2;
}

int luaopen_tokenizer(lua_State *L) {
  luaL_newmetatable(L, API_TYPE_TOKENIZER_SYNTAX);
  lua_pushcfunction(L, tokenizer_syntax_gc);
  lua_setfield(L, -2, "__gc");
  lua_pop(L, 1);

  luaL_newmetatable(L, API_TYPE_TOKENIZER_ARENA);
  lua_pushcfunction(L, tokenizer_arena_gc);
  lua_setfield(L, -2, "__gc");
  lua_pop(L, 1);

  luaL_newmetatable(L, API_TYPE_TOKENIZER_RESUME);
  lua_pushcfunction(L, tokenizer_resume_gc);
  lua_setfield(L, -2, "__gc");
  lua_pop(L, 1);

  static const luaL_Reg lib[] = {
    {"tokenize", f_tokenizer_tokenize},
    {"extract_subsyntaxes", f_tokenizer_extract_subsyntaxes},
    {"get_syntax_stats", f_tokenizer_get_syntax_stats},
    {NULL, NULL}
  };

  luaL_newlib(L, lib);
  return 1;
}
