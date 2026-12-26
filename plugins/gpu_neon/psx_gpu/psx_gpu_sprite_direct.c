/*
 * Direct drawing of textured sprites
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public License as
 * published by the Free Software Foundation; either version 2 of
 * the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * General Public License for more details.
 */

// Unmodulated, unblended sprites without mask evaluation (most of the sprites
// in 2D games) don't need anything from the framebuffer unless there are
// transparent pixels, and most 8 pixel blocks have none. The time is mostly
// spent waiting for memory there, so instead of going through the block buffer
// draw these directly and only read the framebuffer when it's needed.
//
// All builds must use this (and not only the NEON ones) as the drawing order
// matters when a sprite is drawn over its own texture or clut.

#if defined(__ARM_NEON) || defined(__ARM_NEON__)

#include <arm_neon.h>

typedef uint16x8_t spr_vec;
typedef struct { uint8x8x2_t low, high; } spr_clut;

#define spr_load(p)         vld1q_u16(p)
#define spr_store(p, v)     vst1q_u16(p, v)
#define spr_dup(x)          vdupq_n_u16(x)
#define spr_or(a, b)        vorrq_u16(a, b)
#define spr_eqz(a)          vceqq_u16(a, vdupq_n_u16(0))
#define spr_tst(a, b)       vtstq_u16(a, b)
#define spr_sel(m, a, b)    vbslq_u16(m, a, b)

static inline force_inline int spr_any(spr_vec m)
{
  uint8x8_t n = vmovn_u16(m);
#ifdef __aarch64__
  return vget_lane_u64(vreinterpret_u64_u8(n), 0) != 0;
#else
  // gcc likes to do this through the stack otherwise
  u32 a, b;
  __asm__("vmov %0, %1, %P2" : "=r"(a), "=r"(b) : "w"(n));
  return (a | b) != 0;
#endif
}

static inline force_inline void spr_dbl(spr_vec *lo, spr_vec *hi, spr_vec a)
{
  uint16x8x2_t r = vzipq_u16(a, a);
  *lo = r.val[0];
  *hi = r.val[1];
}

static inline force_inline void spr_load_clut_4bpp(spr_clut *c, const u16 *clut)
{
  uint8x8x2_t a = vld2_u8((const u8 *)clut);
  uint8x8x2_t b = vld2_u8((const u8 *)(clut + 8));
  c->low.val[0] = a.val[0];
  c->low.val[1] = b.val[0];
  c->high.val[0] = a.val[1];
  c->high.val[1] = b.val[1];
}

static inline force_inline spr_vec spr_lookup_4bpp(const spr_clut *c, const u8 *src)
{
  uint8x8_t i = vld1_u8(src);
  uint8x8x2_t r = vzip_u8(vtbl2_u8(c->low, i), vtbl2_u8(c->high, i));
  return vreinterpretq_u16_u8(vcombine_u8(r.val[0], r.val[1]));
}

static inline force_inline spr_vec spr_from_u32x4(u32 a, u32 b, u32 c, u32 d)
{
  return vreinterpretq_u16_u64(vcombine_u64(
    vcreate_u64(a | ((u64)b << 32)), vcreate_u64(c | ((u64)d << 32))));
}

#else

typedef u16 spr_vec __attribute__((vector_size(16)));
typedef struct { u16 e[16]; } spr_clut;

static inline force_inline spr_vec spr_load(const u16 *p)
{
  spr_vec v;
  memcpy(&v, p, sizeof(v));
  return v;
}
#define spr_store(p, v)     memcpy(p, &(v), sizeof(v))
#define spr_dup(x)          ((spr_vec){ x, x, x, x, x, x, x, x })
#define spr_or(a, b)        ((a) | (b))
#define spr_eqz(a)          ((spr_vec)((a) == 0))
#define spr_tst(a, b)       ((spr_vec)(((a) & (b)) != 0))
#define spr_sel(m, a, b)    (((a) & (m)) | ((b) & ~(m)))

