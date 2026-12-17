#include "lutf8_jit.h"

#ifdef LUTF8_JIT
#include <sljitLir.h>
#include <string.h>

/* Generate a single anchored match. The caller handles the search for a
 * candidate and guarantees that the whole subject is ASCII. */
enum {
  CURSOR = SLJIT_R0, END_PTR = SLJIT_R1, TEXT = SLJIT_R2,
#if defined(SLJIT_CONFIG_X86_32) && SLJIT_CONFIG_X86_32
  /* R3 and higher are virtual on x86-32 and cannot address memory. */
  CAPTURES = SLJIT_S0, BYTE_VALUE = SLJIT_S1, MASK = SLJIT_S2
#else
  CAPTURES = SLJIT_R3, BYTE_VALUE = SLJIT_R4, MASK = SLJIT_R5
#endif
};

typedef struct {
  struct sljit_jump *first;
  struct sljit_jump *second;
} Branch;

static void set_target(Branch branch, struct sljit_label *target) {
  sljit_set_label(branch.first, target);
  sljit_set_label(branch.second, target);
}

/* Branch on membership or non-membership of BYTE_VALUE in the class. */
static struct sljit_jump *emit_test(
  struct sljit_compiler *c, const utf8_atom *atom, bool member
) {
  int first = 128, last = -1, count = 0;
  for (int i = 0; i < 128; i++) {
    if (atom->ascii[i]) {
      if (count == 0) first = i;
      count++;
      last = i;
    }
  }
  if (count == 1) {
    return sljit_emit_cmp(c, member ? SLJIT_EQUAL : SLJIT_NOT_EQUAL,
                          BYTE_VALUE, 0, SLJIT_IMM, first);
  }
  if (count && count == last - first + 1) {
    /* A single unsigned comparison checks both ends of the range. */
    sljit_emit_op2(c, SLJIT_SUB, BYTE_VALUE, 0, BYTE_VALUE, 0, SLJIT_IMM, first);
    return sljit_emit_cmp(c, member ? SLJIT_LESS_EQUAL : SLJIT_GREATER,
                          BYTE_VALUE, 0, SLJIT_IMM, last - first);
  }
  sljit_emit_op1(c, SLJIT_MOV, MASK, 0, SLJIT_IMM, (sljit_sw)atom->ascii);
  sljit_emit_op1(c, SLJIT_MOV_U8, MASK, 0, SLJIT_MEM2(MASK, BYTE_VALUE), 0);
  return sljit_emit_cmp(c, member ? SLJIT_NOT_EQUAL : SLJIT_EQUAL, MASK, 0, SLJIT_IMM, 0);
}

static Branch emit_consume(struct sljit_compiler *c, const utf8_atom *atom) {
  Branch skip;
  skip.first = sljit_emit_cmp(c, SLJIT_GREATER_EQUAL, CURSOR, 0, END_PTR, 0);
  sljit_emit_op1(c, SLJIT_MOV_U8, BYTE_VALUE, 0, SLJIT_MEM1(CURSOR), 0);
  skip.second = emit_test(c, atom, false);
  sljit_emit_op2(c, SLJIT_ADD, CURSOR, 0, CURSOR, 0, SLJIT_IMM, 1);
  return skip;
}

/* %f[set] treats the missing byte on either side of the subject as NUL. */
static Branch emit_frontier(struct sljit_compiler *c, const utf8_atom *atom) {
  Branch fail;
  sljit_emit_op1(c, SLJIT_MOV, BYTE_VALUE, 0, SLJIT_IMM, 0);
  struct sljit_jump *start = sljit_emit_cmp(c, SLJIT_EQUAL, CURSOR, 0, TEXT, 0);
  sljit_emit_op1(c, SLJIT_MOV_U8, BYTE_VALUE, 0, SLJIT_MEM1(CURSOR), -1);
  sljit_set_label(start, sljit_emit_label(c));
  fail.first = emit_test(c, atom, true);
  sljit_emit_op1(c, SLJIT_MOV, BYTE_VALUE, 0, SLJIT_IMM, 0);
  struct sljit_jump *end = sljit_emit_cmp(c, SLJIT_EQUAL, CURSOR, 0, END_PTR, 0);
  sljit_emit_op1(c, SLJIT_MOV_U8, BYTE_VALUE, 0, SLJIT_MEM1(CURSOR), 0);
  sljit_set_label(end, sljit_emit_label(c));
  fail.second = emit_test(c, atom, false);
  return fail;
}

