#include <metal_stdlib>

using namespace metal;

enum Padding : uint8_t {
  EXTEND_LEFT = 1u,
  EXTEND_RIGHT = 2u,
  EXTEND_UP = 4u,
  EXTEND_DOWN = 8u,
};

#include "../../../include/MisttyGPU.h"
using Uniforms = MisttyGPUUniforms;

//-------------------------------------------------------------------
// Color Functions
//-------------------------------------------------------------------
#pragma mark - Colors

// D50-adapted sRGB to XYZ conversion matrix.
// http://www.brucelindbloom.com/Eqn_RGB_XYZ_Matrix.html
constant float3x3 sRGB_XYZ = transpose(float3x3(
  0.4360747, 0.3850649, 0.1430804,
  0.2225045, 0.7168786, 0.0606169,
  0.0139322, 0.0971045, 0.7141733
));
// XYZ to Display P3 conversion matrix.
// http://endavid.com/index.php?entry=79
constant float3x3 XYZ_DP3 = transpose(float3x3(
  2.40414768,-0.99010704,-0.39759019,
 -0.84239098, 1.79905954, 0.01597023,
  0.04838763,-0.09752546, 1.27393636
));
// By composing the two above matrices we get
// our sRGB to Display P3 conversion matrix.
constant float3x3 sRGB_DP3 = XYZ_DP3 * sRGB_XYZ;

// Converts a color in linear sRGB to linear Display P3.
// Mistty targets Display P3 on macOS, so the composed matrix is constant.
float3 srgb_to_display_p3(float3 srgb) {
  return sRGB_DP3 * srgb;
}

// Precomputed sRGB/Display P3 8-bit channel linearization table.
constant float sRGB_TO_LINEAR_U8[256] = {
  0.00000000e+00f, 3.03526984e-04f, 6.07053967e-04f, 9.10580951e-04f,
  1.21410793e-03f, 1.51763492e-03f, 1.82116190e-03f, 2.12468888e-03f,
  2.42821587e-03f, 2.73174285e-03f, 3.03526984e-03f, 3.34653576e-03f,
  3.67650732e-03f, 4.02471702e-03f, 4.39144204e-03f, 4.77695348e-03f,
  5.18151670e-03f, 5.60539162e-03f, 6.04883302e-03f, 6.51209079e-03f,
  6.99541019e-03f, 7.49903204e-03f, 8.02319299e-03f, 8.56812562e-03f,
  9.13405870e-03f, 9.72121732e-03f, 1.03298230e-02f, 1.09600940e-02f,
  1.16122452e-02f, 1.22864884e-02f, 1.29830323e-02f, 1.37020830e-02f,
  1.44438436e-02f, 1.52085144e-02f, 1.59962934e-02f, 1.68073758e-02f,
  1.76419545e-02f, 1.85002201e-02f, 1.93823610e-02f, 2.02885631e-02f,
  2.12190104e-02f, 2.21738848e-02f, 2.31533662e-02f, 2.41576324e-02f,
  2.51868596e-02f, 2.62412219e-02f, 2.73208916e-02f, 2.84260395e-02f,
  2.95568344e-02f, 3.07134437e-02f, 3.18960331e-02f, 3.31047666e-02f,
  3.43398068e-02f, 3.56013149e-02f, 3.68894504e-02f, 3.82043716e-02f,
  3.95462353e-02f, 4.09151969e-02f, 4.23114106e-02f, 4.37350293e-02f,
  4.51862044e-02f, 4.66650863e-02f, 4.81718242e-02f, 4.97065660e-02f,
  5.12694584e-02f, 5.28606470e-02f, 5.44802764e-02f, 5.61284900e-02f,
  5.78054302e-02f, 5.95112382e-02f, 6.12460542e-02f, 6.30100177e-02f,
  6.48032667e-02f, 6.66259386e-02f, 6.84781698e-02f, 7.03600957e-02f,
  7.22718507e-02f, 7.42135684e-02f, 7.61853815e-02f, 7.81874218e-02f,
  8.02198203e-02f, 8.22827071e-02f, 8.43762115e-02f, 8.65004620e-02f,
  8.86555863e-02f, 9.08417112e-02f, 9.30589628e-02f, 9.53074666e-02f,
  9.75873471e-02f, 9.98987282e-02f, 1.02241733e-01f, 1.04616484e-01f,
  1.07023103e-01f, 1.09461711e-01f, 1.11932428e-01f, 1.14435374e-01f,
  1.16970668e-01f, 1.19538428e-01f, 1.22138772e-01f, 1.24771818e-01f,
  1.27437680e-01f, 1.30136477e-01f, 1.32868322e-01f, 1.35633330e-01f,
  1.38431615e-01f, 1.41263291e-01f, 1.44128471e-01f, 1.47027266e-01f,
  1.49959790e-01f, 1.52926152e-01f, 1.55926464e-01f, 1.58960835e-01f,
  1.62029376e-01f, 1.65132195e-01f, 1.68269400e-01f, 1.71441101e-01f,
  1.74647404e-01f, 1.77888416e-01f, 1.81164244e-01f, 1.84474995e-01f,
  1.87820772e-01f, 1.91201683e-01f, 1.94617830e-01f, 1.98069320e-01f,
  2.01556254e-01f, 2.05078736e-01f, 2.08636870e-01f, 2.12230757e-01f,
  2.15860500e-01f, 2.19526200e-01f, 2.23227957e-01f, 2.26965874e-01f,
  2.30740049e-01f, 2.34550582e-01f, 2.38397574e-01f, 2.42281122e-01f,
  2.46201327e-01f, 2.50158285e-01f, 2.54152094e-01f, 2.58182853e-01f,
  2.62250658e-01f, 2.66355605e-01f, 2.70497791e-01f, 2.74677312e-01f,
  2.78894263e-01f, 2.83148740e-01f, 2.87440838e-01f, 2.91770650e-01f,
  2.96138271e-01f, 3.00543794e-01f, 3.04987314e-01f, 3.09468923e-01f,
  3.13988713e-01f, 3.18546778e-01f, 3.23143209e-01f, 3.27778098e-01f,
  3.32451536e-01f, 3.37163615e-01f, 3.41914425e-01f, 3.46704056e-01f,
  3.51532600e-01f, 3.56400144e-01f, 3.61306780e-01f, 3.66252596e-01f,
  3.71237680e-01f, 3.76262123e-01f, 3.81326011e-01f, 3.86429434e-01f,
  3.91572478e-01f, 3.96755231e-01f, 4.01977780e-01f, 4.07240212e-01f,
  4.12542613e-01f, 4.17885071e-01f, 4.23267670e-01f, 4.28690497e-01f,
  4.34153636e-01f, 4.39657174e-01f, 4.45201195e-01f, 4.50785783e-01f,
  4.56411023e-01f, 4.62077000e-01f, 4.67783796e-01f, 4.73531496e-01f,
  4.79320183e-01f, 4.85149940e-01f, 4.91020850e-01f, 4.96932995e-01f,
  5.02886458e-01f, 5.08881321e-01f, 5.14917665e-01f, 5.20995573e-01f,
  5.27115126e-01f, 5.33276404e-01f, 5.39479489e-01f, 5.45724461e-01f,
  5.52011402e-01f, 5.58340390e-01f, 5.64711506e-01f, 5.71124829e-01f,
  5.77580440e-01f, 5.84078418e-01f, 5.90618841e-01f, 5.97201788e-01f,
  6.03827339e-01f, 6.10495571e-01f, 6.17206562e-01f, 6.23960392e-01f,
  6.30757136e-01f, 6.37596874e-01f, 6.44479682e-01f, 6.51405637e-01f,
  6.58374817e-01f, 6.65387298e-01f, 6.72443157e-01f, 6.79542470e-01f,
  6.86685312e-01f, 6.93871761e-01f, 7.01101892e-01f, 7.08375780e-01f,
  7.15693501e-01f, 7.23055129e-01f, 7.30460740e-01f, 7.37910409e-01f,
  7.45404210e-01f, 7.52942217e-01f, 7.60524505e-01f, 7.68151147e-01f,
  7.75822218e-01f, 7.83537792e-01f, 7.91297940e-01f, 7.99102738e-01f,
  8.06952258e-01f, 8.14846572e-01f, 8.22785754e-01f, 8.30769877e-01f,
  8.38799012e-01f, 8.46873232e-01f, 8.54992608e-01f, 8.63157213e-01f,
  8.71367119e-01f, 8.79622397e-01f, 8.87923118e-01f, 8.96269353e-01f,
  9.04661174e-01f, 9.13098652e-01f, 9.21581856e-01f, 9.30110858e-01f,
  9.38685728e-01f, 9.47306537e-01f, 9.55973353e-01f, 9.64686248e-01f,
  9.73445290e-01f, 9.82250550e-01f, 9.91102097e-01f, 1.00000000e+00f
};


