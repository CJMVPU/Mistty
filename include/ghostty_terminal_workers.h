#ifndef GHOSTTY_TERMINAL_WORKERS_H
#define GHOSTTY_TERMINAL_WORKERS_H

#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

typedef enum : uint8_t {
  GHOSTTY_IO_COLOR_SCHEME_REPORT, GHOSTTY_IO_VISIBILITY_REPORT, GHOSTTY_IO_CRASH,
  GHOSTTY_IO_CHANGE_CONFIG, GHOSTTY_IO_RESIZE, GHOSTTY_IO_SIZE_REPORT, GHOSTTY_IO_CLEAR_SCREEN,
  GHOSTTY_IO_SCROLL_VIEWPORT, GHOSTTY_IO_JUMP_TO_PROMPT,
  GHOSTTY_IO_START_SYNCHRONIZED_OUTPUT, GHOSTTY_IO_LINEFEED_MODE, GHOSTTY_IO_FOCUSED,
  GHOSTTY_IO_WRITE_SMALL, GHOSTTY_IO_WRITE_STABLE, GHOSTTY_IO_WRITE_ALLOC
} ghostty_io_command_e;

typedef struct {
  uint8_t * _Nullable bytes;
  size_t count;
} ghostty_io_owned_s;

typedef struct { uint32_t width, height; } ghostty_pixel_size_s;
typedef struct { uint32_t top, bottom, right, left; } ghostty_pane_padding_s;
typedef struct {
  ghostty_pixel_size_s screen, cell;
  ghostty_pane_padding_s padding;
} ghostty_pane_geometry_s;

typedef struct {
  ghostty_io_command_e kind;
  uint8_t flags;
  union {
    uint8_t small[38];
    ghostty_io_owned_s buffer;
    void * _Nullable configuration; // Retained Swift session snapshot.
    intptr_t offset;
    ghostty_pane_geometry_s size;
  } payload;
} ghostty_io_command_s;

#endif
