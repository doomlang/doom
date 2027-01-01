// What programs call when the compiler writes machine code itself. Programs
// that are translated to C get the same from doom_rt.h. No function takes more
// than four arguments or structs by value, because those go to other places on
// each system.
#include "doom_rt.h"

DOOM_COLD void doom_rtn_trap(const char *message, const char *place) {
    doom_rt_trap(message, place);
}

DOOM_COLD void doom_rtn_index(uintptr_t index, uintptr_t length, const char *place) {
    doom_rt_index_failed(index, length, place);
}

DOOM_COLD void doom_rtn_panic(const uint8_t *message, uintptr_t length, const char *place) {
    doom_rt_panic((doom_str){message, length}, place);
}

bool doom_rtn_text_equal(const uint8_t *left, uintptr_t left_length, const uint8_t *right, uintptr_t right_length) {
    return doom_rt_str_equal((doom_str){left, left_length}, (doom_str){right, right_length});
}

int32_t doom_rtn_text_compare(const uint8_t *left, uintptr_t left_length, const uint8_t *right, uintptr_t right_length) {
    return doom_rt_str_compare((doom_str){left, left_length}, (doom_str){right, right_length});
}

void doom_rtn_text_range(doom_str *value, uintptr_t start, uintptr_t end, const char *place) {
    *value = doom_rt_str_range(*value, start, end, place);
}

void doom_rtn_destroy_closure(doom_closure *closure) { doom_rt_destroy_closure(*closure); }

// Numbers with 128 bits. The operations match `WideOperation` in
// compiler/native.dm.

typedef __int128 wide;
typedef unsigned __int128 uwide;

// C compilers call a library for the division, which programs without a system
// may not have, and which our own linkers do not read.
static uwide divide(uwide left, uwide right, uwide *rest) {
    if (!(left >> 64) && !(right >> 64)) {
        *rest = (uint64_t)left % (uint64_t)right;
        return (uint64_t)left / (uint64_t)right;
    }
    uwide quotient = 0, part = 0;
    int first = 127;
    if (!(right >> 32)) {
        // Like on paper, with digits of 32 bits.
        for (int n = 96; n >= 0; n -= 32) {
            uint64_t step = (uint64_t)part << 32 | (uint32_t)(left >> n);
            quotient = quotient << 32 | step / (uint64_t)right;
            part = step % (uint64_t)right;
        }
        *rest = part;
        return quotient;
    }
    if (left >> 64) first = 127 - __builtin_clzll((uint64_t)(left >> 64));
    else first = 63 - __builtin_clzll((uint64_t)left | 1);
    for (int n = first; n >= 0; n--) {
        bool carry = part >> 127;
        part = part << 1 | (left >> n & 1);
        if (carry || part >= right) {
            part -= right;
            quotient |= (uwide)1 << n;
        }
    }
    *rest = part;
    return quotient;
}

static uwide size_of(uwide value, bool is_signed) { return is_signed && value >> 127 ? -value : value; }

static bool multiply(uwide left, uwide right, bool is_signed, uwide *out) {
    uwide a = size_of(left, is_signed), b = size_of(right, is_signed);
    bool is_negative = is_signed && (left ^ right) >> 127;
    uint64_t a_high = (uint64_t)(a >> 64), b_high = (uint64_t)(b >> 64);
    uwide cross = (uwide)a_high * (uint64_t)b + (uwide)b_high * (uint64_t)a;
    uwide low = (uwide)(uint64_t)a * (uint64_t)b, size = low + (cross << 64);
    *out = is_negative ? -size : size;
    if ((a_high && b_high) || cross >> 64 || size < low) return true;
    return is_signed && size > ((uwide)1 << 127) - !is_negative;
}

// Keeps 64 bits, and whether any other one was set, so that the conversion
// rounds only once.
static double to_double(uwide value) {
    uint64_t high = (uint64_t)(value >> 64);
    if (!high) return (double)(uint64_t)value;
    int shift = 64 - __builtin_clzll(high);
    uint64_t top = (uint64_t)(value >> shift) | ((value & (((uwide)1 << shift) - 1)) != 0);
    for (double scale = 1;; shift--, scale *= 2) if (!shift) return (double)top * scale;
}

