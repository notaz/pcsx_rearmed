/*
 * Line drawing, included from psx_gpu.c.
 *
 * In enhanced resolution modes a 1x pixel is 1 << enhancement_shift_* pixels,
 * so to keep the proportions the line is that thick along the minor axis
 * there. It's drawn as a single span for each scanline, both to go through
 * memory in order and to not blend anything twice.
 */

#ifndef min
#define min(a, b) ((a) < (b) ? (a) : (b))
#endif
#ifndef max
#define max(a, b) ((a) > (b) ? (a) : (b))
#endif

#define LINE_UNBLENDED 4

typedef struct
{
  // the 1st visible scanline
  u16 *fb_ptr;            // at x_a
  s32 fb_step;
  s32 y;
  s32 y_step;
  s32 row;                // scanlines from the start of the line
  s32 rows_end;

  s32 x_a;
  s32 delta_x;            // these are scaled
  s32 delta_y;
  s32 scale_x;
  s32 scale_y;
  s32 clip_left;          // relative to x_a
  s32 clip_right;         // same, exclusive

  // for the minor axis, or run lengths if x is the major one
  s32 value;
  s32 value_step;
  s32 error;
  s32 error_step;
  s32 error_wrap;

  // fixed point, for the 1st pixel and steps along the major axis
  s32 rgb[3];
  s32 gradient[3];
  u32 mask_msb;
  // unshaded only
  u32 color;
  u16 dithered_colors[4][4];
} line_struct;

#define line_next_value()                                                      \
  value += value_step;                                                         \
  error -= error_step;                                                         \
  if(error < 0)                                                                \
  {                                                                            \
    value++;                                                                   \
    error += error_wrap;                                                       \
  }                                                                            \

static inline force_inline u32 line_color(s32 r, s32 g, s32 b)
{
  return (r >> (FIXED_BITS + 3)) | ((g >> (FIXED_BITS + 3)) << 5) |
   ((b >> (FIXED_BITS + 3)) << 10);
}

// (written so that arm can use a single usat for the shift and clamping)
static inline force_inline u32 line_color_dithered(s32 r, s32 g, s32 b,
 s32 dither_offset)
{
  dither_offset <<= FIXED_BITS;
  r = min(max((r + dither_offset) >> (FIXED_BITS + 3), 0), 31);
  g = min(max((g + dither_offset) >> (FIXED_BITS + 3), 0), 31);
  b = min(max((b + dither_offset) >> (FIXED_BITS + 3), 0), 31);
  return r | (g << 5) | (b << 10);
}

static const s8 line_dither_table[4][4] =
{
  { -4,  0, -3,  1 },
  {  2, -2,  3, -1 },
  { -3,  1, -4,  0 },
  {  3, -1,  2, -2 },
};

// all channels at once
static inline force_inline u32 line_blend(u32 color, u32 fb, u32 blend_mode)
{
  u32 sum, carry;

  fb &= 0x7FFF;
  switch(blend_mode)
  {
    case BLEND_MODE_AVERAGE:
      return (color + fb - ((color ^ fb) & 0x0421)) >> 1;

    case BLEND_MODE_ADD_FOURTH:
      color = (color >> 2) & 0x1CE7;
      // fallthrough
    case BLEND_MODE_ADD:
      sum = color + fb;
      carry = (sum - ((color ^ fb) & 0x8421)) & 0x8420;
      return ((sum - carry) | (carry - (carry >> 5))) & 0x7FFF;

    case BLEND_MODE_SUBTRACT:
      sum = fb - color + 0x8420;
      carry = (sum - ((fb ^ color) & 0x8420)) & 0x8420;
      return (sum - carry) & (carry - (carry >> 5));
  }
  return color;
}

#define line_pixel(ptr, x)                                                     \
  if(!mask_evaluate || !(*(ptr) & 0x8000))                                     \
  {                                                                            \
    u32 pixel = color;                                                         \
    if(dithered && shaded)                                                     \
      pixel = line_color_dithered(r, g, b, dither_row[(x) & 3]);               \
    else if(dithered)                                                          \
      pixel = color_row[(x) & 3];                                              \
    if(blend_mode != LINE_UNBLENDED)                                           \
      pixel = line_blend(pixel, *(ptr), blend_mode);                           \
    *(ptr) = pixel | mask_msb;                                                 \
  }                                                                            \