/* SLJIT returns an executable address using the platform calling convention. */
typedef union {
  void *address;
  utf8_jit_fn function;
} JitCode;

static utf8_jit_fn finish_code(struct sljit_compiler *c) {
  JitCode code = { NULL };
  if (!sljit_get_compiler_error(c)) code.address = sljit_generate_code(c, 0, NULL);
  sljit_free_compiler(c);
  return code.function;
}

static struct sljit_label *emit_failure(struct sljit_compiler *c) {
  struct sljit_jump *start = sljit_emit_jump(c, SLJIT_JUMP);
  struct sljit_label *fail = sljit_emit_label(c);
  sljit_emit_return(c, SLJIT_MOV_P, SLJIT_IMM, 0);
  sljit_set_label(start, sljit_emit_label(c));
  return fail;
}

/* A literal run has a fixed byte representation even in UTF-8. Check the
 * remaining length once, then use the widest loads that fit the run. */
static size_t emit_literal(struct sljit_compiler *c, const utf8_atom *a,
                           int pos, int end, int tmp, struct sljit_label *fail) {
  size_t n = 0;
  while (a[n].op == '1' && !strchr(".%[", *a[n].start)) n++;
  if (!n) return 0;
  sljit_sw len = a[n - 1].end - a->start;
  sljit_emit_op2(c, SLJIT_SUB, tmp, 0, end, 0, pos, 0);
  sljit_set_label(sljit_emit_cmp(c, SLJIT_LESS, tmp, 0, SLJIT_IMM, len), fail);
  const int word_size = sizeof(sljit_sw);
  for (sljit_sw offset = 0; offset < len;) {
    sljit_sw left = len - offset;
    int width = left >= word_size ? word_size : left >= 4 ? 4 : left >= 2 ? 2 : 1;
    int op = width == word_size ? SLJIT_MOV : width == 4 ? SLJIT_MOV_U32 :
             width == 2 ? SLJIT_MOV_U16 : SLJIT_MOV_U8;
    sljit_uw value = 0;
    memcpy(&value, a->start + offset, width);
#if defined(SLJIT_BIG_ENDIAN) && SLJIT_BIG_ENDIAN
    value >>= (sizeof(value) - width) * 8;
#endif
    sljit_emit_mem(c, op | SLJIT_MEM_UNALIGNED, tmp, SLJIT_MEM1(pos), offset);
    sljit_set_label(sljit_emit_cmp(c, SLJIT_NOT_EQUAL, tmp, 0, SLJIT_IMM, (sljit_sw)value), fail);
    offset += width;
  }
  sljit_emit_op2(c, SLJIT_ADD, pos, 0, pos, 0, SLJIT_IMM, len);
  return n;
}