static float to_float(uwide value) {
    uint64_t high = (uint64_t)(value >> 64);
    if (!high) return (float)(uint64_t)value;
    int shift = 64 - __builtin_clzll(high);
    uint64_t top = (uint64_t)(value >> shift) | ((value & (((uwide)1 << shift) - 1)) != 0);
    for (float scale = 1;; shift--, scale *= 2) if (!shift) return (float)top * scale;
}

// Returns 0, or 1 for an overflow, 2 for a division by zero, and 3 for a
// shift that is too long.
uint32_t doom_rtn_wide(uint32_t what, uwide *out, const uwide *left, const uwide *right) {
    uint32_t operation = what & 255;
    bool is_signed = what & 256;
    uwide a = *left, b = *right, rest;
    wide signed_a = (wide)a, signed_b = (wide)b;
    switch (operation) {
    case 0:
        if (is_signed) return __builtin_add_overflow(signed_a, signed_b, (wide *)out);
        return __builtin_add_overflow(a, b, out);
    case 1:
        if (is_signed) return __builtin_sub_overflow(signed_a, signed_b, (wide *)out);
        return __builtin_sub_overflow(a, b, out);
    case 2:
        return multiply(a, b, is_signed, out);
    case 3:
        if (!b) return 2;
        if (is_signed && signed_b == -1) return __builtin_sub_overflow((wide)0, signed_a, (wide *)out);
        *out = divide(size_of(a, is_signed), size_of(b, is_signed), &rest);
        if (is_signed && (a ^ b) >> 127) *out = -*out;
        return 0;
    case 4:
        if (!b) return 2;
        divide(size_of(a, is_signed), size_of(b, is_signed), &rest);
        *out = is_signed && a >> 127 ? -rest : rest;
        return 0;
    case 5: *out = a + b; return 0;
    case 6: *out = a - b; return 0;
    case 7: *out = a * b; return 0;
    default: return 0;
    }
}

uint32_t doom_rtn_wide_shift(uwide *out, const uwide *value, uint64_t count, uint32_t what) {
    bool is_left = what & 1, is_signed = what & 256;
    if (count >= 128) return 3;
    *out = is_left ? *value << count : is_signed ? (uwide)((wide)*value >> count) : *value >> count;
    return 0;
}

// 0 counts ones, 1 leading zeros, and 2 trailing zeros.
uint64_t doom_rtn_wide_count(const uwide *value, uint32_t what) {
    uint64_t high = (uint64_t)(*value >> 64), low = (uint64_t)*value;
    if (what == 0) return (uint64_t)(__builtin_popcountll(high) + __builtin_popcountll(low));
    if (what == 1) return (uint64_t)(high ? __builtin_clzll(high) : low ? 64 + __builtin_clzll(low) : 128);
    return (uint64_t)(low ? __builtin_ctzll(low) : high ? 64 + __builtin_ctzll(high) : 128);
}

double doom_rtn_wide_to_double(const uwide *value, bool is_signed) {
    double size = to_double(size_of(*value, is_signed));
    return is_signed && *value >> 127 ? -size : size;
}

float doom_rtn_wide_to_float(const uwide *value, bool is_signed) {
    float size = to_float(size_of(*value, is_signed));
    return is_signed && *value >> 127 ? -size : size;
}

// Replace a float with the integer, and return whether it fits.
bool doom_rtn_wide_from_double(uwide *out, bool is_signed) {
    double value;
    __builtin_memcpy(&value, out, sizeof value);
    if (is_signed ? !(value >= -0x1p127 && value < 0x1p127) : !(value > -1.0 && value < 0x1p128)) return false;
    double size = value < 0 ? -value : value;
    uint64_t high = (uint64_t)(size * 0x1p-64);
    uwide result = (uwide)high << 64 | (uint64_t)(size - (double)high * 0x1p64);
    *out = value < 0 ? -result : result;
    return true;
}