static inline force_inline int spr_any(spr_vec m)
{
  u64 t[2];
  memcpy(t, &m, sizeof(t));
  return (t[0] | t[1]) != 0;
}

static inline force_inline void spr_dbl(spr_vec *lo, spr_vec *hi, spr_vec a)
{
  *lo = (spr_vec){ a[0], a[0], a[1], a[1], a[2], a[2], a[3], a[3] };
  *hi = (spr_vec){ a[4], a[4], a[5], a[5], a[6], a[6], a[7], a[7] };
}

static inline force_inline void spr_load_clut_4bpp(spr_clut *c, const u16 *clut)
{
  memcpy(c->e, clut, sizeof(c->e));
}

static inline force_inline spr_vec spr_lookup_4bpp(const spr_clut *c, const u8 *src)
{
  const u16 *e = c->e;
  return (spr_vec){ e[src[0]], e[src[1]], e[src[2]], e[src[3]],
                    e[src[4]], e[src[5]], e[src[6]], e[src[7]] };
}

static inline force_inline spr_vec spr_from_u32x4(u32 a, u32 b, u32 c, u32 d)
{
  u32 t[4] = { a, b, c, d };
  spr_vec v;
  memcpy(&v, t, sizeof(v));
  return v;
}

#endif

static inline force_inline spr_vec spr_lookup_8bpp(const u16 *clut,
 const u8 *src)
{
  u32 a = ((const u32 *)src)[0], b = ((const u32 *)src)[1];
  return spr_from_u32x4(
    clut[a & 0xFF]         | ((u32)clut[(a >> 8) & 0xFF] << 16),
    clut[(a >> 16) & 0xFF] | ((u32)clut[a >> 24] << 16),
    clut[b & 0xFF]         | ((u32)clut[(b >> 8) & 0xFF] << 16),
    clut[(b >> 16) & 0xFF] | ((u32)clut[b >> 24] << 16));
}

// 8 texels, mask is ~0 for pixels that must be kept
static inline force_inline void spr_draw_8(u16 *fb, spr_vec pixels, spr_vec mask,
 spr_vec msb, u32 is_2x)
{
  pixels = spr_or(pixels, msb);

  if (is_2x)
  {
    spr_vec p0, p1, m0, m1;
    spr_dbl(&p0, &p1, pixels);
    if (spr_any(mask))
    {
      spr_vec a0, a1, b0, b1;
      spr_dbl(&m0, &m1, mask);
      a0 = spr_sel(m0, spr_load(fb), p0);
      a1 = spr_sel(m1, spr_load(fb + 8), p1);
      b0 = spr_sel(m0, spr_load(fb + 1024), p0);
      b1 = spr_sel(m1, spr_load(fb + 1024 + 8), p1);
      spr_store(fb, a0);
      spr_store(fb + 8, a1);
      spr_store(fb + 1024, b0);
      spr_store(fb + 1024 + 8, b1);
      return;
    }
    spr_store(fb, p0);
    spr_store(fb + 8, p1);
    spr_store(fb + 1024, p0);
    spr_store(fb + 1024 + 8, p1);
  }
  else
  {
    if (spr_any(mask))
      pixels = spr_sel(mask, spr_load(fb), pixels);
    spr_store(fb, pixels);
  }
}

static inline force_inline void spr_draw_16(u16 *fb, spr_vec p0, spr_vec p1,
 spr_vec msb, u32 is_2x)
{
  spr_vec m0 = spr_eqz(p0), m1 = spr_eqz(p1);

  if (is_2x)
  {
    spr_draw_8(fb, p0, m0, msb, 1);
    spr_draw_8(fb + 16, p1, m1, msb, 1);
    return;
  }

  p0 = spr_or(p0, msb);
  p1 = spr_or(p1, msb);
  if (spr_any(spr_or(m0, m1)))
  {
    p0 = spr_sel(m0, spr_load(fb), p0);
    p1 = spr_sel(m1, spr_load(fb + 8), p1);
  }
  spr_store(fb, p0);
  spr_store(fb + 8, p1);
}

