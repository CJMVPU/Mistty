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

// The native session and renderer use the same bounded PCRE2-8 library.
#ifdef __swift__
void *pcre2_compile_8(const uint8_t *, size_t, uint32_t, int *, size_t *, void *);
void pcre2_code_free_8(void *);
void *pcre2_match_context_create_8(void *);
void pcre2_match_context_free_8(void *);
int pcre2_set_match_limit_8(void *, uint32_t);
int pcre2_set_depth_limit_8(void *, uint32_t);
int pcre2_set_heap_limit_8(void *, uint32_t);
void *pcre2_match_data_create_from_pattern_8(const void *, void *);
void pcre2_match_data_free_8(void *);
int pcre2_match_8(const void *, const uint8_t *, size_t, size_t, uint32_t, void *, void *);
size_t *pcre2_get_ovector_pointer_8(void *);
#endif

#include "ShaderTypes.h"