// Everything after "line" is constant, so there are no checks for them left
// in the loops, see line_builder().
static inline force_inline void line_draw(const line_struct *line,
 u32 x_major, u32 shaded, u32 dithered, u32 blend_mode, u32 mask_evaluate)
{
  u16 *fb_ptr = line->fb_ptr;
  s32 fb_step = line->fb_step;
  s32 y = line->y;
  s32 y_step = line->y_step;
  s32 row = line->row;
  s32 rows_end = line->rows_end;
  s32 x_a = line->x_a;
  s32 delta_x = line->delta_x;
  s32 clip_left = line->clip_left;
  s32 clip_right = line->clip_right;
  s32 value = line->value;
  s32 value_step = line->value_step;
  s32 error = line->error;
  s32 error_step = line->error_step;
  s32 error_wrap = line->error_wrap;
  s32 gradient_r = line->gradient[0];
  s32 gradient_g = line->gradient[1];
  s32 gradient_b = line->gradient[2];
  u32 mask_msb = line->mask_msb;
  u32 color = line->color;
  const s8 *dither_row = NULL;
  const u16 *color_row = NULL;
  s32 r = 0, g = 0, b = 0;

  if(x_major)
  {
    // Bresenham by runs, each covers scale_y scanlines
    s32 delta_y = line->delta_y;
    s32 width = delta_x + line->scale_x;
    s32 thick = line->scale_y > 1;
    s32 start_prev = 0, start = 0;
    s32 i;

    for(i = 0; i < rows_end; i++)
    {
      s32 start_next = i < delta_y ? value : width;
      s32 left = thick ? start_prev : start;
      s32 right = min(start_next, clip_right);

      left = max(left, clip_left);
      start_prev = start;
      start = start_next;
      line_next_value();

      if(i < row)
        continue;

      if(left < right)
      {
        u16 *ptr = fb_ptr + left;
        u16 *ptr_end = fb_ptr + right;
        u32 x = x_a + left;

        if(shaded)
        {
          r = line->rgb[0] + gradient_r * left;
          g = line->rgb[1] + gradient_g * left;
          b = line->rgb[2] + gradient_b * left;
        }
        if(dithered && shaded)
          dither_row = line_dither_table[y & 3];
        else if(dithered)
          color_row = line->dithered_colors[y & 3];

        do
        {
          if(shaded && !dithered)
            color = line_color(r, g, b);
          line_pixel(ptr, x);
          // the position is what matters, not if anything was drawn
          if(shaded)
          {
            r += gradient_r;
            g += gradient_g;
            b += gradient_b;
          }
          if(dithered)
            x++;
          ptr++;
        }
        while(ptr != ptr_end);
      }
      fb_ptr += fb_step;
      y += y_step;
    }
  }
  else
  {
    // 1 or 2 pixels for each scanline
    u32 clip_width = clip_right - clip_left;
    s32 thick = line->scale_x > 1;

    for(; row > 0; row--, rows_end--)
    {
      line_next_value();
    }
    if(shaded)
    {
      r = line->rgb[0] + gradient_r * line->row;
      g = line->rgb[1] + gradient_g * line->row;
      b = line->rgb[2] + gradient_b * line->row;
    }

    for(; rows_end > 0; rows_end--)
    {
      s32 left = min(max(value, 0), delta_x);
      u16 *ptr = fb_ptr + left;
      u32 x = x_a + left;

      // helps Cortex-A53 a lot, no change on Cortex-A8
      if(blend_mode != LINE_UNBLENDED || mask_evaluate)
        __builtin_prefetch(ptr + fb_step * 2);

      if(shaded && dithered)
        dither_row = line_dither_table[y & 3];
      else if(shaded)
        color = line_color(r, g, b);
      else if(dithered)
        color_row = line->dithered_colors[y & 3];

      if((u32)(left - clip_left) < clip_width)
        line_pixel(ptr, x);
      if(thick && (u32)(left + 1 - clip_left) < clip_width)
        line_pixel(ptr + 1, x + 1);

      if(shaded)
      {
        r += gradient_r;
        g += gradient_g;
        b += gradient_b;
      }
      line_next_value();
      fb_ptr += fb_step;
      if(dithered)
        y += y_step;
    }
  }
}

typedef void (line_function_type)(const line_struct *line);

#define line_name(major, shading, dithering, blending, mask_evaluate)          \
  line_##major##_##shading##_##dithering##_##blending##_##mask_evaluate        \

#define line_builder(major, shading, dithering, blending, mask_evaluate,       \
 x_major, shaded, dithered, blend_mode, mask)                                  \
static void line_name(major, shading, dithering, blending, mask_evaluate)      \
 (const line_struct *line)                                                     \
{                                                                              \
  line_draw(line, x_major, shaded, dithered, blend_mode, mask);                \
}                                                                              \

#define line_builder_mask(major, shading, dithering, blending, ...)            \
  line_builder(major, shading, dithering, blending, unmasked,                  \
   __VA_ARGS__, 0)                                                             \
  line_builder(major, shading, dithering, blending, masked,                    \
   __VA_ARGS__, 1)                                                             \

