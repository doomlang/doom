// Support code shared by every DOOM program compiled through C11.
//
// The first half works in freestanding builds, where programs supply
// doom_panic and doom_rt_bare.c replaces doom_rt.c. Hosted builds link doom_rt.c, which wraps the
// operating system behind status codes that match std/os.dm.
#ifndef DOOM_RT_H
#define DOOM_RT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// For names that several files of one program share.
// Declares a variable of C under another name.
#define DOOM_TEXT_OF(text) #text
#define DOOM_TEXT(text) DOOM_TEXT_OF(text)
#define DOOM_SYMBOL(name) __asm__(DOOM_TEXT(__USER_LABEL_PREFIX__) name)
#define DOOM_HIDDEN __attribute__((visibility("hidden")))

#if !defined(__GNUC__) && !defined(__clang__)
#error "DOOM needs GCC or Clang"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const uint8_t *ptr;
    uintptr_t len;
} doom_str;

typedef struct {
    void *ptr;
    uintptr_t len;
} doom_slice;

typedef struct {
    void *data;
    const void *const *table;
} doom_dyn;

typedef struct {
    void *code;
    void *env;
} doom_closure;

// Starts the heap block of a closure that owns its captures. The environment
// points just behind it.
typedef struct {
    _Alignas(16) void (*destroy)(void *block);
} doom_block;

#define DOOM_STR(text, length) ((doom_str){(const uint8_t *)(text), (length)})
#define DOOM_COLD __attribute__((noreturn, cold, noinline))
#define DOOM_LIKELY(test) __builtin_expect(!!(test), 1)
#define DOOM_UNLIKELY(test) __builtin_expect(!!(test), 0)

// Report a failure and stop. `place` is "file:line:column".
#if defined(DOOM_FREESTANDING)
void doom_panic(uint8_t *message, uintptr_t length, uint8_t *place);
DOOM_COLD static void doom_rt_panic(doom_str message, const char *place) {
    doom_panic((uint8_t *)message.ptr, message.len, (uint8_t *)place);
    for (;;) {}
}
#else
DOOM_COLD void doom_rt_panic(doom_str message, const char *place);
#endif

static inline uintptr_t doom_rt_length(const char *text) {
    uintptr_t count = 0;
    while (text[count]) count++;
    return count;
}

DOOM_COLD static void doom_rt_trap(const char *message, const char *place) {
    doom_rt_panic(DOOM_STR(message, doom_rt_length(message)), place);
}

DOOM_COLD __attribute__((unused)) static void doom_rt_unreachable(void) {
    doom_rt_trap("entered unreachable code", "compiler");
}

static inline char *doom_rt_digits(char *end, uintptr_t value) {
    do *--end = (char)('0' + value % 10); while (value /= 10);
    return end;
}

static inline char *doom_rt_before(char *end, const char *text) {
    uintptr_t count = doom_rt_length(text);
    while (count) *--end = text[--count];
    return end;
}

DOOM_COLD __attribute__((unused)) static void doom_rt_index_failed(uintptr_t index, uintptr_t length, const char *place) {
    char text[96];
    char *end = text + sizeof text - 1;
    *end = 0;
    end = doom_rt_before(doom_rt_digits(end, length), " is out of bounds for length ");
    doom_rt_trap(doom_rt_before(doom_rt_digits(end, index), "index "), place);
}

static inline uintptr_t doom_rt_index(uintptr_t index, uintptr_t length, const char *place) {
    if (DOOM_UNLIKELY(index >= length)) doom_rt_index_failed(index, length, place);
    return index;
}

static inline unsigned doom_rt_shift(uint64_t count, unsigned bits, const char *place) {
    if (DOOM_UNLIKELY(count >= bits)) doom_rt_trap("shift count out of range", place);
    return (unsigned)count;
}

static inline doom_slice doom_rt_slice_range(doom_slice value, uintptr_t start, uintptr_t end,
                                             uintptr_t size, const char *place) {
    if (DOOM_UNLIKELY(start > end || end > value.len)) doom_rt_trap("slice range out of bounds", place);
    return (doom_slice){(uint8_t *)value.ptr + start * size, end - start};
}

// String ranges must fall on UTF-8 boundaries.
static inline doom_str doom_rt_str_range(doom_str value, uintptr_t start, uintptr_t end, const char *place) {
    if (DOOM_UNLIKELY(start > end || end > value.len)) doom_rt_trap("string range out of bounds", place);
    if (DOOM_UNLIKELY((start < value.len && (value.ptr[start] & 0xC0) == 0x80)
                      || (end < value.len && (value.ptr[end] & 0xC0) == 0x80)))
        doom_rt_trap("string range splits a UTF-8 character", place);
    return (doom_str){value.ptr + start, end - start};
}

// Whether some bytes are equal. Most are few, and a call would take longer.
static inline bool doom_rt_same(const uint8_t *left, const uint8_t *right, uintptr_t count) {
    if (count > 16) return __builtin_memcmp(left, right, count) == 0;
    // The last part may overlap the first one.
    if (count >= 8) {
        uint64_t a, b, c, d;
        __builtin_memcpy(&a, left, 8);
        __builtin_memcpy(&b, right, 8);
        __builtin_memcpy(&c, left + count - 8, 8);
        __builtin_memcpy(&d, right + count - 8, 8);
        return !((a ^ b) | (c ^ d));
    }
    if (count >= 4) {
        uint32_t a, b, c, d;
        __builtin_memcpy(&a, left, 4);
        __builtin_memcpy(&b, right, 4);
        __builtin_memcpy(&c, left + count - 4, 4);
        __builtin_memcpy(&d, right + count - 4, 4);
        return !((a ^ b) | (c ^ d));
    }
    return count == 0 || (left[0] == right[0] && left[count / 2] == right[count / 2] && left[count - 1] == right[count - 1]);
}