static inline force_inline spr_vec spr_edge_mask(u32 bits)
{
  static const u16 bit[8] = { 1, 2, 4, 8, 16, 32, 64, 128 };
  return spr_tst(spr_dup(bits), spr_load(bit));
}

// how many rows ahead to prefetch, picked on Cortex-A53
#define SPR_PREFETCH_ROWS 2

#define spr_prefetch_fb(fb, pitch, is_2x) do {                                 \
  __builtin_prefetch((fb) + (pitch) * SPR_PREFETCH_ROWS);                      \
  if (is_2x)                                                                   \
    __builtin_prefetch((fb) + (pitch) * SPR_PREFETCH_ROWS + 1024);             \
} while (0)

// 4bpp and 8bpp, which come from the texture caches that are made of 16x16
// tiles, so this goes in columns of 16 texels.
// x, y are output coordinates, the rest is in texels.
static inline force_inline void draw_sprite_tiled(psx_gpu_struct *psx_gpu,
 s32 x, s32 y, u32 u, u32 v, u32 width, u32 height, u32 pitch, u32 v_step,
 u32 is_8bpp, u32 is_2x)
{
  const u8 *texture_page_ptr = psx_gpu->texture_page_ptr;
  const u16 *clut = psx_gpu->clut_ptr;
  u32 mask_w = psx_gpu->texture_mask_width;
  u32 mask_h = psx_gpu->texture_mask_height;
  u32 left = u & 15, right = left + width;
  u16 *fb_column = psx_gpu->vram_out_ptr + y * 1024 + x - (s32)(left << is_2x);
  u32 mask_bits = (1u << left) - 1;
  spr_vec msb = spr_dup(psx_gpu->mask_msb);
  spr_clut clut4;

  if (!is_8bpp)
    spr_load_clut_4bpp(&clut4, clut);

  #define tile_offset(u_) \
    ((((u_) & mask_w & 0xF0) << 4) + ((u_) & mask_w & 8))
  #define row_offset(v_) \
    ((((v_) & mask_h & 0xF0) << 8) + (((v_) & mask_h & 0xF) << 4))
  #define fetch(src) \
    (is_8bpp ? spr_lookup_8bpp(clut, src) : spr_lookup_4bpp(&clut4, src))

  for (u &= ~15; ; u += 16)
  {
    const u8 *tile_a = texture_page_ptr + tile_offset(u);
    const u8 *tile_b = texture_page_ptr + tile_offset(u + 8);
    u16 *fb = fb_column;
    u32 rows = height, tv = v;
    const u8 *tile;

    if (right < 16)
      mask_bits |= (0xFFFF << right) & 0xFFFF;

    // most sprites are 16x16, so don't bother with tiles further down
    tile = tile_a + (row_offset(tv) & ~0xF0);
    __builtin_prefetch(tile);
    __builtin_prefetch(tile + 64);
    __builtin_prefetch(tile + 128);
    __builtin_prefetch(tile + 192);

    if (likely(mask_bits == 0))
    {
      do
      {
        u32 offset = row_offset(tv);
        spr_vec a = fetch(tile_a + offset);
        spr_vec b = fetch(tile_b + offset);
        spr_prefetch_fb(fb, pitch, is_2x);
        spr_draw_16(fb, a, b, msb, is_2x);
        fb += pitch;
        tv += v_step;
      }
      while (--rows);
    }
    else
    {
      u32 bits_a = mask_bits & 0xFF, bits_b = mask_bits >> 8;
      spr_vec mask_a = spr_edge_mask(bits_a);
      spr_vec mask_b = spr_edge_mask(bits_b);
      do
      {
        u32 offset = row_offset(tv);
        spr_prefetch_fb(fb, pitch, is_2x);
        if (bits_a != 0xFF)
        {
          spr_vec a = fetch(tile_a + offset);
          spr_draw_8(fb, a, spr_or(spr_eqz(a), mask_a), msb, is_2x);
        }
        if (bits_b != 0xFF)
        {
          spr_vec b = fetch(tile_b + offset);
          spr_draw_8(fb + (8 << is_2x), b, spr_or(spr_eqz(b), mask_b), msb,
           is_2x);
        }
        fb += pitch;
        tv += v_step;
      }
      while (--rows);
      mask_bits = 0;
    }

    if (right <= 16)
      break;
    right -= 16;
    fb_column += 16 << is_2x;
  }

  #undef tile_offset
  #undef row_offset
  #undef fetch
}