#define line_builder_blend(major, shading, dithering, ...)                     \
  line_builder_mask(major, shading, dithering, average,                        \
   __VA_ARGS__, BLEND_MODE_AVERAGE)                                            \
  line_builder_mask(major, shading, dithering, add,                            \
   __VA_ARGS__, BLEND_MODE_ADD)                                                \
  line_builder_mask(major, shading, dithering, subtract,                       \
   __VA_ARGS__, BLEND_MODE_SUBTRACT)                                           \
  line_builder_mask(major, shading, dithering, add_fourth,                     \
   __VA_ARGS__, BLEND_MODE_ADD_FOURTH)                                         \
  line_builder_mask(major, shading, dithering, unblended,                      \
   __VA_ARGS__, LINE_UNBLENDED)                                                \

#define line_builder_color(major, x_major)                                     \
  line_builder_blend(major, unshaded, undithered, x_major, 0, 0)               \
  line_builder_blend(major, unshaded, dithered, x_major, 0, 1)                 \
  line_builder_blend(major, shaded, undithered, x_major, 1, 0)                 \
  line_builder_blend(major, shaded, dithered, x_major, 1, 1)                   \

line_builder_color(y_major, 0)
line_builder_color(x_major, 1)

#define line_functions_mask(major, shading, dithering, blending)               \
  { line_name(major, shading, dithering, blending, unmasked),                  \
    line_name(major, shading, dithering, blending, masked) }                   \

// in BLEND_MODE_* order
#define line_functions_blend(major, shading, dithering)                        \
  { line_functions_mask(major, shading, dithering, average),                   \
    line_functions_mask(major, shading, dithering, add),                       \
    line_functions_mask(major, shading, dithering, subtract),                  \
    line_functions_mask(major, shading, dithering, add_fourth),                \
    line_functions_mask(major, shading, dithering, unblended) }                \

#define line_functions_color(major)                                            \
  { { line_functions_blend(major, unshaded, undithered),                       \
      line_functions_blend(major, unshaded, dithered) },                       \
    { line_functions_blend(major, shaded, undithered),                         \
      line_functions_blend(major, shaded, dithered) } }                        \

// [x_major][shaded][dithered][blend_mode][mask_evaluate]
static line_function_type * const line_functions[2][2][2][5][2] =
{
  line_functions_color(y_major),
  line_functions_color(x_major)
};

// gcc likes to do line_struct writes with neon, mixed with arm accesses to
// the same memory, which stalls a lot on Cortex-A8.
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC push_options
#pragma GCC optimize("no-tree-vectorize")
#endif

// Same as int_to_fixed(delta) / divisor, with a precalculated reciprocal of
// 0xFFFFFFFF / divisor. It's exact because the args are small enough.
static inline s32 line_gradient(s32 delta, u32 reciprocal)
{
  u32 value = int_to_fixed(delta < 0 ? -delta : delta);
  value = ((u64)value * reciprocal + value) >> 32;
  return delta < 0 ? -(s32)value : (s32)value;
}

