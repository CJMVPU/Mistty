// The terminal, Swift and the compiled Metal shaders share this byte layout.
#ifndef GHOSTTY_METAL_UNIFORMS_H
#define GHOSTTY_METAL_UNIFORMS_H
#ifdef __METAL_VERSION__
#include <metal_stdlib>
typedef metal::float2 ghostty_float2;
typedef metal::float4 ghostty_float4;
typedef metal::float4x4 ghostty_float4x4;
typedef metal::ushort2 ghostty_ushort2;
typedef metal::uchar4 ghostty_uchar4;
typedef unsigned char ghostty_uchar;
typedef unsigned int ghostty_uint;
#else
#include <stdbool.h>
#include <stdint.h>
typedef struct { _Alignas(8) float x; float y; } ghostty_float2;
typedef struct { _Alignas(16) float x; float y, z, w; } ghostty_float4;
typedef struct { ghostty_float4 columns[4]; } ghostty_float4x4;
typedef struct { _Alignas(4) uint16_t x; uint16_t y; } ghostty_ushort2;
typedef struct { _Alignas(4) uint8_t x; uint8_t y, z, w; } ghostty_uchar4;
typedef uint8_t ghostty_uchar;
typedef uint32_t ghostty_uint;
#endif

typedef struct {
  ghostty_float4x4 projection_matrix;
  ghostty_float2 screen_size;
  ghostty_float2 target_origin;
  ghostty_float2 cell_size;
  ghostty_ushort2 grid_size;
  ghostty_float4 grid_padding;
  ghostty_uchar padding_extend;
  float min_contrast;
  ghostty_ushort2 cursor_pos;
  ghostty_uchar4 cursor_color;
  ghostty_uchar4 bg_color;
  bool cursor_wide;
  bool use_display_p3;
  bool use_linear_blending;
  bool use_linear_correction;
  ghostty_float2 smooth_center;
  ghostty_float4 smooth_trail[32];
  ghostty_uint smooth_trail_count;
  ghostty_float2 smooth_bounds_min;
  ghostty_float2 smooth_bounds_max;
  ghostty_float2 smooth_target;
  ghostty_float2 smooth_half_size;
  ghostty_float2 smooth_native_half_size;
  float smooth_roundness;
  ghostty_uchar4 smooth_color;
  float smooth_effect;
  float smooth_block;
  ghostty_float4 scroll_rects[4];
  ghostty_float2 scroll_offsets[4];
  ghostty_uint scroll_count;
  ghostty_uint scroll_mode;
} ghostty_metal_uniforms_s;
#endif
