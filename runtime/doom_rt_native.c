// What programs call when the compiler writes machine code itself. Programs
// that are translated to C get the same from doom_rt.h.
#include "doom_rt.h"

DOOM_COLD void doom_rtn_trap(const char *message, const char *place) {
    doom_rt_trap(message, place);
}

DOOM_COLD void doom_rtn_index(uintptr_t index, uintptr_t length, const char *place) {
    doom_rt_index_failed(index, length, place);
}

bool doom_rtn_text_equal(doom_str left, doom_str right) { return doom_rt_str_equal(left, right); }

int32_t doom_rtn_text_compare(doom_str left, doom_str right) { return doom_rt_str_compare(left, right); }

doom_str doom_rtn_text_range(doom_str value, uintptr_t start, uintptr_t end, const char *place) {
    return doom_rt_str_range(value, start, end, place);
}

void doom_rtn_destroy_closure(doom_closure *closure) { doom_rt_destroy_closure(*closure); }

// Numbers with 128 bits. The operations match `WideOperation` in
// compiler/native.dm.

typedef __int128 wide;
typedef unsigned __int128 uwide;

// Returns 0, or 1 for an overflow, 2 for a division by zero, and 3 for a
// shift that is too long.
uint32_t doom_rtn_wide(uint32_t operation, uwide *out, const uwide *left, const uwide *right, bool is_signed) {
    uwide a = *left, b = *right;
    wide signed_a = (wide)a, signed_b = (wide)b;
    switch (operation) {
    case 0:
        if (is_signed) return __builtin_add_overflow(signed_a, signed_b, (wide *)out);
        return __builtin_add_overflow(a, b, out);
    case 1:
        if (is_signed) return __builtin_sub_overflow(signed_a, signed_b, (wide *)out);
        return __builtin_sub_overflow(a, b, out);
    case 2:
        if (is_signed) return doom_rt_mul_i128(signed_a, signed_b, (wide *)out);
        return __builtin_mul_overflow(a, b, out);
    case 3:
        if (!b) return 2;
        if (!is_signed) *out = a / b;
        else if (signed_b == -1) return __builtin_sub_overflow((wide)0, signed_a, (wide *)out);
        else *out = (uwide)(signed_a / signed_b);
        return 0;
    case 4:
        if (!b) return 2;
        *out = !is_signed ? a % b : signed_b == -1 ? 0 : (uwide)(signed_a % signed_b);
        return 0;
    case 5: *out = a + b; return 0;
    case 6: *out = a - b; return 0;
    case 7: *out = a * b; return 0;
    default: return 0;
    }
}

uint32_t doom_rtn_wide_shift(uwide *out, const uwide *value, uint64_t count, bool is_left, bool is_signed) {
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
    return is_signed ? (double)(wide)*value : (double)*value;
}

float doom_rtn_wide_to_float(const uwide *value, bool is_signed) {
    return is_signed ? (float)(wide)*value : (float)*value;
}

// Returns whether the number fits.
bool doom_rtn_wide_from_double(uwide *out, double value, bool is_signed) {
    if (is_signed) {
        if (!(value >= -0x1p127 && value < 0x1p127)) return false;
        *out = (uwide)(wide)value;
        return true;
    }
    if (!(value > -1.0 && value < 0x1p128)) return false;
    *out = (uwide)value;
    return true;
}