// vertexes are always in 1x coordinates
void render_line(psx_gpu_struct *psx_gpu, vertex_struct *vertexes, u32 flags,
 u32 color, int double_resolution)
{
  const vertex_struct *vertex_a = &vertexes[0];
  const vertex_struct *vertex_b = &vertexes[1];
  s32 scale_x = 1 << (double_resolution ? psx_gpu->enhancement_shift_x : 0);
  s32 scale_y = 1 << (double_resolution ? psx_gpu->enhancement_shift_y : 0);
  u32 render_state = psx_gpu->render_state_base;
  u32 shaded = (flags & RENDER_FLAGS_SHADE) != 0;
  u32 dithered = (render_state & RENDER_STATE_DITHER) != 0;
  u32 mask_evaluate = (render_state & RENDER_STATE_MASK_EVALUATE) != 0;
  u32 blend_mode = LINE_UNBLENDED;
  line_struct line;

  flush_render_block_buffer(psx_gpu);
  psx_gpu->primitive_type = PRIMITIVE_TYPE_LINE;

#ifdef PROFILE
  lines++;
#endif

  if(vertex_a->x >= vertex_b->x)
  {
    vertex_a = &vertexes[1];
    vertex_b = &vertexes[0];
  }

  s32 delta_x = vertex_b->x - vertex_a->x;
  s32 delta_y = vertex_b->y - vertex_a->y;

  if(delta_x >= 1024 || delta_y >= 512 || delta_y <= -512)
    return;

  s32 x_a = vertex_a->x * scale_x;
  s32 y = vertex_a->y * scale_y;
  s32 y_step = 1;
  s32 row, rows_end;
  if(delta_y < 0)
  {
    // go up, starting from the last scanline of the 1x pixel
    delta_y = -delta_y;
    y += scale_y - 1;
    y_step = -1;
    row = y - psx_gpu->viewport_end_y;
    rows_end = y - psx_gpu->viewport_start_y + 1;
  }
  else
  {
    row = psx_gpu->viewport_start_y - y;
    rows_end = psx_gpu->viewport_end_y - y + 1;
  }

  u32 x_major = delta_x > delta_y;
  delta_x *= scale_x;
  delta_y *= scale_y;

  // the last 1x pixel must be covered too
  row = max(row, 0);
  rows_end = min(rows_end, delta_y + scale_y);
  line.clip_left = max(psx_gpu->viewport_start_x - x_a, 0);
  line.clip_right = min(psx_gpu->viewport_end_x + 1 - x_a, delta_x + scale_x);
  if(row >= rows_end || line.clip_left >= line.clip_right)
    return;

  y += row * y_step;
  line.fb_ptr = psx_gpu->vram_out_ptr + y * 1024 + x_a;
  line.fb_step = y_step * 1024;
  line.y = y;
  line.y_step = y_step;
  line.row = row;
  line.rows_end = rows_end;
  line.x_a = x_a;
  line.delta_x = delta_x;
  line.delta_y = delta_y;
  line.scale_x = scale_x;
  line.scale_y = scale_y;

  if(flags & RENDER_FLAGS_BLEND)
    blend_mode = (render_state >> 6) & 0x3;
  line.mask_msb = psx_gpu->mask_msb;

  if(shaded)
  {
    s32 divisor = x_major ? delta_x + scale_x - 1 : delta_y + scale_y - 1;
    u32 reciprocal = 0xFFFFFFFF / (u32)max(divisor, 1);
    line.rgb[0] = fixed_center(vertex_a->r);
    line.rgb[1] = fixed_center(vertex_a->g);
    line.rgb[2] = fixed_center(vertex_a->b);
    line.gradient[0] = line_gradient(vertex_b->r - vertex_a->r, reciprocal);
    line.gradient[1] = line_gradient(vertex_b->g - vertex_a->g, reciprocal);
    line.gradient[2] = line_gradient(vertex_b->b - vertex_a->b, reciprocal);
  }
  else
  {
    s32 r = int_to_fixed(color & 0xFF);
    s32 g = int_to_fixed((color >> 8) & 0xFF);
    s32 b = int_to_fixed((color >> 16) & 0xFF);
    line.color = line_color(r, g, b);
    if(dithered)
    {
      u16 colors[8];
      s32 i, j;
      for(i = 0; i < 8; i++)
        colors[i] = line_color_dithered(r, g, b, i - 4);
      for(i = 0; i < 4; i++)
        for(j = 0; j < 4; j++)
          line.dithered_colors[i][j] = colors[line_dither_table[i][j] + 4];
    }
  }

  // Let pos be the position on the major axis and offs(pos) the 1st of
  // the pixels to cover on the minor one. The line goes through centers of
  // the 1x end pixels, so before rounding that's
  //  offs(pos) = (pos - (scale_major - 1) / 2) * delta_minor / delta_major
  // Halves are rounded up if x is the major axis, down otherwise.
  // The value for each scanline is a fraction rounded up, and the error is
  // how much was added to the numerator for that.
  line.error_wrap = delta_y * 2;
  if(x_major)
  {
    // The 1st pos where offs(pos) >= i, i = 1...:
    //  ((2 * i - 1) * delta_x + (scale_x - 1) * delta_y) / (delta_y * 2)
    line.value = line.value_step = line.error = line.error_step = 0;
    if(delta_y != 0)
    {
      s32 quotient = delta_x / delta_y;
      s32 remainder = delta_x - quotient * delta_y;
      line.value_step = quotient;
      line.error_step = remainder * 2;
      quotient += scale_x - 1;
      line.value = quotient >> 1;
      if(quotient & 1)
        remainder += delta_y;
      if(remainder != 0)
      {
        line.value++;
        line.error = delta_y * 2 - remainder;
      }
    }
  }
  else
  {
    // offs(i), i = 0..., can be -1 at the start:
    //  ((2 * i - (scale_y - 1)) * delta_x - delta_y) / (delta_y * 2)
    // delta_x / delta_y can be up to 2 when only the width is scaled
    s32 error = (scale_y - 1) * delta_x + delta_y;
    line.value = 0;
    line.value_step = 0;
    line.error_step = delta_x * 2;
    if(delta_y != 0)
    {
      while(error >= line.error_wrap)
      {
        line.value--;
        error -= line.error_wrap;
      }
      while(line.error_step >= line.error_wrap)
      {
        line.value_step++;
        line.error_step -= line.error_wrap;
      }
    }
    line.error = error;
  }

  line_functions[x_major][shaded][dithered][blend_mode][mask_evaluate]
   (&line);
}

#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC pop_options
#endif