static inline bool doom_rt_str_equal(doom_str left, doom_str right) {
    if (left.len != right.len) return false;
#if defined(__GNUC__)
    // C compilers have something better for texts that they know.
    if (!__builtin_constant_p(left.len) && !__builtin_constant_p(right.len)) return doom_rt_same(left.ptr, right.ptr, left.len);
#endif
    return left.len == 0 || __builtin_memcmp(left.ptr, right.ptr, left.len) == 0;
}

// Offset of the first occurrence of some bytes, or the length without one.
// Sixteen places are compared at once by their first and last wanted byte.
static inline uintptr_t doom_rt_find_bytes(const uint8_t *text, uintptr_t length, const uint8_t *wanted, uintptr_t count) {
    if (count == 0) return 0;
    if (count > length) return length;
    uintptr_t at = 0, end = length - count + 1;
#if defined(__GNUC__) && defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
    typedef uint8_t bytes16 __attribute__((vector_size(16)));
    typedef uint64_t words2 __attribute__((vector_size(16)));
    uint8_t head = wanted[0], tail = wanted[count - 1];
    bytes16 heads = (bytes16){0} + head, tails = (bytes16){0} + tail;
    for (; end - at >= 16; at += 16) {
        bytes16 left, right;
        __builtin_memcpy(&left, text + at, 16);
        __builtin_memcpy(&right, text + at + count - 1, 16);
        words2 same = (words2)((left == heads) & (right == tails));
        for (int half = 0; half < 2; half++) {
            for (uint64_t bits = same[half]; bits;) {
                unsigned index = (unsigned)__builtin_ctzll(bits) / 8;
                uintptr_t place = at + (uintptr_t)half * 8 + index;
                if (count <= 2 || !__builtin_memcmp(text + place + 1, wanted + 1, count - 2)) return place;
                bits &= ~((uint64_t)0xFF << (index * 8));
            }
        }
    }
#endif
    for (; at < end; at++) {
        if (text[at] == wanted[0] && !__builtin_memcmp(text + at, wanted, count)) return at;
    }
    return length;
}

static inline int32_t doom_rt_str_compare(doom_str left, doom_str right) {
    uintptr_t shared = left.len < right.len ? left.len : right.len;
    int order = shared ? __builtin_memcmp(left.ptr, right.ptr, shared) : 0;
    if (order != 0) return order < 0 ? -1 : 1;
    return left.len < right.len ? -1 : left.len > right.len;
}

#if defined(__SIZEOF_INT128__)
// Multiply and return whether the result overflows.
static inline bool doom_rt_mul_i128(__int128 left, __int128 right, __int128 *out) {
    unsigned __int128 a = left < 0 ? -(unsigned __int128)left : (unsigned __int128)left;
    unsigned __int128 b = right < 0 ? -(unsigned __int128)right : (unsigned __int128)right;
    bool negative = (left < 0) != (right < 0);
    unsigned __int128 size = a * b, limit = (unsigned __int128)1 << 127;
    *out = (__int128)(negative ? -size : size);
    return (a && size / a != b) || size > limit - !negative;
}
#endif

// Convert a float to an integer. The bounds are exact powers of two.
#define DOOM_FLOAT_TO_INT(type, value, low, high, place) \
    __extension__({                                      \
        double from_ = (value);                          \
        if (!(from_ > (low) && from_ < (high)))          \
            doom_rt_trap("float cast out of range", place); \
        (type) from_;                                    \
    })

// Memory. Freestanding programs that allocate supply these.
void *doom_rt_allocate(uintptr_t size, uintptr_t align);
void *doom_rt_reallocate(void *pointer, uintptr_t old_size, uintptr_t size, uintptr_t align);
void doom_rt_release(void *pointer, uintptr_t size, uintptr_t align);

static inline void doom_rt_destroy_closure(doom_closure closure) {
    if (!closure.env) return;
    doom_block *block = (doom_block *)closure.env - 1;
    block->destroy(block);
}

// Kernels, functions that run on graphics cards.

typedef struct {
    const char *message;
    const char *place;
} doom_kernel_failure;

typedef struct {
    // A program in OpenCL C.
    const char *source;
    // The number that a kernel leaves behind is an index of these.
    const doom_kernel_failure *failures;
    bool uses_double;
    // Changed by the runtime: whether it was built, the result, the time that
    // threads spent, and the picoseconds that one call took on a card.
    bool built;
    void *program;
    uint64_t spent;
    uint64_t rate;
} doom_kernel;

typedef struct {
    void *pointer;
    uintptr_t count;
    uintptr_t bytes;
    // 0 for a value, 1 for a shared slice, and 2 for one that changes.
    int kind;
} doom_kernel_argument;

typedef void (*doom_kernel_range)(void *env, uintptr_t from, uintptr_t to);

// Call a kernel for every index below `count`.
void doom_rt_dispatch(doom_kernel *kernel, uintptr_t count, const doom_kernel_argument *arguments, uint32_t length,
                      doom_kernel_range range, void *env, const char *place);

// Hosted support.

typedef struct {
    const char *name;
    void (*run)(void);
    // A part of the message of the panic that the test expects, or null.
    const char *panics;
    const char *place;
} doom_test;

int32_t doom_rt_run_tests(const doom_test *tests, uintptr_t count);
void doom_rt_start(int argc, char **argv);
int32_t doom_rt_finish(int32_t status);

#ifdef __cplusplus
}
#endif
#endif
