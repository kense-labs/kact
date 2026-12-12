#include <stdint.h>
#include <stdlib.h>
#include <stdbool.h>

// Scalar alignment and prediction hints have no bearing on byte equality.
// Model both runtime traps as failed assertions, keeping K's index guard.
#define K_ALIGN1
#define K_LIKELY(x) (x)
#define k_idxfail(i,n,f,l) __CPROVER_assert(0, "K slice bound")
#define K_UNREACHABLE(f,l) __CPROVER_assert(0, "K unreachable")
#include "compare.h"

unsigned char nondet_byte(void);

void harness(void) {
    // Each remainder 0..32 is attainable. Unwind 33 includes the exit check.
    size_t m = nondet_byte() % 33, n = nondet_byte() % 33;
    uint8_t *a = malloc(m), *b = malloc(n);
    // K slices have valid storage for each nonempty input.
    if ((m && !a) || (n && !b)) return;
    for (size_t i = 0; i < m; ++i) a[i] = nondet_byte();
    for (size_t i = 0; i < n; ++i) b[i] = nondet_byte();
    bool equal = m == n;
    if (equal) {
        for (size_t i = 0; i < m; ++i)
            if (a[i] != b[i]) equal = false;
    }
    uint8_t actual = compare(a, m, b, n);
    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(m != n), "cover: different lengths");
    __CPROVER_assert(!(m == 0 && n == 0), "cover: empty");
    __CPROVER_assert(!(m == 32 && equal), "cover: full match");
    __CPROVER_assert(!(m == n && !equal), "cover: different contents");
    __CPROVER_assert(actual == equal, "R1: exact signature equality");
    free(a);
    free(b);
}