utf8_jit_fn Lutf8_jit_compile(const utf8_atom *atoms, size_t count) {
  sljit_s32 frame = 0;
  for (size_t i = 0; i < count; i++) {
    if (atoms[i].backtrack) frame += 2 * sizeof(sljit_sw);
  }
  struct sljit_compiler *c = sljit_create_compiler(NULL);
  if (!c) return NULL;
#if defined(SLJIT_CONFIG_X86_32) && SLJIT_CONFIG_X86_32
  sljit_emit_enter(c, 0, SLJIT_ARGS4(P, P_R, P_R, P_R, P), 3, 3, frame);
#else
  sljit_emit_enter(c, 0, SLJIT_ARGS4(P, P_R, P_R, P_R, P_R), 6, 0, frame);
#endif
  struct sljit_label *fail = emit_failure(c);
  for (size_t i = 0; i < count; i++) {
    const utf8_atom *a = &atoms[i];
    size_t run = emit_literal(c, a, CURSOR, END_PTR, BYTE_VALUE, fail);
    if (run) {
      i += run - 1;
      continue;
    }
    if (a->op == 'f') {
      set_target(emit_frontier(c, a), fail);
      continue;
    }
    if (a->op == '(') {
      sljit_emit_op2(c, SLJIT_SUB, BYTE_VALUE, 0, CURSOR, 0, TEXT, 0);
      sljit_emit_op2(c, SLJIT_ADD, BYTE_VALUE, 0, BYTE_VALUE, 0, SLJIT_IMM, 1);
      sljit_sw slot = (sljit_sw)(a->capture * sizeof(utf8_capture));
      sljit_emit_op1(c, SLJIT_MOV, SLJIT_MEM1(CAPTURES), slot, BYTE_VALUE, 0);
      sljit_emit_op1(c, SLJIT_MOV, SLJIT_MEM1(CAPTURES), slot + offsetof(utf8_capture, end), SLJIT_IMM, 0);
      continue;
    }
    if (a->op == '1' || a->op == '+')
      set_target(emit_consume(c, a), fail);
    if (a->op == '1') continue;
    /* Disjoint repetitions never have to give input back. For an
     * overlapping suffix, retry one ASCII byte earlier on each failure. */
    if (a->backtrack) {
      frame -= 2 * sizeof(sljit_sw);
      sljit_emit_op1(c, SLJIT_MOV, SLJIT_MEM1(SLJIT_SP), frame, CURSOR, 0);
    }
    struct sljit_label *loop = sljit_emit_label(c);
    Branch skip = emit_consume(c, a);
    if (a->op != '?') sljit_set_label(sljit_emit_jump(c, SLJIT_JUMP), loop);
    set_target(skip, sljit_emit_label(c));
    if (a->backtrack) {
      sljit_sw high = frame + sizeof(sljit_sw);
      struct sljit_jump *first = sljit_emit_jump(c, SLJIT_JUMP);
      struct sljit_label *retry = sljit_emit_label(c);
      sljit_emit_op1(c, SLJIT_MOV, CURSOR, 0, SLJIT_MEM1(SLJIT_SP), high);
      sljit_set_label(sljit_emit_cmp(c, SLJIT_EQUAL, CURSOR, 0, SLJIT_MEM1(SLJIT_SP), frame), fail);
      sljit_emit_op2(c, SLJIT_SUB, CURSOR, 0, CURSOR, 0, SLJIT_IMM, 1);
      sljit_set_label(first, sljit_emit_label(c));
      sljit_emit_op1(c, SLJIT_MOV, SLJIT_MEM1(SLJIT_SP), high, CURSOR, 0);
      fail = retry;
    }
  }
  sljit_emit_return(c, SLJIT_MOV_P, CURSOR, 0);
  return finish_code(c);
}

/* The general matcher keeps its four arguments in saved registers across
 * calls to UTF-8 primitives. The generated branches implement the pattern,
 * including the order in which greedy and minimal runs are retried. */
enum { POS = SLJIT_S0, LIMIT = SLJIT_S1, BEGIN_PTR = SLJIT_S2, GROUPS = SLJIT_S3 };

static void emit_step(struct sljit_compiler *c, const utf8_atom *a,
                      sljit_sw fn, struct sljit_label *fail) {
  sljit_emit_op1(c, SLJIT_MOV, SLJIT_R0, 0, POS, 0);
  sljit_emit_op1(c, SLJIT_MOV, SLJIT_R1, 0, LIMIT, 0);
  if (a->op == 'f' || a->op == 'r') {
    sljit_emit_op1(c, SLJIT_MOV, SLJIT_R2, 0, BEGIN_PTR, 0);
    if (a->op == 'r')
      sljit_emit_op2(c, SLJIT_ADD, SLJIT_R3, 0, GROUPS, 0,
                     SLJIT_IMM, a->capture * sizeof(utf8_capture));
    else
      sljit_emit_op1(c, SLJIT_MOV, SLJIT_R3, 0, SLJIT_IMM, (sljit_sw)a);
    sljit_emit_icall(c, SLJIT_CALL, SLJIT_ARGS4(P, P, P, P, P), SLJIT_IMM, fn);
  } else {
    sljit_emit_op1(c, SLJIT_MOV, SLJIT_R2, 0, SLJIT_IMM, (sljit_sw)a);
    sljit_emit_icall(c, SLJIT_CALL, SLJIT_ARGS3(P, P, P, P), SLJIT_IMM, fn);
  }
  if (fail)
    sljit_set_label(sljit_emit_cmp(c, SLJIT_EQUAL, SLJIT_R0, 0, SLJIT_IMM, 0), fail);
  sljit_emit_op1(c, SLJIT_MOV, POS, 0, SLJIT_R0, 0);
}