// Converts a color from sRGB gamma encoding to linear.
float4 linearize(float4 srgb) {
  bool3 cutoff = srgb.rgb <= 0.04045;
  float3 lower = srgb.rgb / 12.92;
  float3 higher = pow((srgb.rgb + 0.055) / 1.055, 2.4);
  srgb.rgb = mix(higher, lower, float3(cutoff));

  return srgb;
}
float linearize(float v) {
  return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

// Converts a color from linear to sRGB gamma encoding.
float4 unlinearize(float4 linear) {
  bool3 cutoff = linear.rgb <= 0.0031308;
  float3 lower = linear.rgb * 12.92;
  float3 higher = pow(linear.rgb, 1.0 / 2.4) * 1.055 - 0.055;
  linear.rgb = mix(higher, lower, float3(cutoff));

  return linear;
}
float unlinearize(float v) {
  return v <= 0.0031308 ? v * 12.92 : pow(v, 1.0 / 2.4) * 1.055 - 0.055;
}

// Compute the luminance of the provided color.
//
// Takes colors in linear RGB space. If your colors are gamma
// encoded, linearize them before using them with this function.
float luminance(float3 color) {
  return dot(color, float3(0.2126f, 0.7152f, 0.0722f));
}

// https://www.w3.org/TR/2008/REC-WCAG20-20081211/#contrast-ratiodef
//
// Takes colors in linear RGB space. If your colors are gamma
// encoded, linearize them before using them with this function.
float contrast_ratio(float3 color1, float3 color2) {
  float l1 = luminance(color1);
  float l2 = luminance(color2);
  return (max(l1, l2) + 0.05f) / (min(l1, l2) + 0.05f);
}

// Return the fg if the contrast ratio is greater than min, otherwise
// return a color that satisfies the contrast ratio. Currently, the color
// is always white or black, whichever has the highest contrast ratio.
//
// Takes colors in linear RGB space. If your colors are gamma
// encoded, linearize them before using them with this function.
float4 contrasted_color(float min, float4 fg, float4 bg) {
  float ratio = contrast_ratio(fg.rgb, bg.rgb);
  if (ratio < min) {
    float white_ratio = contrast_ratio(float3(1.0f), bg.rgb);
    float black_ratio = contrast_ratio(float3(0.0f), bg.rgb);
    if (white_ratio > black_ratio) {
      return float4(1.0f);
    } else {
      return float4(0.0f, 0.0f, 0.0f, 1.0f);
    }
  }

  return fg;
}

// Load a 4 byte RGBA non-premultiplied color and linearize
// and convert it as necessary depending on the provided info.
//
// Returns a color in the Display P3 color space.
//
// If `display_p3` is true, then the provided color is assumed to
// already be in the Display P3 color space, otherwise it's treated
// as an sRGB color and is appropriately converted to Display P3.
//
// `linear` controls whether the returned color is linear or gamma encoded.
float4 load_color(
  uchar4 in_color,
  bool display_p3,
  bool linear
) {
  if (in_color.a == 0u) {
    return float4(0.0f);
  }

  float alpha = float(in_color.a) / 255.0f;

  // If our color is already in Display P3 and
  // we aren't doing linear blending, then we
  // already have the correct color here and
  // can premultiply and return it.
  if (display_p3 && !linear) {
    float3 rgb = float3(in_color.rgb) / 255.0f;
    return float4(rgb * alpha, alpha);
  }

  // Both sRGB and Display P3 share the sRGB transfer function.
  // Look up precomputed linear values directly instead of running pow() per fragment.
  float4 color = float4(
    sRGB_TO_LINEAR_U8[in_color.r],
    sRGB_TO_LINEAR_U8[in_color.g],
    sRGB_TO_LINEAR_U8[in_color.b],
    alpha
  );

  // If we're *NOT* using display P3 colors, then we're dealing
  // with an sRGB color, in which case we need to convert it in
  // to the Display P3 color space, since our output is always
  // Display P3.
  if (!display_p3) {
    color.rgb = srgb_to_display_p3(color.rgb);
  }

  // If we're not doing linear blending, then we need to
  // unlinearize after doing the color space conversion.
  if (!linear) {
    color = unlinearize(color);
  }

  // Premultiply our color by its alpha.
  color.rgb *= color.a;

  return color;
}

//-------------------------------------------------------------------
// Full Screen Vertex Shader
//-------------------------------------------------------------------
#pragma mark - Full Screen Vertex Shader

struct FullScreenVertexOut {
  float4 position [[position]];
};

vertex FullScreenVertexOut full_screen_vertex(
  uint vid [[vertex_id]]
) {
  FullScreenVertexOut out;

  float4 position;
  position.x = (vid == 2) ? 3.0 : -1.0;
  position.y = (vid == 0) ? -3.0 : 1.0;
  position.zw = 1.0;

  // Single triangle is clipped to viewport.
  //
  // X <- vid == 0: (-1, -3)
  // |\
  // | \
  // |  \
  // |###\
  // |#+# \ `+` is (0, 0). `#`s are viewport area.
  // |###  \
  // X------X <- vid == 2: (3, 1)
  // ^
  // vid == 1: (-1, 1)

  out.position = position;

  return out;
}

//-------------------------------------------------------------------
// Background Color Shader
//-------------------------------------------------------------------
#pragma mark - BG Color Shader

// Scroll composition uses pixel coordinates and preserves premultiplied alpha.
// The frozen image contains no cursor, so outgoing rows cannot leave a cursor ghost.
bool scroll_contains(float2 p, float4 rect) {
  return all(p >= rect.xy) && all(p < rect.zw);
}
fragment float4 scroll_compose_fragment(
  FullScreenVertexOut in [[stage_in]],
  constant Uniforms& u [[buffer(1)]],
  texture2d<float> content [[texture(0)]],
  texture2d<float> previous [[texture(1)]]
) {
  constexpr sampler pixels(coord::pixel, address::clamp_to_edge, filter::linear);
  float2 p = in.position.xy - u.target_origin;
  for (uint i = 0; i < u.scroll_count; i++) {
    float4 rect = u.scroll_rects[i];
    if (!scroll_contains(p, rect)) continue;
    float2 q = p - float2(0, u.scroll_offsets[i].x);
    if (scroll_contains(q, rect)) return content.sample(pixels, q);
    float2 old = p + float2(0, u.scroll_offsets[i].y - u.scroll_offsets[i].x);
    // Never sample a neighboring split or status line at an outgoing edge.
    old = clamp(old, rect.xy + 0.5, rect.zw - 0.5);
    return previous.sample(pixels, old);
  }
  return content.read(uint2(p));
}

fragment float4 bg_color_fragment(
  FullScreenVertexOut in [[stage_in]],
  constant Uniforms& uniforms [[buffer(1)]]
) {
  return load_color(
    uniforms.bg_color,
    uniforms.use_display_p3,
    uniforms.use_linear_blending
  );
}

//-------------------------------------------------------------------
// Background Image Shader
//-------------------------------------------------------------------
#pragma mark - BG Image Shader

struct BgImageVertexIn {
  float opacity [[attribute(0)]];
  uint8_t info [[attribute(1)]];
};

enum BgImagePosition : uint8_t {
  // 4 bits of info.
  BG_IMAGE_POSITION = 15u,

  BG_IMAGE_TL = 0u,
  BG_IMAGE_TC = 1u,
  BG_IMAGE_TR = 2u,
  BG_IMAGE_ML = 3u,
  BG_IMAGE_MC = 4u,
  BG_IMAGE_MR = 5u,
  BG_IMAGE_BL = 6u,
  BG_IMAGE_BC = 7u,
  BG_IMAGE_BR = 8u,
};

enum BgImageFit : uint8_t {
  // 2 bits of info shifted 4.
  BG_IMAGE_FIT = 3u << 4,

  BG_IMAGE_CONTAIN = 0u << 4,
  BG_IMAGE_COVER = 1u << 4,
  BG_IMAGE_STRETCH = 2u << 4,
  BG_IMAGE_NO_FIT = 3u << 4,
};

enum BgImageRepeat : uint8_t {
  // 1 bit of info shifted 6.
  BG_IMAGE_REPEAT = 1u << 6,
};

struct BgImageVertexOut {
  float4 position [[position]];
  float4 bg_color [[flat]];
  float2 offset [[flat]];
  float2 scale [[flat]];
  float opacity [[flat]];
  bool repeat [[flat]];
};

vertex BgImageVertexOut bg_image_vertex(
  uint vid [[vertex_id]],
  BgImageVertexIn in [[stage_in]],
  texture2d<float> image [[texture(0)]],
  constant Uniforms& uniforms [[buffer(1)]]
) {
  BgImageVertexOut out;

  float4 position;
  position.x = (vid == 2) ? 3.0 : -1.0;
  position.y = (vid == 0) ? -3.0 : 1.0;
  position.zw = 1.0;

  // Single triangle is clipped to viewport.
  //
  // X <- vid == 0: (-1, -3)
  // |\
  // | \
  // |  \
  // |###\
  // |#+# \ `+` is (0, 0). `#`s are viewport area.
  // |###  \
  // X------X <- vid == 2: (3, 1)
  // ^
  // vid == 1: (-1, 1)

  out.position = position;

  out.opacity = in.opacity;

  out.repeat = (in.info & BG_IMAGE_REPEAT) == BG_IMAGE_REPEAT;

  float2 screen_size = uniforms.screen_size;
  float2 tex_size = float2(image.get_width(), image.get_height());

  float2 dest_size = tex_size;
  switch (in.info & BG_IMAGE_FIT) {
    // For `contain` we scale by a factor that makes the image
    // width match the screen width or makes the image height
    // match the screen height, whichever is smaller.
    case BG_IMAGE_CONTAIN: {
      float scale = min(screen_size.x / tex_size.x, screen_size.y / tex_size.y);
      dest_size = tex_size * scale;
    } break;

    // For `cover` we scale by a factor that makes the image
    // width match the screen width or makes the image height
    // match the screen height, whichever is larger.
    case BG_IMAGE_COVER: {
      float scale = max(screen_size.x / tex_size.x, screen_size.y / tex_size.y);
      dest_size = tex_size * scale;
    } break;

    // For `stretch` we stretch the image to the size of
    // the screen without worrying about aspect ratio.
    case BG_IMAGE_STRETCH: {
      dest_size = screen_size;
    } break;

    // For `none` we just use the original texture size.
    case BG_IMAGE_NO_FIT: {
      dest_size = tex_size;
    } break;
  }

  float2 start = float2(0.0);
  float2 mid = (screen_size - dest_size) / 2;
  float2 end = screen_size - dest_size;

  float2 dest_offset = mid;
  switch (in.info & BG_IMAGE_POSITION) {
    case BG_IMAGE_TL: {
      dest_offset = float2(start.x, start.y);
    } break;
    case BG_IMAGE_TC: {
      dest_offset = float2(mid.x, start.y);
    } break;
    case BG_IMAGE_TR: {
      dest_offset = float2(end.x, start.y);
    } break;
    case BG_IMAGE_ML: {
      dest_offset = float2(start.x, mid.y);
    } break;
    case BG_IMAGE_MC: {
      dest_offset = float2(mid.x, mid.y);
    } break;
    case BG_IMAGE_MR: {
      dest_offset = float2(end.x, mid.y);
    } break;
    case BG_IMAGE_BL: {
      dest_offset = float2(start.x, end.y);
    } break;
    case BG_IMAGE_BC: {
      dest_offset = float2(mid.x, end.y);
    } break;
    case BG_IMAGE_BR: {
      dest_offset = float2(end.x, end.y);
    } break;
  }

  out.offset = dest_offset;
  out.scale = tex_size / dest_size;

  // We load a fully opaque version of the bg color and combine it with
  // the alpha separately, because we need these as separate values in
  // the framgment shader.
  out.bg_color = float4(load_color(
    uchar4(uniforms.bg_color.rgb, 255),
    uniforms.use_display_p3,
    uniforms.use_linear_blending
  ).rgb, float(uniforms.bg_color.a) / 255.0);

  return out;
}

fragment float4 bg_image_fragment(
  BgImageVertexOut in [[stage_in]],
  texture2d<float> image [[texture(0)]],
  constant Uniforms& uniforms [[buffer(1)]]
) {
  constexpr sampler textureSampler(
    coord::pixel,
    address::clamp_to_zero,
    filter::linear
  );

  // Our texture coordinate is based on the screen position, offset by the
  // dest rect origin, and scaled by the ratio between the dest rect size
  // and the original texture size, which effectively scales the original
  // size of the texture to the dest rect size.
  float2 tex_coord = (in.position.xy - uniforms.target_origin - in.offset) * in.scale;

  // If we need to repeat the texture, wrap the coordinates.
  if (in.repeat) {
    float2 tex_size = float2(image.get_width(), image.get_height());

    tex_coord = fmod(fmod(tex_coord, tex_size) + tex_size, tex_size);
  }

  float4 rgba = image.sample(textureSampler, tex_coord);

  if (!uniforms.use_linear_blending) {
    rgba = unlinearize(rgba);
  }

  // Premultiply the bg image.
  rgba.rgb *= rgba.a;

  // Multiply it by the configured opacity, but cap it at
  // the value that will make it fully opaque relative to
  // the background color alpha, so it isn't overexposed.
  rgba *= min(in.opacity, 1.0 / in.bg_color.a);

  // Blend it on to a fully opaque version of the background color.
  rgba += max(float4(0.0), float4(in.bg_color.rgb, 1.0) * (1.0 - rgba.a));

  // Multiply everything by the background color alpha.
  rgba *= in.bg_color.a;

  return rgba;
}

//-------------------------------------------------------------------
// Cell Background Shader
//-------------------------------------------------------------------
#pragma mark - Cell BG Shader

fragment float4 cell_bg_fragment(
  FullScreenVertexOut in [[stage_in]],
  constant Uniforms& uniforms [[buffer(1)]],
  constant uchar4 *cells [[buffer(2)]]
) {
  int2 grid_pos = int2(floor((in.position.xy - uniforms.target_origin - uniforms.grid_padding.wx) / uniforms.cell_size));

  float4 bg = float4(0.0);

  // Clamp x position, extends edge bg colors in to padding on sides.
  if (grid_pos.x < 0) {
    if (uniforms.padding_extend & EXTEND_LEFT) {
      grid_pos.x = 0;
    } else {
      return bg;
    }
  } else if (grid_pos.x > uniforms.grid_size.x - 1) {
    if (uniforms.padding_extend & EXTEND_RIGHT) {
      grid_pos.x = uniforms.grid_size.x - 1;
    } else {
      return bg;
    }
  }

  // Clamp y position if we should extend, otherwise discard if out of bounds.
  if (grid_pos.y < 0) {
    if (uniforms.padding_extend & EXTEND_UP) {
      grid_pos.y = 0;
    } else {
      return bg;
    }
  } else if (grid_pos.y > uniforms.grid_size.y - 1) {
    if (uniforms.padding_extend & EXTEND_DOWN) {
      grid_pos.y = uniforms.grid_size.y - 1;
    } else {
      return bg;
    }
  }

  // Load the color for the cell.
  uchar4 cell_color = cells[grid_pos.y * uniforms.grid_size.x + grid_pos.x];

  // Transparent cells (the common default background case) skip color conversion.
  if (cell_color.a == 0u) {
    return bg;
  }

  return load_color(
    cell_color,
    uniforms.use_display_p3,
    uniforms.use_linear_blending
  );
}

//-------------------------------------------------------------------
// Cell Text Shader
//-------------------------------------------------------------------
#pragma mark - Cell Text Shader

enum CellTextAtlas : uint8_t {
  ATLAS_GRAYSCALE = 0u,
  ATLAS_COLOR = 1u,
};

// We use a packed struct of bools for misc properties of the glyph.
enum CellTextBools : uint8_t {
  // Don't apply min contrast to this glyph.
  NO_MIN_CONTRAST = 1u,
  // This is the cursor glyph.
  IS_CURSOR_GLYPH = 2u,
};

struct CellTextVertexIn {
  // The position of the glyph in the texture (x, y)
  uint2 glyph_pos [[attribute(0)]];

  // The size of the glyph in the texture (w, h)
  uint2 glyph_size [[attribute(1)]];

  // The left and top bearings for the glyph (x, y)
  int2 bearings [[attribute(2)]];

  // The grid coordinates (x, y) where x < columns and y < rows
  ushort2 grid_pos [[attribute(3)]];

  // The color of the rendered text glyph.
  uchar4 color [[attribute(4)]];

  // Which atlas to sample for our glyph.
  uint8_t atlas [[attribute(5)]];

  // Misc properties of the glyph.
  uint8_t bools [[attribute(6)]];
};

// One uniformly scaled body. A fourth-power ellipse softly rounds the
// rectangle without pinching its middle or stretching it along travel.
float smooth_cursor_coverage(float2 p, constant Uniforms& u) {
  if (any(p < u.smooth_bounds_min) || any(p > u.smooth_bounds_max)) return 0;
  float2 normalized = (p - u.smooth_center) / max(u.smooth_half_size, float2(0.001));
  float2 local = abs(normalized);
  float rectangle = max(local.x, local.y) - 1;
  float2 squared = local * local;
  float oval = sqrt(sqrt(dot(squared, squared))) - 1;
  float distance = mix(rectangle, oval, u.smooth_roundness);
  float aa = max(0.5 * fwidth(distance), 0.0001);
  float coverage = 1 - smoothstep(-aa, aa, distance);
  // Union a connected tapered follower with the complete body. The tail can add
  // coverage but never remove pixels from or squeeze the moving body.
  float2 start = float2(0);
  float start_radius = 0.9;
  for (uint i = 0; i < u.smooth_trail_count; ++i) {
    float2 end = u.smooth_trail[i].xy;
    float2 segment = end - start;
    float end_radius = u.smooth_trail[i].z;
    float t = clamp(dot(normalized - start, segment) / max(dot(segment, segment), 0.000001), 0.0, 1.0);
    float tail_distance = length(normalized - start - segment * t) - mix(start_radius, end_radius, t);
    float tail_aa = max(0.5 * fwidth(tail_distance), 0.0001);
    float tail_coverage = 1 - smoothstep(-tail_aa, tail_aa, tail_distance);
    coverage = max(coverage, tail_coverage);
    start = end;
    start_radius = end_radius;
  }
  float2 native_local = p - u.smooth_target;
  float native = all(native_local >= -u.smooth_native_half_size) &&
                 all(native_local < u.smooth_native_half_size) ? 1.0 : 0.0;
  return mix(native, coverage, u.smooth_effect);
}

struct SmoothCursorVertexOut { float4 position [[position]]; };
vertex SmoothCursorVertexOut smooth_cursor_vertex(uint vid [[vertex_id]], constant Uniforms& u [[buffer(1)]]) {
  float2 lo = u.smooth_bounds_min;
  float2 hi = u.smooth_bounds_max;
  float2 uv = float2((vid << 1) & 2, vid & 2);
  // Cursor bounds are already in screen pixels (including grid padding).
  // The cell projection would add padding again and clip the top/left of
  // the coverage field against this triangle. Map screen pixels directly.
  float2 position = (lo + uv * (hi - lo)) / u.screen_size;
  return { float4(position.x * 2 - 1, 1 - position.y * 2, 0, 1) };
}
fragment float4 smooth_cursor_fragment(SmoothCursorVertexOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
  float4 color = load_color(u.smooth_color, u.use_display_p3, true);
  if (!u.use_linear_blending) color = unlinearize(color);
  return color * smooth_cursor_coverage(in.position.xy - u.target_origin, u);
}

struct CellTextVertexOut {
  float4 position [[position]];
  uint8_t atlas [[flat]];
  float4 color [[flat]];
  float4 bg_color [[flat]];
  float2 tex_coord;
  bool cursor_glyph [[flat]];
  bool cursor_cell [[flat]];
  float4 scroll_clip [[flat]];
};

vertex CellTextVertexOut cell_text_vertex(
  uint vid [[vertex_id]],
  CellTextVertexIn in [[stage_in]],
  constant Uniforms& uniforms [[buffer(1)]],
  constant uchar4 *bg_colors [[buffer(2)]]
) {
  // Convert the grid x, y into world space x, y by accounting for cell size
  float2 cell_pos = uniforms.cell_size * float2(in.grid_pos);

  // We use a triangle strip with 4 vertices to render quads,
  // so we determine which corner of the cell this vertex is in
  // based on the vertex ID.
  //
  //   0 --> 1
  //   |   .'|
  //   |  /  |
  //   | L   |
  //   2 --> 3
  //
  // 0 = top-left  (0, 0)
  // 1 = top-right (1, 0)
  // 2 = bot-left  (0, 1)
  // 3 = bot-right (1, 1)
  float2 corner;
  corner.x = float(vid == 1 || vid == 3);
  corner.y = float(vid == 2 || vid == 3);

  CellTextVertexOut out;
  out.atlas = in.atlas;
  out.cursor_glyph = (in.bools & IS_CURSOR_GLYPH) != 0;
  out.scroll_clip = float4(0, 0, uniforms.screen_size);
  if (uniforms.scroll_mode == 2 && !out.cursor_glyph) {
    float2 center = (float2(in.grid_pos) + 0.5) * uniforms.cell_size + uniforms.grid_padding.wx;
    for (uint i = 0; i < uniforms.scroll_count; i++) {
      if (scroll_contains(center, uniforms.scroll_rects[i])) {
        cell_pos.y += uniforms.scroll_offsets[i].x;
        out.scroll_clip = uniforms.scroll_rects[i];
        break;
      }
    }
  }

  //              === Grid Cell ===
  //      +X
  // 0,0--...->
  //   |
  //   . offset.x = bearings.x
  // +Y.               .|.
  //   .               | |
  //   |   cell_pos -> +-------+   _.
  //   v             ._|       |_. _|- offset.y = cell_size.y - bearings.y
  //                 | | .###. | |
  //                 | | #...# | |
  //   glyph_size.y -+ | ##### | |
  //                 | | #.... | +- bearings.y
  //                 |_| .#### | |
  //                   |       |_|
  //                   +-------+
  //                     |_._|
  //                       |
  //                  glyph_size.x
  //
  // In order to get the top left of the glyph, we compute an offset based on
  // the bearings. The Y bearing is the distance from the bottom of the cell
  // to the top of the glyph, so we subtract it from the cell height to get
  // the y offset. The X bearing is the distance from the left of the cell
  // to the left of the glyph, so it works as the x offset directly.

  float2 size = float2(in.glyph_size);
  float2 offset = float2(in.bearings);

  offset.y = uniforms.cell_size.y - offset.y;

  // Calculate the final position of the cell which uses our glyph size
  // and glyph offset to create the correct bounding box for the glyph.
  cell_pos = cell_pos + size * corner + offset;
  out.position =
      uniforms.projection_matrix * float4(cell_pos.x, cell_pos.y, 0.0f, 1.0f);

  // Calculate the texture coordinate in pixels. This is NOT normalized
  // (between 0.0 and 1.0), and does not need to be, since the texture will
  // be sampled with pixel coordinate mode.
  out.tex_coord = float2(in.glyph_pos) + float2(in.glyph_size) * corner;

  // Get our color. We always fetch a linearized version to
  // make it easier to handle minimum contrast calculations.
  out.color = load_color(
    in.color,
    uniforms.use_display_p3,
    true
  );

  // Get the BG color
  out.bg_color = load_color(
    bg_colors[in.grid_pos.y * uniforms.grid_size.x + in.grid_pos.x],
    uniforms.use_display_p3,
    true
  );
  // Blend it with the global bg color
  float4 global_bg = load_color(
    uniforms.bg_color,
    uniforms.use_display_p3,
    true
  );
  out.bg_color += global_bg * (1.0 - out.bg_color.a);

  // If we have a minimum contrast, we need to check if we need to
  // change the color of the text to ensure it has enough contrast
  // with the background.
  if (uniforms.min_contrast > 1.0f && (in.bools & NO_MIN_CONTRAST) == 0) {
    // Ensure our minimum contrast
    out.color = contrasted_color(uniforms.min_contrast, out.color, out.bg_color);
  }

  // Check if current position is under cursor (including wide cursor)
  bool is_cursor_pos = (
      in.grid_pos.x == uniforms.cursor_pos.x ||
      uniforms.cursor_wide &&
        in.grid_pos.x == uniforms.cursor_pos.x + 1
    ) && in.grid_pos.y == uniforms.cursor_pos.y;

  // If this cell is the cursor cell, but we're not processing
  // the cursor glyph itself, then we need to change the color.
  out.cursor_cell = is_cursor_pos;
  if (uniforms.scroll_mode != 1 && uniforms.smooth_effect == 0 && (in.bools & IS_CURSOR_GLYPH) == 0 && is_cursor_pos) {
    out.color = load_color(
      uniforms.cursor_color,
      uniforms.use_display_p3,
      true
    );
  }

  // The animated cursor is drawn separately. Suppress the
  // static cursor glyph without changing the underlying cell data.
  if ((uniforms.smooth_effect > 0 || uniforms.scroll_mode == 1) && (in.bools & IS_CURSOR_GLYPH) != 0)
    out.position = float4(-2, -2, 0, 1);

  return out;
}

fragment float4 cell_text_fragment(
  CellTextVertexOut in [[stage_in]],
  texture2d<float> textureGrayscale [[texture(0)]],
  texture2d<float> textureColor [[texture(1)]],
  constant Uniforms& uniforms [[buffer(1)]]
) {
  const bool smooth_block = uniforms.scroll_mode != 1 && uniforms.smooth_effect > 0 && uniforms.smooth_block != 0;
  const float coverage = smooth_block ? smooth_cursor_coverage(in.position.xy - uniforms.target_origin, uniforms) : 0;
  if (uniforms.scroll_mode == 2 && !in.cursor_glyph) {
    if (!scroll_contains(in.position.xy - uniforms.target_origin, in.scroll_clip)) discard_fragment();
    if (uniforms.smooth_effect > 0) {
      if (coverage == 0)
        discard_fragment();
    } else if (!in.cursor_cell) discard_fragment();
  }
  constexpr sampler textureSampler(
    coord::pixel,
    address::clamp_to_edge,
    filter::nearest
  );

  switch (in.atlas) {
    default:
    case ATLAS_GRAYSCALE: {
      // Our input color is always linear.
      float4 color = in.color;
      if (smooth_block) {
        float4 cursor_text = load_color(uniforms.cursor_color, uniforms.use_display_p3, true);
        color = mix(color, cursor_text, coverage * uniforms.smooth_block);
      }

      // If we're not doing linear blending, then we need to
      // re-apply the gamma encoding to our color manually.
      //
      // Since the alpha is premultiplied, we need to divide
      // it out before unlinearizing and re-multiply it after.
      if (!uniforms.use_linear_blending) {
        color.rgb /= color.a;
        color = unlinearize(color);
        color.rgb *= color.a;
      }

      // Fetch our alpha mask for this pixel.
      float a = textureGrayscale.sample(textureSampler, in.tex_coord).r;

      // Linear blending weight correction corrects the alpha value to
      // produce blending results which match gamma-incorrect blending.
      if (uniforms.use_linear_correction) {
        // Short explanation of how this works:
        //
        // We get the luminances of the foreground and background colors,
        // and then unlinearize them and perform blending on them. This
        // gives us our desired luminance, which we derive our new alpha
        // value from by mapping the range [bg_l, fg_l] to [0, 1], since
        // our final blend will be a linear interpolation from bg to fg.
        //
        // This yields virtually identical results for grayscale blending,
        // and very similar but non-identical results for color blending.
        float4 bg = in.bg_color;
        float fg_l = luminance(color.rgb);
        float bg_l = luminance(bg.rgb);
        // To avoid numbers going haywire, we don't apply correction
        // when the bg and fg luminances are within 0.001 of each other.
        if (abs(fg_l - bg_l) > 0.001) {
          float blend_l = linearize(unlinearize(fg_l) * a + unlinearize(bg_l) * (1.0 - a));
          a = clamp((blend_l - bg_l) / (fg_l - bg_l), 0.0, 1.0);
        }
      }

      // Multiply our whole color by the alpha mask.
      // Since we use premultiplied alpha, this is
      // the correct way to apply the mask.
      color *= a;

      return color;
    }

    case ATLAS_COLOR: {
      // For now, we assume that color glyphs
      // are already premultiplied linear colors.
      float4 color = textureColor.sample(textureSampler, in.tex_coord);

      // If we're doing linear blending, we can return this right away.
      if (uniforms.use_linear_blending) {
        return color;
      }

      // Otherwise we need to unlinearize the color. Since the alpha is
      // premultiplied, we need to divide it out before unlinearizing.
      color.rgb /= color.a;
      color = unlinearize(color);
      color.rgb *= color.a;

      return color;
    }
  }
}
//-------------------------------------------------------------------
// Image Shader
//-------------------------------------------------------------------
#pragma mark - Image Shader

struct ImageVertexIn {
  // The grid coordinates (x, y) where x < columns and y < rows where
  // the image will be rendered. It will be rendered from the top left.
  float2 grid_pos [[attribute(0)]];

  // Offset in pixels from the top-left of the cell to make the top-left
  // corner of the image.
  float2 cell_offset [[attribute(1)]];

  // The source rectangle of the texture to sample from.
  float4 source_rect [[attribute(2)]];

  // The final width/height of the image in pixels.
  float2 dest_size [[attribute(3)]];
};

struct ImageVertexOut {
  float4 position [[position]];
  float2 tex_coord;
};

vertex ImageVertexOut image_vertex(
  uint vid [[vertex_id]],
  ImageVertexIn in [[stage_in]],
  texture2d<uint> image [[texture(0)]],
  constant Uniforms& uniforms [[buffer(1)]]
) {
  // We use a triangle strip with 4 vertices to render quads,
  // so we determine which corner of the cell this vertex is in
  // based on the vertex ID.
  //
  //   0 --> 1
  //   |   .'|
  //   |  /  |
  //   | L   |
  //   2 --> 3
  //
  // 0 = top-left  (0, 0)
  // 1 = top-right (1, 0)
  // 2 = bot-left  (0, 1)
  // 3 = bot-right (1, 1)
  float2 corner;
  corner.x = float(vid == 1 || vid == 3);
  corner.y = float(vid == 2 || vid == 3);

  // The texture coordinates start at our source x/y
  // and add the width/height depending on the corner.
  //
  // We don't need to normalize because we use pixel addressing for our sampler.
  float2 tex_coord = in.source_rect.xy;
  tex_coord += in.source_rect.zw * corner;

  ImageVertexOut out;

  // The position of our image starts at the top-left of the grid cell and
  // adds the source rect width/height components.
  float2 image_pos = (uniforms.cell_size * in.grid_pos) + in.cell_offset;
  image_pos += in.dest_size * corner;

  out.position =
      uniforms.projection_matrix * float4(image_pos.x, image_pos.y, 0.0f, 1.0f);
  out.tex_coord = tex_coord;
  return out;
}

fragment float4 image_fragment(
  ImageVertexOut in [[stage_in]],
  texture2d<float> image [[texture(0)]],
  constant Uniforms& uniforms [[buffer(1)]]
) {
  constexpr sampler textureSampler(
    coord::pixel,
    address::clamp_to_edge,
    filter::linear
  );

  float4 rgba = image.sample(textureSampler, in.tex_coord);

  if (!uniforms.use_linear_blending) {
    rgba = unlinearize(rgba);
  }

  rgba.rgb *= rgba.a;

  return rgba;
}

// Independent snapshot downsampling. Sample premultiplied pixels, preserving
// alpha; matching source/destination formats preserve the blending color space.
struct SnapshotScaleVertexOut {
  float4 position [[position]];
  float2 uv;
};
vertex SnapshotScaleVertexOut snapshot_scale_vertex(uint vid [[vertex_id]]) {
  SnapshotScaleVertexOut out;
  out.position = float4(vid == 2 ? 3.0 : -1.0, vid == 0 ? -3.0 : 1.0, 1.0, 1.0);
  out.uv = float2((out.position.x + 1.0) * 0.5, (1.0 - out.position.y) * 0.5);
  return out;
}
fragment float4 snapshot_scale_fragment(
  SnapshotScaleVertexOut in [[stage_in]], texture2d<float> source [[texture(0)]]
) {
  constexpr sampler normalized(coord::normalized, address::clamp_to_edge, filter::linear);
  return source.sample(normalized, in.uv);
}
