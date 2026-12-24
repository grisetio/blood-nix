#include <limits.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#ifdef __linux__
#include <linux/types.h>
#include <sys/ioctl.h>
typedef __u64 host_info_word;
#else
typedef uint64_t host_info_word;
#endif

uint64_t host_info_page_size(void) {
    char text[32];
    host_info_word size = (host_info_word)sysconf(_SC_PAGESIZE);
    snprintf(text, sizeof text, "%llu", (unsigned long long)size);
    return strtoull(text, NULL, 10);
}