utf8_jit_fn Lutf8_jit_general(const utf8_atom *atoms, size_t count) {
  struct sljit_compiler *c = sljit_create_compiler(NULL);
  if (!c) return NULL;
  sljit_s32 frame = 0;
  for (size_t i = 0; i < count; i++)
    if (strchr("*+?-", atoms[i].op)) frame += 2 * sizeof(sljit_sw);
  sljit_emit_enter(c, 0, SLJIT_ARGS4(P, P, P, P, P), 4, 4, frame);
  struct sljit_label *fail = emit_failure(c);
  for (size_t i = 0; i < count; i++) {
    const utf8_atom *a = &atoms[i];
    size_t run = emit_literal(c, a, POS, LIMIT, SLJIT_R0, fail);
    if (run) {
      i += run - 1;
      continue;
    }
    if (a->op == '(' || a->op == '[' || a->op == ']') {
      sljit_sw slot = a->capture * sizeof(utf8_capture);
      if (a->op == ']') slot += offsetof(utf8_capture, end);
      sljit_emit_op2(c, SLJIT_SUB, SLJIT_R0, 0, POS, 0, BEGIN_PTR, 0);
      /* S3 may be virtual, so address the capture through a scratch register. */
      sljit_emit_op1(c, SLJIT_MOV, SLJIT_R1, 0, GROUPS, 0);
      sljit_emit_op2(c, SLJIT_ADD, SLJIT_MEM1(SLJIT_R1), slot, SLJIT_R0, 0, SLJIT_IMM, 1);
      if (a->op == '(')
        sljit_emit_op1(c, SLJIT_MOV, SLJIT_MEM1(SLJIT_R1), slot + offsetof(utf8_capture, end), SLJIT_IMM, 0);
    } else if (a->op == '$') {
      sljit_set_label(sljit_emit_cmp(c, SLJIT_NOT_EQUAL, POS, 0, LIMIT, 0), fail);
    } else if (a->op == 'b') {
      emit_step(c, a, SLJIT_FUNC_ADDR(Lutf8_balance), fail);
    } else if (a->op == 'f') {
      emit_step(c, a, SLJIT_FUNC_ADDR(Lutf8_frontier), fail);
    } else if (a->op == 'r') {
      emit_step(c, a, SLJIT_FUNC_ADDR(Lutf8_reference), fail);
    } else {
      if (a->op == '1' || a->op == '+')
        emit_step(c, a, SLJIT_FUNC_ADDR(Lutf8_consume), fail);
      if (a->op == '1') continue;

      /* Each run has a fixed pair of stack slots. A failed suffix
       * restores its last candidate and retries one codepoint away. */
      frame -= 2 * sizeof(sljit_sw);
      sljit_sw low = frame, high = frame + sizeof(sljit_sw);
      if (a->op != '-') {
        sljit_emit_op1(c, SLJIT_MOV, SLJIT_MEM1(SLJIT_SP), low, POS, 0);
        emit_step(c, a, SLJIT_FUNC_ADDR(Lutf8_greedy), NULL);
      }
      struct sljit_jump *first = sljit_emit_jump(c, SLJIT_JUMP);
      struct sljit_label *retry = sljit_emit_label(c);
      sljit_emit_op1(c, SLJIT_MOV, POS, 0, SLJIT_MEM1(SLJIT_SP), high);
      if (a->op == '-') {
        emit_step(c, a, SLJIT_FUNC_ADDR(Lutf8_consume), fail);
      } else {
        sljit_emit_op1(c, SLJIT_MOV, SLJIT_R0, 0, SLJIT_MEM1(SLJIT_SP), low);
        sljit_set_label(sljit_emit_cmp(c, SLJIT_EQUAL, POS, 0, SLJIT_R0, 0), fail);
        sljit_emit_op1(c, SLJIT_MOV, SLJIT_R1, 0, POS, 0);
        sljit_emit_icall(c, SLJIT_CALL, SLJIT_ARGS2(P, P, P), SLJIT_IMM, SLJIT_FUNC_ADDR(Lutf8_previous));
        sljit_emit_op1(c, SLJIT_MOV, POS, 0, SLJIT_R0, 0);
      }
      sljit_set_label(first, sljit_emit_label(c));
      sljit_emit_op1(c, SLJIT_MOV, SLJIT_MEM1(SLJIT_SP), high, POS, 0);
      fail = retry;
    }
  }
  sljit_emit_return(c, SLJIT_MOV_P, POS, 0);
  return finish_code(c);
}

void Lutf8_jit_free(utf8_jit_fn function) {
  JitCode code;
  code.function = function;
  sljit_free_code(code.address, NULL);
}
#endif