// 16bpp, directly from vram, row by row
static inline force_inline void draw_sprite_16bpp(psx_gpu_struct *psx_gpu,
 s32 x, s32 y, u32 u, u32 v, u32 width, u32 height, u32 pitch, u32 v_step,
 u32 is_2x)
{
  const u16 *texture_page_ptr = psx_gpu->texture_page_ptr;
  u32 mask_w = psx_gpu->texture_mask_width;
  u32 mask_h = psx_gpu->texture_mask_height;
  u32 left = u & 7, right = (left + width) & 7;
  u16 *fb_row = psx_gpu->vram_out_ptr + y * 1024 + x - (s32)(left << is_2x);
  u32 blocks = (left + width + 7) / 8;
  u32 left_bits = (1u << left) - 1, right_bits = right ? 0xFFu << right : 0;
  spr_vec msb = spr_dup(psx_gpu->mask_msb);
  spr_vec left_mask, right_mask;

  if (blocks == 1)
  {
    left_bits |= right_bits;
    right_bits = 0;
  }
  left_mask = spr_edge_mask(left_bits);
  right_mask = spr_edge_mask(right_bits);
  blocks -= !!left_bits + !!right_bits;
  u &= ~7;

  do
  {
    const u16 *row = texture_page_ptr + (v & mask_h) * 1024;
    u16 *fb = fb_row;
    u32 i, tu = u;

    #define prefetch() do {                                                    \
      spr_prefetch_fb(fb, pitch, is_2x);                                       \
      __builtin_prefetch(row + (tu & mask_w) + 1024 * SPR_PREFETCH_ROWS);      \
    } while (0)

    if (left_bits)
    {
      spr_vec a = spr_load(row + (tu & mask_w));
      prefetch();
      spr_draw_8(fb, a, spr_or(spr_eqz(a), left_mask), msb, is_2x);
      fb += 8 << is_2x;
      tu += 8;
    }
    for (i = blocks; i >= 2; i -= 2)
    {
      spr_vec a = spr_load(row + (tu & mask_w));
      spr_vec b = spr_load(row + ((tu + 8) & mask_w));
      prefetch();
      spr_draw_16(fb, a, b, msb, is_2x);
      fb += 16 << is_2x;
      tu += 16;
    }
    if (i)
    {
      spr_vec a = spr_load(row + (tu & mask_w));
      prefetch();
      spr_draw_8(fb, a, spr_eqz(a), msb, is_2x);
      fb += 8 << is_2x;
      tu += 8;
    }
    if (right_bits)
    {
      spr_vec a = spr_load(row + (tu & mask_w));
      prefetch();
      spr_draw_8(fb, a, spr_or(spr_eqz(a), right_mask), msb, is_2x);
    }
    #undef prefetch

    v += v_step;
    fb_row += pitch;
  }
  while (--height);
}

typedef void (draw_sprite_direct_type)(psx_gpu_struct *psx_gpu, s32 x, s32 y,
 u32 u, u32 v, u32 width, u32 height, u32 pitch, u32 v_step);

