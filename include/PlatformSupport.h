#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__APPLE__) && defined(__swift__)
#include <sys/mman.h>
#include <fcntl.h>
// Darwin exposes only a variadic shm_open, unavailable to Swift.
static inline int mistty_shm_open_read(const char *name) { return shm_open(name, O_RDONLY, 0); }
#endif
