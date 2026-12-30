// Memory functions that C compilers call in freestanding programs. They are
// weak, so a program or its C library can replace them.
#include <stddef.h>
#include <stdint.h>

#define WEAK __attribute__((weak, used))

WEAK void *memcpy(void *restrict to, const void *restrict from, size_t count) {
    uint8_t *out = to;
    const uint8_t *in = from;
    while (count--) *out++ = *in++;
    return to;
}

WEAK void *memmove(void *to, const void *from, size_t count) {
    uint8_t *out = to;
    const uint8_t *in = from;
    if ((uintptr_t)out - (uintptr_t)in >= count) {
        while (count--) *out++ = *in++;
    } else {
        while (count--) out[count] = in[count];
    }
    return to;
}

WEAK void *memset(void *to, int value, size_t count) {
    uint8_t *out = to;
    while (count--) *out++ = (uint8_t)value;
    return to;
}

WEAK int memcmp(const void *left, const void *right, size_t count) {
    const uint8_t *a = left, *b = right;
    for (; count--; a++, b++) {
        if (*a != *b) return *a - *b;
    }
    return 0;
}

// Key for the hashes of maps, which a program can fill with a random number
// before it creates the first one.
__attribute__((weak)) uint64_t doom_rt_secret = 0x243F6A8885A308D3;
