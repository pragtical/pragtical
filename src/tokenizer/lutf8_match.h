#ifndef LUTF8_MATCH_H
#define LUTF8_MATCH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef bool (*utf8_pattern_offset_writer_t)(void* ctx, int64_t offset);

/* One-based byte offsets for the full match followed by position captures. */
bool Lutf8_find_byte_offsets(
  const char* s, size_t len,
  const char* pattern, size_t pattern_len, size_t byte_offset, bool plain,
  utf8_pattern_offset_writer_t writer, void* writer_ctx,
  const char** errmsg
);

#endif
