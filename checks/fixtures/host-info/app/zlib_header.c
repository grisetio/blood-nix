#include <stdint.h>
#include <zlib.h>

uint64_t zlib_header_version(void) {
    return ZLIB_VERNUM;
}
