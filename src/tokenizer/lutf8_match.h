#ifndef LUTF8_MATCH_H
#define LUTF8_MATCH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef bool (*utf8_pattern_offset_writer_t)(void* ctx, int64_t offset);

bool Lutf8_is_ascii(const char *s, size_t len);
bool Lutf8_isvalid(const char *s, size_t len);

#ifndef LUA_MAXCAPTURES
#define LUA_MAXCAPTURES 32
#endif

typedef struct {
  size_t start, end; /* One-based byte boundaries. end == 0 for (). */
} utf8_capture;

typedef const char *(*utf8_jit_fn)(const char *cursor, const char *end,
                                  const char *text, utf8_capture *captures);

typedef struct {
  size_t first, last, count;
  utf8_capture captures[LUA_MAXCAPTURES];
} utf8_match;

/* Keep the source alive until the pattern is freed. The caller strips ^.
 * A false prepare result requests the regular Lua matcher. */
typedef struct utf8_pattern utf8_pattern;
utf8_pattern *Lutf8_compile_pattern(const char *pattern, size_t len);
bool Lutf8_prepare_pattern(utf8_pattern *pattern, bool ascii);
void Lutf8_free_pattern(utf8_pattern *pattern);
bool Lutf8_can_start(const utf8_pattern *pattern, unsigned char c);
bool Lutf8_has_jit(const utf8_pattern *pattern);
/* Borrow the prepared anchored entry point for ASCII tokenizer rules. */
utf8_jit_fn Lutf8_ascii_matcher(const utf8_pattern *pattern, size_t *captures);
bool Lutf8_find_compiled(
  const utf8_pattern *pattern, const char *text, size_t len,
  size_t offset, bool anchored, bool ascii, utf8_match *match
);

/* One-based byte offsets for the full match followed by position captures. */
bool Lutf8_find_byte_offsets(
  const char* s, size_t len,
  const char* pattern, size_t pattern_len, size_t byte_offset, bool plain,
  utf8_pattern_offset_writer_t writer, void* writer_ctx,
  const char** errmsg
);

#endif
