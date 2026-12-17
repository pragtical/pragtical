#ifndef LUTF8_JIT_H
#define LUTF8_JIT_H

#include "lutf8_match.h"

typedef struct {
  unsigned char ascii[128];
  uint32_t *unicode;
  const char *start, *end;
  char op; /* 1, ?, *, +, -, f, b, $, ( for a position, [ and ] for captures, r for references */
  unsigned char capture;
  bool backtrack;
} utf8_atom;

#ifdef LUTF8_JIT
utf8_jit_fn Lutf8_jit_compile(const utf8_atom *atoms, size_t count);
utf8_jit_fn Lutf8_jit_general(const utf8_atom *atoms, size_t count);
void Lutf8_jit_free(utf8_jit_fn code);
#endif

/* Shared by the portable matcher and generated Unicode code. */
const char *Lutf8_consume(const char *s, const char *end, const utf8_atom *atom);
const char *Lutf8_greedy(const char *s, const char *end, const utf8_atom *atom);
const char *Lutf8_previous(const char *begin, const char *s);
const char *Lutf8_frontier(const char *s, const char *end, const char *text, const utf8_atom *atom);
const char *Lutf8_balance(const char *s, const char *end, const utf8_atom *atom);
const char *Lutf8_reference(const char *s, const char *end, const char *text, const utf8_capture *cap);

#endif
