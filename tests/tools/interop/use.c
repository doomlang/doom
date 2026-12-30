#include <stdio.h>
#include "shapes.h"

static int32_t scale(int32_t value) { return value * 21; }

int main(void) {
    doom_initialize();
    Point left = {1, 2, {1, 2, 3, 4}}, right = {3, 4, {0}};
    Point sum = point_add(left, &right);
    printf("%g %g %d %d %u\n", sum.x, sum.y, sum.tags[3], apply(scale, Mode_Slow), whole_bits((Bits){.part = 1.0f}));
}
