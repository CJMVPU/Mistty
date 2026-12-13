// The terminal, Swift and the compiled Metal shaders share this byte layout.
#ifndef MISTTY_SHADER_TYPES_H
#define MISTTY_SHADER_TYPES_H
#ifdef __METAL_VERSION__
#include <metal_stdlib>
typedef metal::float2 ShaderFloat2;
typedef metal::float4 ShaderFloat4;
typedef metal::float4x4 ShaderFloat4x4;
typedef metal::ushort2 ShaderUshort2;
typedef metal::uchar4 ShaderUchar4;
typedef unsigned char ShaderUchar;
typedef unsigned int ShaderUint;
#else
#include <stdbool.h>
#include <stdint.h>
typedef struct { _Alignas(8) float x; float y; } ShaderFloat2;
typedef struct { _Alignas(16) float x; float y, z, w; } ShaderFloat4;
typedef struct { ShaderFloat4 columns[4]; } ShaderFloat4x4;
typedef struct { _Alignas(4) uint16_t x; uint16_t y; } ShaderUshort2;
typedef struct { _Alignas(4) uint8_t x; uint8_t y, z, w; } ShaderUchar4;
typedef uint8_t ShaderUchar;
typedef uint32_t ShaderUint;
#endif

typedef struct {
  ShaderFloat4x4 projection_matrix;
  ShaderFloat2 screen_size;
  ShaderFloat2 target_origin;
  ShaderFloat2 cell_size;
  ShaderUshort2 grid_size;
  ShaderFloat4 grid_padding;
  ShaderUchar padding_extend;
  float min_contrast;
  ShaderUshort2 cursor_pos;
  ShaderUchar4 cursor_color;
  ShaderUchar4 bg_color;
  bool cursor_wide;
  bool use_display_p3;
  bool use_linear_blending;
  bool use_linear_correction;
  ShaderFloat2 smooth_center;
  ShaderFloat4 smooth_trail[32];
  ShaderUint smooth_trail_count;
  ShaderFloat2 smooth_bounds_min;
  ShaderFloat2 smooth_bounds_max;
  ShaderFloat2 smooth_target;
  ShaderFloat2 smooth_half_size;
  ShaderFloat2 smooth_native_half_size;
  float smooth_roundness;
  ShaderUchar4 smooth_color;
  float smooth_effect;
  float smooth_block;
  ShaderFloat4 scroll_rects[4];
  ShaderFloat2 scroll_offsets[4];
  ShaderUint scroll_count;
  ShaderUint scroll_mode;
} ShaderMetalUniforms;
#endif
