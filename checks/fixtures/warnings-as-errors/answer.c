#include <stdint.h>
#include <stdlib.h>

#if defined(__OPTIMIZE__) && !defined(_FORTIFY_SOURCE)
#error "optimized C sources must keep the _FORTIFY_SOURCE that Nix sets"
#endif

uint64_t answer_from_text(void) {
    return strtoull("42", NULL, 10);
}
