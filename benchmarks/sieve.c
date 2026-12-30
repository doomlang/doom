// Primes up to 50 million.
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    size_t limit = 50000000;
    bool *composite = calloc(limit + 1, 1);
    int count = 0;
    for (size_t i = 2; i <= limit; i++) {
        if (composite[i]) continue;
        count++;
        for (size_t multiple = i * i; multiple <= limit; multiple += i) composite[multiple] = true;
    }
    printf("%d\n", count);
    free(composite);
}