#define draw_sprite_direct_builder(suffix, is_2x)                              \
static noinline void draw_sprite_direct_4bpp##suffix(psx_gpu_struct *psx_gpu,  \
 s32 x, s32 y, u32 u, u32 v, u32 width, u32 height, u32 pitch, u32 v_step)     \
{                                                                              \
  draw_sprite_tiled(psx_gpu, x, y, u, v, width, height, pitch, v_step, 0,      \
   is_2x);                                                                     \
}                                                                              \
                                                                               \
static noinline void draw_sprite_direct_8bpp##suffix(psx_gpu_struct *psx_gpu,  \
 s32 x, s32 y, u32 u, u32 v, u32 width, u32 height, u32 pitch, u32 v_step)     \
{                                                                              \
  draw_sprite_tiled(psx_gpu, x, y, u, v, width, height, pitch, v_step, 1,      \
   is_2x);                                                                     \
}                                                                              \
                                                                               \
static noinline void draw_sprite_direct_16bpp##suffix(psx_gpu_struct *psx_gpu, \
 s32 x, s32 y, u32 u, u32 v, u32 width, u32 height, u32 pitch, u32 v_step)     \
{                                                                              \
  draw_sprite_16bpp(psx_gpu, x, y, u, v, width, height, pitch, v_step, is_2x); \
}                                                                              \

draw_sprite_direct_builder(, 0)
draw_sprite_direct_builder(_2x, 1)

// Returns 0 if the sprite needs the regular path. is_2x is for 2x2 enhanced
// resolution, x and y are already scaled then.
static int render_sprite_direct(psx_gpu_struct *psx_gpu, s32 x, s32 y, u32 u,
 u32 v, u32 width, u32 height, u32 render_state, u32 is_2x)
{
  static draw_sprite_direct_type * const draw_funcs[2][4] =
  {
    { draw_sprite_direct_4bpp, draw_sprite_direct_8bpp,
      draw_sprite_direct_16bpp, draw_sprite_direct_16bpp },
    { draw_sprite_direct_4bpp_2x, draw_sprite_direct_8bpp_2x,
      draw_sprite_direct_16bpp_2x, draw_sprite_direct_16bpp_2x },
  };
  u32 mode = (render_state >> 8) & 0x3;
  u32 pitch = 1024 << is_2x, v_step = 1;

  if ((render_state & (RENDER_FLAGS_TEXTURE_MAP | RENDER_FLAGS_MODULATE_TEXELS |
        RENDER_FLAGS_BLEND | RENDER_STATE_MASK_EVALUATE)) !=
      (RENDER_FLAGS_TEXTURE_MAP | RENDER_FLAGS_MODULATE_TEXELS))
    return 0;

  if (psx_gpu->num_blocks)
    flush_render_block_buffer(psx_gpu);

  if (mode == TEXTURE_MODE_4BPP)
  {
    if (psx_gpu->current_texture_mask & psx_gpu->dirty_textures_4bpp_mask)
      update_texture_4bpp_cache(psx_gpu);
  }
  else if (mode == TEXTURE_MODE_8BPP)
  {
    if (psx_gpu->current_texture_mask & psx_gpu->dirty_textures_8bpp_mask)
      update_texture_8bpp_cache(psx_gpu);
  }

  if (unlikely((psx_gpu->render_mode & RENDER_INTERLACE_ENABLED) &&
               psx_gpu->vram_out_ptr == psx_gpu->vram_ptr))
  {
    // only the lines of the current field
    u32 odd = (psx_gpu->render_mode & RENDER_INTERLACE_ODD) ? 1 : 0;
    u32 skip = (y ^ odd) & 1;
    y += skip;
    v += skip;
    height = (height + 1 - skip) / 2;
    pitch = 2048;
    v_step = 2;
    if (height == 0)
      return 1;
  }

  draw_funcs[is_2x][mode](psx_gpu, x, y, u, v, width, height, pitch, v_step);
  return 1;
}

// vim:ts=2:sw=2:expandtab
