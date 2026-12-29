#include <stdint.h>
#include <stdio.h>

int64_t doom_add(int64_t left, int right);
int64_t doom_add_bias(int64_t value);

int host_bias(void) {
    return -7;
}

int main(void) {
    const int64_t wide = INT64_C(4294967296);
    if (doom_add(wide, -7) != wide - 7 || doom_add_bias(wide) != wide - 7) {
        return 1;
    }
    puts("C ABI round trip OK");
    return 0;
}
