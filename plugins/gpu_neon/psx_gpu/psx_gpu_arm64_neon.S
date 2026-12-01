/*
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

/*
 * aarch64 port of psx_gpu_arm_neon.S
 *
 * Register usage: only caller-saved registers are used where possible
 * (x0-x17, v0-v7, v16-v31), so nothing has to be saved on entry and the
 * C callers don't need any special handling. x18 (platform register) and
 * v8-v15 are never touched. Values that have to survive calls to C code
 * (flush_render_block_buffer() etc.) are kept in x19-x28, which are saved
 * in the prologue of the few functions that make such calls.
 *
 * Note: ';' is a comment on Apple targets, so multi-statement macros are
 * done with .macro instead of the C preprocessor.
 */

#include "arm_features.h"
#include "psx_gpu.h"
#include "psx_gpu_offsets_arm64.h"

#define RENDER_INTERLACE_ENABLED                          0x1

#define psx_gpu_b_dx_offset (psx_gpu_b_block_span_offset + 4)

#define edge_data_left_x_offset                           0
#define edge_data_num_blocks_offset                       2
#define edge_data_right_mask_offset                       4
#define edge_data_y_offset                                6

#define function(name) \
  .align 4 ASM_SEPARATOR \
  FUNCTION(name):

#ifdef __MACH__
#define flush_render_block_buffer ESYM(flush_render_block_buffer)
#define update_texture_8bpp_cache ESYM(update_texture_8bpp_cache)
#endif

.text
.align 4

// x0: psx_gpu
// x1: v_a
// x2: v_b
// x3: v_c

function(compute_all_gradients)
  // First compute the triangle area reciprocal and shift. The division will
  // happen concurrently with much of the work which follows.
  ldr w12, [x0, #psx_gpu_triangle_area_offset]
  movz x4, #((62 + 1023) << 4), lsl #48     // exponent of 62 in upper half
  clz w14, w12                              // w14 = shift
  lsl w12, w12, w14                         // w12 = triangle_area_normalized
  movz w6, #((1022 + 31) << 4), lsl #16
  lsr w5, w12, #10
  add w6, w6, w12, lsr #11
  orr x5, x5, x4
  lsl w7, w12, #20
  fmov d30, x5                              // d30 = (1 << 62) + ta_n
  orr x7, x7, x6, lsl #32
  fmov d31, x7
  fdiv d30, d30, d31                        // d30 = ((1 << 62) + ta_n) / ta_n

  // ((x1 - x0) * (y2 - y1)) - ((x2 - x1) * (y1 - y0)) =
  // ( d0       *  d1      ) - ( d2       *  d3      ) =
  // ( m0                  ) - ( m1                  ) = gradient
  // Inputs are all 16-bit signed (deltas wrap at 16 bits like the arm32
  // ssub16/vsub.s16 version). The m0/m1 results are 32-bit signed, as is g.

  ldr s0, [x1]                              // uvrg0
  ldrsh w4, [x1, #8]                        // x0
  ldr s1, [x2]                              // uvrg1
  ldrsh w5, [x2, #8]                        // x1
  ldr s2, [x3]                              // uvrg2
  ldrsh w6, [x3, #8]                        // x2
  ldrsh w7, [x1, #10]                       // y0
  ldrsh w8, [x2, #10]                       // y1
  ldrsh w9, [x3, #10]                       // y2
  ldrb w10, [x1, #4]                        // b0
  ldrb w11, [x2, #4]                        // b1
  ldrb w13, [x3, #4]                        // b2

  uxtl v0.8h, v0.8b                         // v0 = { u0, v0, r0, g0 }
  uxtl v1.8h, v1.8b
  uxtl v2.8h, v2.8b
  sub w6, w6, w5                            // w6 = x2 - x1
  sub w5, w5, w4                            // w5 = x1 - x0
  sub w9, w9, w8                            // w9 = y2 - y1
  sub w8, w8, w7                            // w8 = y1 - y0
  sub w13, w13, w11                         // w13 = b2 - b1
  sub w11, w11, w10                         // w11 = b1 - b0
  sxth w6, w6
  sxth w5, w5
  sxth w9, w9
  sxth w8, w8
  and w15, w9, #0xffff
  and w16, w5, #0xffff
  orr w15, w15, w8, lsl #16
  orr w16, w16, w6, lsl #16
  sub v4.4h, v1.4h, v0.4h                   // v4 = uvrg1 - uvrg0
  orr x15, x15, x16, lsl #32
  sub v5.4h, v2.4h, v1.4h                   // v5 = uvrg2 - uvrg1
  fmov d3, x15                              // v3 = { y2-y1, y1-y0, x1-x0, x2-x1 }

  mul w16, w5, w13
  mul w17, w11, w9
  msub w2, w6, w11, w16                     // w2 = ga_by = ((x1 - x0) * (b2 - b1)) -
                                            //              ((x2 - x1) * (b1 - b0))
  msub w3, w13, w8, w17                     // w3 = ga_bx = ((b1 - b0) * (y2 - y1)) -
                                            //              ((b2 - b1) * (y1 - y0))
  smull v17.4s, v4.4h, v3.h[0]
  smlsl v17.4s, v5.4h, v3.h[1]              // v17 = ga_uvrg_x
  smull v20.4s, v5.4h, v3.h[2]
  smlsl v20.4s, v4.4h, v3.h[3]              // v20 = ga_uvrg_y

  ldr w1, [x0, #psx_gpu_uvrgb_phase_offset]
  asr w7, w3, #31                           // w7 = gs_bx
  asr w8, w2, #31                           // w8 = gs_by
  cmp w3, #0
  cneg w3, w3, lt                           // w3 = abs(ga_bx)
  cmp w2, #0
  cneg w2, w2, lt                           // w2 = abs(ga_by)
  ushr d7, d30, #22                         // v7.s[0] = triangle_reciprocal
  add w6, w1, w10, lsl #16                  // w6 = b_base
  dup v29.4s, w1                            // v29 = uvrgb_phase

  cmlt v21.4s, v17.4s, #0                   // gs_uvrg_x = ga_uvrg_x < 0
  ldrb w12, [x0, #psx_gpu_triangle_winding_offset]
  cmlt v22.4s, v20.4s, #0                   // gs_uvrg_y = ga_uvrg_y < 0
  neg w12, w12                              // w12 = -(triangle->winding)
  dup v23.4s, w12                           // w_mask = { -w, -w, -w, -w }
  sub w14, w14, #(62 - 12)                  // w14 = shift - (62 - FIXED_BITS)
  shll v28.4s, v0.4h, #16                   // uvrg_base = uvrg0 << 16
  dup v6.4s, w14                            // r_shift (low byte used by ushl)
  add v28.4s, v28.4s, v29.4s
  abs v17.4s, v17.4s                        // ga_uvrg_x = abs(ga_uvrg_x)
  fmov w9, s7                               // w9 = triangle_reciprocal
  abs v20.4s, v20.4s                        // ga_uvrg_y = abs(ga_uvrg_y)

  umull v24.2d, v17.2s, v7.s[0]
  umull2 v25.2d, v17.4s, v7.s[0]
  umull v26.2d, v20.2s, v7.s[0]
  umull2 v27.2d, v20.4s, v7.s[0]

  ushl v24.2d, v24.2d, v6.2d
  ushl v25.2d, v25.2d, v6.2d
  ushl v26.2d, v26.2d, v6.2d
  ushl v27.2d, v27.2d, v6.2d

  eor v21.16b, v21.16b, v23.16b
  xtn v17.2s, v24.2d
  eor v22.16b, v22.16b, v23.16b
  xtn v20.2s, v26.2d
  xtn2 v17.4s, v25.2d
  xtn2 v20.4s, v27.2d
  lsl w3, w3, #13
  lsl w2, w2, #13
  eor v17.16b, v17.16b, v21.16b
  eor v20.16b, v20.16b, v22.16b
  umull x3, w3, w9                          // gw_bx
  umull x2, w2, w9                          // gw_by
  sub v17.4s, v17.4s, v21.4s                // v17 = g_uvrg_x
  sub v20.4s, v20.4s, v22.4s                // v20 = g_uvrg_y
  mov w11, #13
  fmov s2, w4                               // v2.s[0] = x0
  sub w11, w11, w14                         // w11 = 63 - shift
  shl v17.4s, v17.4s, #4
  shl v20.4s, v20.4s, #4
  eor w7, w7, w12
  eor w8, w8, w12
  lsr x3, x3, x11
  lsr x2, x2, x11
  mls v28.4s, v17.4s, v2.s[0]               // uvrg_base -= g_uvrg_x * x0
  movi v16.16b, #0                          // uvrg_dx0
  add v18.4s, v17.4s, v17.4s                // uvrg_dx2
  eor w3, w3, w7
  eor w2, w2, w8
  add v19.4s, v18.4s, v17.4s                // uvrg_dx3
  sub w3, w3, w7
  sub w2, w2, w8
  lsl w3, w3, #4                            // w3 = g_bx
  lsl w2, w2, #4                            // w2 = g_by

  add x1, x0, #psx_gpu_u_block_span_offset
  str q28, [x0, #psx_gpu_uvrg_offset]
  str q17, [x0, #psx_gpu_uvrg_dx_offset]
  str q20, [x0, #psx_gpu_uvrg_dy_offset]
  // { u,v,r,g }_block_span = { 0, g, g * 2, g * 3 }
  st4 { v16.4s, v17.4s, v18.4s, v19.4s }, [x1]

  msub w6, w3, w4, w6                       // b_base -= g_bx * x0
  add w4, w3, w3
  add w5, w4, w3
  stp wzr, w3, [x0, #psx_gpu_b_block_span_offset]
  stp w4, w5, [x0, #(psx_gpu_b_block_span_offset + 8)]
  stp w6, w2, [x0, #psx_gpu_b_offset]       // b, b_dy
  ret


// Enhanced resolution version, see the comment in psx_gpu.c, must match the
// C version exactly. Same as above up to the gradient numerators, after that
// the gradients are computed with 16 fraction bits (rounded, saturated at
// 1 << 28)
// and the starting values are adjusted to sample at the pixel centres.
function(compute_all_gradients_enhanced)
  // First compute the triangle area reciprocal and shift. The division will
  // happen concurrently with much of the work which follows.
  ldr w12, [x0, #psx_gpu_triangle_area_offset]
  movz x4, #((62 + 1023) << 4), lsl #48     // exponent of 62 in upper half
  clz w14, w12                              // w14 = shift
  lsl w12, w12, w14                         // w12 = triangle_area_normalized
  movz w6, #((1022 + 31) << 4), lsl #16
  lsr w5, w12, #10
  add w6, w6, w12, lsr #11
  orr x5, x5, x4
  lsl w7, w12, #20
  fmov d30, x5                              // d30 = (1 << 62) + ta_n
  orr x7, x7, x6, lsl #32
  fmov d31, x7
  fdiv d30, d30, d31                        // d30 = ((1 << 62) + ta_n) / ta_n

  // ((x1 - x0) * (y2 - y1)) - ((x2 - x1) * (y1 - y0)) =
  // ( d0       *  d1      ) - ( d2       *  d3      ) =
  // ( m0                  ) - ( m1                  ) = gradient
  // Inputs are all 16-bit signed (deltas wrap at 16 bits like the arm32
  // ssub16/vsub.s16 version). The m0/m1 results are 32-bit signed, as is g.

  ldr s0, [x1]                              // uvrg0
  ldrsh w4, [x1, #8]                        // x0
  ldr s1, [x2]                              // uvrg1
  ldrsh w5, [x2, #8]                        // x1
  ldr s2, [x3]                              // uvrg2
  ldrsh w6, [x3, #8]                        // x2
  ldrsh w7, [x1, #10]                       // y0
  ldrsh w8, [x2, #10]                       // y1
  ldrsh w9, [x3, #10]                       // y2
  ldrb w10, [x1, #4]                        // b0
  ldrb w11, [x2, #4]                        // b1
  ldrb w13, [x3, #4]                        // b2

  uxtl v0.8h, v0.8b                         // v0 = { u0, v0, r0, g0 }
  uxtl v1.8h, v1.8b
  uxtl v2.8h, v2.8b
  sub w6, w6, w5                            // w6 = x2 - x1
  sub w5, w5, w4                            // w5 = x1 - x0
  sub w9, w9, w8                            // w9 = y2 - y1
  sub w8, w8, w7                            // w8 = y1 - y0
  sub w13, w13, w11                         // w13 = b2 - b1
  sub w11, w11, w10                         // w11 = b1 - b0
  sxth w6, w6
  sxth w5, w5
  sxth w9, w9
  sxth w8, w8
  and w15, w9, #0xffff
  and w16, w5, #0xffff
  orr w15, w15, w8, lsl #16
  orr w16, w16, w6, lsl #16
  sub v4.4h, v1.4h, v0.4h                   // v4 = uvrg1 - uvrg0
  orr x15, x15, x16, lsl #32
  sub v5.4h, v2.4h, v1.4h                   // v5 = uvrg2 - uvrg1
  fmov d3, x15                              // v3 = { y2-y1, y1-y0, x1-x0, x2-x1 }

  mul w16, w5, w13
  mul w17, w11, w9
  msub w2, w6, w11, w16                     // w2 = ga_by = ((x1 - x0) * (b2 - b1)) -
                                            //              ((x2 - x1) * (b1 - b0))
  msub w3, w13, w8, w17                     // w3 = ga_bx = ((b1 - b0) * (y2 - y1)) -
                                            //              ((b2 - b1) * (y1 - y0))
  smull v17.4s, v4.4h, v3.h[0]
  smlsl v17.4s, v5.4h, v3.h[1]              // v17 = ga_uvrg_x
  smull v20.4s, v5.4h, v3.h[2]
  smlsl v20.4s, v4.4h, v3.h[3]              // v20 = ga_uvrg_y

  ldr w1, [x0, #psx_gpu_uvrgb_phase_offset]
  ldrb w12, [x0, #psx_gpu_triangle_winding_offset]
  ldrb w15, [x0, #psx_gpu_enhancement_shift_x_offset]
  ldrb w16, [x0, #psx_gpu_enhancement_shift_y_offset]
  fmov s24, w3
  mov v24.s[1], w2                          // v24 = ga_b = { ga_bx, ga_by }
  cmlt v21.4s, v17.4s, #0                   // gs_uvrg_x = ga_uvrg_x < 0
  cmlt v22.4s, v20.4s, #0                   // gs_uvrg_y = ga_uvrg_y < 0
  cmlt v25.2s, v24.2s, #0                   // gs_b = ga_b < 0
  neg w12, w12                              // w12 = -(triangle->winding)
  dup v23.4s, w12                           // w_mask = { -w, -w, -w, -w }
  sub w14, w14, #(62 - 16)                  // w14 = shift - (62 - 16)
  dup v6.4s, w14                            // r_shift (low byte used by urshl)
  abs v17.4s, v17.4s
  abs v20.4s, v20.4s
  abs v24.2s, v24.2s
  eor v21.16b, v21.16b, v23.16b
  eor v22.16b, v22.16b, v23.16b
  eor v25.8b, v25.8b, v23.8b
  shll v28.4s, v0.4h, #16                   // uvrg_base = uvrg0 << 16
  dup v29.4s, w1                            // v29 = uvrgb_phase
  add w6, w1, w10, lsl #16                  // w6 = b_base
  neg w15, w15                              // w15 = mask_x
  neg w16, w16                              // w16 = mask_y
  add v28.4s, v28.4s, v29.4s
  movi v16.4s, #0x10, lsl #24               // v16 = gradient limit

  ushr d7, d30, #22                         // v7.s[0] = triangle_reciprocal
  umull v1.2d, v17.2s, v7.s[0]
  umull2 v2.2d, v17.4s, v7.s[0]
  umull v3.2d, v20.2s, v7.s[0]
  umull2 v4.2d, v20.4s, v7.s[0]
  umull v5.2d, v24.2s, v7.s[0]
  urshl v1.2d, v1.2d, v6.2d
  urshl v2.2d, v2.2d, v6.2d
  urshl v3.2d, v3.2d, v6.2d
  urshl v4.2d, v4.2d, v6.2d
  urshl v5.2d, v5.2d, v6.2d
  uqxtn v17.2s, v1.2d
  uqxtn v20.2s, v3.2d
  uqxtn v24.2s, v5.2d
  uqxtn2 v17.4s, v2.2d
  uqxtn2 v20.4s, v4.2d
  umin v17.4s, v17.4s, v16.4s
  umin v20.4s, v20.4s, v16.4s
  umin v24.2s, v24.2s, v16.2s
  eor v17.16b, v17.16b, v21.16b
  eor v20.16b, v20.16b, v22.16b
  eor v24.8b, v24.8b, v25.8b
  sub v17.4s, v17.4s, v21.4s                // v17 = g_uvrg_x
  sub v20.4s, v20.4s, v22.4s                // v20 = g_uvrg_y
  sub v24.2s, v24.2s, v25.2s                // v24 = g_b = { g_bx, g_by }

  // adj = clamp((g_x >> 1) & mask_x + (g_y >> 1) & mask_y, -0x7c00, 0x7c00)
  dup v26.4s, w15
  dup v27.4s, w16
  sshr v1.4s, v17.4s, #1
  sshr v2.4s, v20.4s, #1
  and v1.16b, v1.16b, v26.16b
  and v2.16b, v2.16b, v27.16b
  add v1.4s, v1.4s, v2.4s
  movi v2.4s, #0x7c, lsl #8
  neg v3.4s, v2.4s
  smin v1.4s, v1.4s, v2.4s
  smax v1.4s, v1.4s, v3.4s
  fmov s2, w4                               // v2.s[0] = x0
  sub v28.4s, v28.4s, v1.4s
  mls v28.4s, v17.4s, v2.s[0]               // uvrg_base -= g_uvrg_x * x0
  movi v16.16b, #0                          // uvrg_dx0
  add v18.4s, v17.4s, v17.4s                // uvrg_dx2
  add v19.4s, v18.4s, v17.4s                // uvrg_dx3

  mov w3, v24.s[0]                          // w3 = g_bx
  mov w2, v24.s[1]                          // w2 = g_by
  and w9, w15, w3, asr #1
  and w10, w16, w2, asr #1
  add w9, w9, w10
  mov w10, #0x7c00
  cmp w9, w10
  csel w9, w10, w9, gt
  cmn w9, w10
  csneg w9, w9, w10, ge                     // w9 = adj_b
  sub w6, w6, w9                            // b_base -= adj_b

  add x1, x0, #psx_gpu_u_block_span_offset
  str q28, [x0, #psx_gpu_uvrg_offset]
  str q17, [x0, #psx_gpu_uvrg_dx_offset]
  str q20, [x0, #psx_gpu_uvrg_dy_offset]
  // { u,v,r,g }_block_span = { 0, g, g * 2, g * 3 }
  st4 { v16.4s, v17.4s, v18.4s, v19.4s }, [x1]

  msub w6, w3, w4, w6                       // b_base -= g_bx * x0
  add w4, w3, w3
  add w5, w4, w3
  stp wzr, w3, [x0, #psx_gpu_b_block_span_offset]
  stp w4, w5, [x0, #(psx_gpu_b_block_span_offset + 8)]
  stp w6, w2, [x0, #psx_gpu_b_offset]       // b, b_dy
  ret


// setup_spans_*
//
// x0: psx_gpu, x1: v_a, x2: v_b, x3: v_c
//
// scalar registers:
//  w1 y_a, w2 y_b, w3 y_c, w4 x_a, w5 x_b, w6 x_c
//  w7 height_minor_a, w8 height_minor_b, w9 height (major)
//  x10 reciprocal_table_ptr, w11 b, w12 b_dy, w13 clip
//  x14 edge_alt (s64), w15 edge_dx_dy_alt, w16 edge_shift_alt, x17 temp
//  loop: x4 span_edge_data, x5 span_uvrg_offset, x6 span_b_offset
// vector registers:
//  setup: v0 edges_xy (2d), v1 edges_dx_dy (2s), v2 edge_shifts (2s),
//         v18 x_starts, v19 x_ends, v20-v22 temps
//  loop:  v3 left_x, v4 left_dx_dy, v5 right_x, v6 right_dx_dy,
//         v0 alternate_x, v1 alternate_dx_dy, v2,v7,v21,v22 temps,
//         v16 left_edge, v17 right_edge, v18 c_0x0007, v19 c_max_blocks,
//         v20 left_right_x_16 / v21 num_blocks / v22 span_shifts / v23 y_x4
//         (consecutive for st4), v24-v27 uvrg x4, v28 uvrg_dy,
//         v29 c_0xFFFE, v30 c_0x0004, v31 y_mid_point
//  up_down: v31 edges_xy_b, v30 { edges_dx_dy_b, edge_shifts_b } (setup)

.macro spans_add_large dst, src, imm
  add \dst, \src, #((\imm) & ~0xfff)
  add \dst, \dst, #((\imm) & 0xfff)
.endm

.macro spans_prologue
  ldrsh w4, [x1, #8]                        // x_a
  ldrsh w5, [x2, #8]                        // x_b
  ldrsh w6, [x3, #8]                        // x_c
  ldr q24, [x0, #psx_gpu_uvrg_offset]       // uvrg
  ldrsh w3, [x3, #10]                       // y_c
  ldrsh w2, [x2, #10]                       // y_b
  ldrsh w1, [x1, #10]                       // y_a
  ldr q28, [x0, #psx_gpu_uvrg_dy_offset]    // uvrg_dy
  ldr x10, [x0, #psx_gpu_reciprocal_table_ptr_offset]
.endm

.macro spans_load_b
  ldp w11, w12, [x0, #psx_gpu_b_offset]     // b, b_dy
.endm

.macro spans_prologue_b
  ldrh w17, [x0, #psx_gpu_viewport_start_x_offset]
  spans_add_large x5, x0, psx_gpu_span_uvrg_offset_offset
  dup v16.8h, w17                           // left_edge
  ldrh w17, [x0, #psx_gpu_viewport_end_x_offset]
  spans_add_large x4, x0, psx_gpu_span_edge_data_offset
  add w17, w17, #1
  spans_add_large x6, x0, psx_gpu_span_b_offset_offset
  dup v17.8h, w17                           // right_edge
  movi v18.4h, #7                           // c_0x0007
  movi v19.4h, #MAX_BLOCKS_PER_ROW
  mvni v29.4h, #1                           // c_0xFFFE
  movi v30.8h, #4                           // c_0x0004
.endm

// heights in w9
.macro spans_compute_edge_delta_x2
  ldr w17, [x10, w9, sxtw #2]
  dup v20.2s, w9                            // heights
  sub v23.2s, v19.2s, v18.2s                // widths
  dup v2.2s, w17                            // edge_shifts
  sub w17, w9, #1
  dup v21.2s, w17                           // heights_b
  ushr v22.2s, v2.2s, #10                   // height_reciprocals
  mla v21.2s, v18.2s, v20.2s
  bic v2.4h, #0xe0
  mul v1.2s, v23.2s, v22.2s                 // edges_dx_dy
  smull v0.2d, v21.2s, v22.2s               // edges_xy
.endm

.macro spans_compute_edge_delta_x3 start_c, height_a, height_b
  ldr w17, [x10, \height_a, sxtw #2]
  ldr w13, [x10, \height_b, sxtw #2]
  ldr w16, [x10, w8, sxtw #2]               // edge_shift_alt
  fmov s20, \height_a
  fmov s2, w17
  mov v20.s[1], \height_b                   // heights
  mov v2.s[1], w13                          // edge_shifts
  sub v23.2s, v19.2s, v18.2s                // widths
  sub w11, w6, \start_c                     // width_alt
  movi v21.2s, #1
  sub w12, w8, #1                           // height_b_alt
  ushr v22.2s, v2.2s, #10                   // height_reciprocals
  lsr w13, w16, #10                         // height_reciprocal_alt
  sub v21.2s, v20.2s, v21.2s                // heights_b
  madd w12, w8, \start_c, w12
  mla v21.2s, v18.2s, v20.2s
  bic v2.4h, #0xe0
  and w16, w16, #0x1f
  mul v1.2s, v23.2s, v22.2s                 // edges_dx_dy
  mul w15, w11, w13                         // edge_dx_dy_alt
  smull v0.2d, v21.2s, v22.2s               // edges_xy
  smull x14, w12, w13                       // edge_alt
.endm

// clip in w13
.macro spans_clip direction, alternate_active
  fmov s21, w13
.ifc \alternate_active, yes
  smaddl x14, w15, w13, x14
.endif
.ifc \direction, increment
  madd w11, w12, w13, w11
  mla v24.4s, v28.4s, v21.s[0]
.else
  msub w11, w12, w13, w11
  mls v24.4s, v28.4s, v21.s[0]
.endif
  smlal v0.2d, v1.2s, v21.s[0]
.endm

.macro spans_adjust_edges_alternate_no left_index, right_index
  sxtl v20.2d, v2.2s                        // edge_shifts_64
  sxtl v21.2d, v1.2s                        // edges_dx_dy_64
  sshl v0.2d, v0.2d, v20.2d
  sshl v21.2d, v21.2d, v20.2d
  dup v3.2d, v0.d[\left_index]              // left_x
  dup v5.2d, v0.d[\right_index]             // right_x
  dup v4.2d, v21.d[\left_index]             // left_dx_dy
  dup v6.2d, v21.d[\right_index]            // right_dx_dy
  add d20, d3, d4
  add d22, d5, d6
  add v4.2d, v4.2d, v4.2d
  add v6.2d, v6.2d, v6.2d
  mov v3.d[1], v20.d[0]
  mov v5.d[1], v22.d[0]
.endm

// alternate: left/right, direction: up/down
.macro spans_adjust_edges_alternate_yes left_index, right_index, alternate, direction
  spans_adjust_edges_alternate_no \left_index, \right_index
  sxtw x15, w15
  lsl x14, x14, x16                         // edge_alt <<= edge_shift_alt
  lsl x15, x15, x16                         // edge_dx_dy_alt << edge_shift_alt
  dup v31.8h, w2                            // y_mid_point
  dup v0.2d, x14                            // alternate_x
  dup v1.2d, x15                            // alternate_dx_dy
  add x14, x14, x15
.ifc \direction, up
  mov x17, #0x8000800080008000              // never less
.else
  mov x17, #0x7fff7fff7fff7fff              // never greater
.endif
  mov v0.d[1], x14
  add v1.2d, v1.2d, v1.2d
  // the half for the other side never selects
.ifc \alternate, left
  mov v31.d[1], x17
.else
  mov v31.d[0], x17
.endif
.endm

.macro spans_set_y_x4 direction
.ifc \direction, up
  movz x17, #0xffff, lsl #16
  movk x17, #0xfffe, lsl #32
  movk x17, #0xfffd, lsl #48
.else
  movz x17, #1, lsl #16
  movk x17, #2, lsl #32
  movk x17, #3, lsl #48
.endif
  dup v22.8h, w1
  dup v23.2d, x17
  add v23.8h, v23.8h, v22.8h                // y_x4 = { y, y+-1, y+-2, y+-3 } x2
.endm

// alternate: left/right/none, direction: up/down
.macro spans_set_x4 alternate, direction
.ifc \direction, up
  .set spans_op_sub, 1
.else
  .set spans_op_sub, 0
.endif
.if spans_op_sub
  sub v25.4s, v24.4s, v28.4s
.else
  add v25.4s, v24.4s, v28.4s
.endif
  add v21.2d, v3.2d, v4.2d
  add v22.2d, v5.2d, v6.2d
.if spans_op_sub
  sub v26.4s, v25.4s, v28.4s
.else
  add v26.4s, v25.4s, v28.4s
.endif
  uzp2 v2.4s, v3.4s, v21.4s                 // left_x_32
  uzp2 v7.4s, v5.4s, v22.4s                 // right_x_32
.if spans_op_sub
  sub v27.4s, v26.4s, v28.4s
.else
  add v27.4s, v26.4s, v28.4s
.endif
  add v3.2d, v21.2d, v4.2d
  add v5.2d, v22.2d, v6.2d
  st1 { v24.4s, v25.4s, v26.4s, v27.4s }, [x5], #64
  uzp1 v20.8h, v2.8h, v7.8h                 // left_right_x_16
.if spans_op_sub
  sub v24.4s, v27.4s, v28.4s
  sub w17, w11, w12
.else
  add v24.4s, v27.4s, v28.4s
  add w17, w11, w12
.endif
.ifnc \alternate, none
  add v21.2d, v0.2d, v1.2d
  uzp2 v2.4s, v0.4s, v21.4s                 // alternate_x_32
  add v0.2d, v21.2d, v1.2d
  uzp1 v7.8h, v2.8h, v2.8h                  // alternate_x_16 (both halves)
 .if spans_op_sub
  cmgt v21.8h, v31.8h, v23.8h               // alternate_select
 .else
  cmgt v21.8h, v23.8h, v31.8h
 .endif
  bit v20.16b, v7.16b, v21.16b
.endif
  stp w11, w17, [x6], #8
.if spans_op_sub
  sub w11, w17, w12
  sub w17, w11, w12
.else
  add w11, w17, w12
  add w17, w11, w12
.endif
  smax v20.8h, v20.8h, v16.8h
  stp w11, w17, [x6], #8
  smin v20.8h, v20.8h, v17.8h
.if spans_op_sub
  sub w11, w17, w12
.else
  add w11, w17, w12
.endif
  ext v21.16b, v20.16b, v20.16b, #8
  sub v21.4h, v21.4h, v20.4h                // right - left
  add v21.4h, v21.4h, v18.4h
  and v22.8b, v21.8b, v18.8b
  ushr v21.4h, v21.4h, #3
  ushl v22.4h, v29.4h, v22.4h               // span_shifts
  umin v21.4h, v21.4h, v19.4h               // num_blocks
  st4 { v20.4h, v21.4h, v22.4h, v23.4h }, [x4], #32
.if spans_op_sub
  sub v23.4s, v23.4s, v30.4s
.else
  add v23.4s, v23.4s, v30.4s
.endif
.endm

.macro spans_clamp_height reg
  mov w17, #512
  cmp \reg, w17
  csel \reg, w17, \reg, gt
.endm

.macro spans_down left_index, right_index, alternate, alternate_active
.ifc \alternate_active, yes
  smsubl x14, w15, w7, x14                  // edge_alt -= dx_dy_alt * height_minor_a
.endif
  spans_load_b
  ldrsh w17, [x0, #psx_gpu_viewport_end_y_offset]
  subs w3, w3, w17
  sub w13, w9, w3
  add w13, w13, #1
  csel w9, w13, w9, gt
  ldrsh w17, [x0, #psx_gpu_viewport_start_y_offset]
  subs w13, w17, w1                         // clip
  b.le 0f
  sub w9, w9, w13
  add w1, w1, w13
  spans_clip increment, \alternate_active
0:
  cmp w9, #0
  b.le 1f
  spans_clamp_height w9
  spans_set_y_x4 down
.ifc \alternate_active, yes
  spans_adjust_edges_alternate_yes \left_index, \right_index, \alternate, down
.else
  spans_adjust_edges_alternate_no \left_index, \right_index
.endif
  spans_prologue_b
  strh w9, [x0, #psx_gpu_num_spans_offset]
2:
  spans_set_x4 \alternate, down
  subs w9, w9, #4
  b.gt 2b
1:
  ret
.endm

.macro spans_up left_index, right_index, alternate, alternate_active
.ifc \alternate_active, yes
  smsubl x14, w15, w7, x14                  // edge_alt -= dx_dy_alt * height_minor_a
.endif
  spans_load_b
  sub w1, w1, #1
  ldrsh w17, [x0, #psx_gpu_viewport_start_y_offset]
  subs w17, w17, w3
  sub w13, w9, w17
.ifc \alternate_active, yes
  sub w9, w9, #1
.endif
  csel w9, w13, w9, gt
  ldrsh w17, [x0, #psx_gpu_viewport_end_y_offset]
  subs w13, w1, w17                         // clip
  b.le 0f
  sub w9, w9, w13
  sub w1, w1, w13
  spans_clip decrement, \alternate_active
0:
  cmp w9, #0
  b.le 1f
  spans_clamp_height w9
  spans_set_y_x4 up
  saddw v0.2d, v0.2d, v1.2s
.ifc \alternate_active, yes
  add x14, x14, w15, sxtw                   // edge_alt += edge_dx_dy_alt
  spans_adjust_edges_alternate_yes \left_index, \right_index, \alternate, up
.else
  spans_adjust_edges_alternate_no \left_index, \right_index
.endif
  sub v24.4s, v24.4s, v28.4s
  sub w11, w11, w12
  spans_prologue_b
  strh w9, [x0, #psx_gpu_num_spans_offset]
2:
  spans_set_x4 \alternate, up
  subs w9, w9, #4
  b.gt 2b
1:
  ret
.endm

// lane 0: major edge (a-c), lane 1: minor edge (a-b)
.macro spans_up_up left_index, right_index, alternate
  spans_prologue
  sub w7, w1, w2                            // height_minor_a = y_a - y_b
  sub w8, w2, w3                            // height_minor_b = y_b - y_c
  sub w9, w1, w3                            // height = y_a - y_c
  dup v18.2s, w4                            // x_starts
  fmov s19, w6
  mov v19.s[1], w5                          // x_ends = { x_c, x_b }
  spans_compute_edge_delta_x3 w5, w9, w7
  spans_up \left_index, \right_index, \alternate, yes
.endm

function(setup_spans_up_left)
  spans_up_up 1, 0, left

function(setup_spans_up_right)
  spans_up_up 0, 1, right

.macro spans_down_down left_index, right_index, alternate
  spans_prologue
  sub w7, w2, w1                            // height_minor_a = y_b - y_a
  sub w8, w3, w2                            // height_minor_b = y_c - y_b
  sub w9, w3, w1                            // height = y_c - y_a
  dup v18.2s, w4                            // x_starts
  fmov s19, w6
  mov v19.s[1], w5                          // x_ends = { x_c, x_b }
  spans_compute_edge_delta_x3 w5, w9, w7
  spans_down \left_index, \right_index, \alternate, yes
.endm

function(setup_spans_down_left)
  spans_down_down 1, 0, left

function(setup_spans_down_right)
  spans_down_down 0, 1, right

.macro spans_up_flat
  sub w9, w1, w3                            // height = y_a - y_c
  spans_compute_edge_delta_x2
  spans_up 0, 1, none, no
.endm

function(setup_spans_up_a)
  spans_prologue
  fmov s18, w4
  mov v18.s[1], w5                          // x_starts = { x_a, x_b }
  dup v19.2s, w6                            // x_ends
  spans_up_flat

function(setup_spans_up_b)
  spans_prologue
  dup v18.2s, w4                            // x_starts
  fmov s19, w5
  mov v19.s[1], w6                          // x_ends = { x_b, x_c }
  spans_up_flat

.macro spans_down_flat
  sub w9, w3, w1                            // height = y_c - y_a
  spans_compute_edge_delta_x2
  spans_down 0, 1, none, no
.endm

function(setup_spans_down_a)
  spans_prologue
  fmov s18, w4
  mov v18.s[1], w5                          // x_starts = { x_a, x_b }
  dup v19.2s, w6                            // x_ends
  spans_down_flat

function(setup_spans_down_b)
  spans_prologue
  dup v18.2s, w4                            // x_starts
  fmov s19, w5
  mov v19.s[1], w6                          // x_ends = { x_b, x_c }
  spans_down_flat

// w9 here is middle_y
.macro spans_up_down_load_edge_set_b
  mov v0.16b, v31.16b                       // edges_xy = edges_xy_b
  mov v1.16b, v30.16b                       // { edges_dx_dy_b, edge_shifts_b }
.endm

function(setup_spans_up_down)
  spans_prologue
  sub w7, w1, w2                            // height_minor_a = y_a - y_b
  sub w8, w3, w1                            // height_minor_b = y_c - y_a
  sub w9, w3, w2                            // height_major = y_c - y_b
  fmov s18, w4
  mov v18.s[1], w6                          // x_starts = { x_a, x_c }
  dup v19.2s, w5                            // x_ends
  spans_compute_edge_delta_x3 w4, w7, w9

  lsl x17, x8, #32
  fmov d20, x17                             // height_increment = { 0, height_minor_b }
  smlal v0.2d, v1.2s, v20.2s

  mov v31.16b, v0.16b
  neg v30.2s, v1.2s
  mov v31.d[0], x14                         // edges_xy_b = { edge_alt, edges_xy[1] }
  mov v30.s[0], w15                         // edges_dx_dy_b
  mov v30.s[2], w16
  mov v30.s[3], v2.s[1]                     // edge_shifts_b

  mov w9, w1                                // middle_y = y_a
  spans_load_b
  sub w1, w1, #1

  ldrsh w17, [x0, #psx_gpu_viewport_start_y_offset]
  subs w17, w17, w2
  sub w13, w7, w17
  csel w7, w13, w7, gt

  ldrsh w17, [x0, #psx_gpu_viewport_end_y_offset]
  subs w13, w1, w17                         // clip
  b.le 0f
  sub w7, w7, w13
  sub w1, w1, w13
  spans_clip decrement, no
0:
  cmp w7, #0
  b.le 3f
  spans_clamp_height w7
  spans_set_y_x4 up
  saddw v0.2d, v0.2d, v1.2s
  strh w7, [x0, #psx_gpu_num_spans_offset]
  spans_adjust_edges_alternate_no 0, 1
  sub v24.4s, v24.4s, v28.4s
  sub w11, w11, w12
  spans_up_down_load_edge_set_b
  spans_prologue_b
2:
  spans_set_x4 none, up
  subs w7, w7, #4
  b.gt 2b

  add x4, x4, w7, sxtw #3
  add x5, x5, w7, sxtw #4
  add x6, x6, w7, sxtw #2

4:
  ext v2.16b, v1.16b, v1.16b, #8            // edge_shifts = edge_shifts_b
  ldr q24, [x0, #psx_gpu_uvrg_offset]
  mov w1, w9                                // y_a = middle_y
  spans_load_b

  ldrsh w17, [x0, #psx_gpu_viewport_end_y_offset]
  subs w3, w3, w17
  sub w13, w8, w3
  add w13, w13, #1
  csel w8, w13, w8, gt

  ldrsh w17, [x0, #psx_gpu_viewport_start_y_offset]
  subs w13, w17, w1                         // clip
  b.le 0f
  sub w8, w8, w13
  add w1, w1, w13
  spans_clip increment, no
0:
  cmp w8, #0
  b.le 1f
  spans_clamp_height w8
  spans_set_y_x4 down
  spans_adjust_edges_alternate_no 0, 1

  ldrh w17, [x0, #psx_gpu_num_spans_offset]
  add w17, w17, w8
  cmp w17, #MAX_SPANS
  b.eq 5f
  strh w17, [x0, #psx_gpu_num_spans_offset]
2:
  spans_set_x4 none, down
  subs w8, w8, #4
  b.gt 2b
1:
  ret

3:
  spans_up_down_load_edge_set_b
  spans_prologue_b
  b 4b

5:
  // FIXME: overflow corner case
  sub w17, w17, w8
  and w8, w8, #~3
  add w17, w17, w8
  strh w17, [x0, #psx_gpu_num_spans_offset]
  cmp w8, #0
  b.gt 2b
  b 1b

// ---------------------------------------------------------------------------
// setup_blocks_*
//
// Common register usage for the indirect (block buffer) variants:
//  x19: psx_gpu                 (callee-saved, survives the C calls)
//  x20: span_edge_data pointer  (callee-saved, survives the C calls)
//  w1:  num_blocks              x2:  block pointer
//  x3:  span_uvrg_offset ptr    x4:  span_b_offset ptr
//  x5:  span_edge_data end      w6:  span_num_blocks
//  w7:  y                       w8:  left_x
//  x9:  fb_ptr                  w10: b
//  w11: b_dx                    w12: dither row
//  w13: dither shift            x14-x17: temporaries
//  w15: right_mask (edge block)
// Everything except x19/x20 is reloaded/recomputed after calling C code
// (flush_render_block_buffer).
//
// Interpolants are kept as 16.16 fixed point in 32bit lanes, 4 pixels per
// register: *_block holds pixels 0-3 of the current block, *_hi (= *_block +
// dx * 4) pixels 4-7. uzp2 on 16bit lanes extracts the integer parts.
// ---------------------------------------------------------------------------


// add/sub a (possibly large) constant
.macro sb_addi rd, rn, imm
.if (\imm) >= 0
 .if ((\imm) >> 12) && ((\imm) & 0xfff)
  add \rd, \rn, #(((\imm) >> 12) & 0xfff), lsl #12
  add \rd, \rd, #((\imm) & 0xfff)
 .elseif ((\imm) >> 12)
  add \rd, \rn, #(((\imm) >> 12) & 0xfff), lsl #12
 .else
  add \rd, \rn, #(\imm)
 .endif
.else
 .if ((-(\imm)) >> 12) && ((-(\imm)) & 0xfff)
  sub \rd, \rn, #(((-(\imm)) >> 12) & 0xfff), lsl #12
  sub \rd, \rd, #((-(\imm)) & 0xfff)
 .elseif ((-(\imm)) >> 12)
  sub \rd, \rn, #(((-(\imm)) >> 12) & 0xfff), lsl #12
 .else
  sub \rd, \rn, #(-(\imm))
 .endif
.endif
.endm

// x2 = &psx_gpu->blocks[w1]
.macro sb_block_ptr
  mov w14, #block_struct_size
  umaddl x2, w1, w14, x19
  add x2, x2, #psx_gpu_blocks_offset
.endm

// recompute x3, x4, x5 from x19 (psx_gpu) and x20 (span_edge_data ptr)
.macro sb_span_ptrs
  ldrh w14, [x19, #psx_gpu_num_spans_offset]
  sub x15, x20, x19
  sb_addi x5, x19, psx_gpu_span_edge_data_offset
  add x3, x19, x15, lsl #1
  add x4, x19, x15, lsr #1
  add x5, x5, x14, lsl #3
  sb_addi x3, x3, (psx_gpu_span_uvrg_offset_offset - 2 * psx_gpu_span_edge_data_offset)
  sb_addi x4, x4, (psx_gpu_span_b_offset_offset - psx_gpu_span_edge_data_offset / 2)
.endm

// common start of the span: fb_ptr, uvrg/b at left_x, dither row
// pg: psx_gpu register
// out: x9 = fb_ptr, v5 = uvrg, w10 = b (shaded), w12 = rotated dither row
.macro sb_span_start pg, shaded
  ldr x9, [\pg, #psx_gpu_vram_out_ptr_offset]
  ldr q5, [x3]
  ldr q6, [\pg, #psx_gpu_uvrg_dx_offset]
  fmov s7, w8
  and w14, w7, #3
.if \shaded
  ldr w10, [x4]
.endif
  add x9, x9, x7, lsl #11
  add x16, \pg, x14, lsl #2
  mla v5.4s, v6.4s, v7.s[0]                 // uvrg += uvrg_dx * left_x
  ldr w12, [x16, #psx_gpu_dither_table_offset]
  ubfiz w13, w8, #3, #2                     // dither_shift = (left_x & 3) * 8
  add x9, x9, x8, lsl #1
.if \shaded
  madd w10, w11, w8, w10                    // b += b_dx * left_x
.endif
  ror w12, w12, w13
.endm


// ---------------------------------------------------------------------------
// textured
//  v1: texture mask (unswizzled: u | v << 8, swizzled: u only)
//  v2: texture mask v (swizzled)
//  v4: dither offsets
//  v16/v17 u_block/u_hi, v18/v19 v, v20/v21 r, v22/v23 g, v24/v25 b
//  v26-v30: u, v, r, g, b dx * 4
//  v5, v6, v7, v0, v3: u, v, r, g, b integer parts, v31: temp

.macro sb_tex_consts shaded, swizzled
  ldr q6, [x19, #psx_gpu_uvrg_dx_offset]
  add x14, x19, #psx_gpu_texture_mask_width_offset
  ld1r { v1.8h }, [x14]                     // texture_mask_width | height << 8
.if \shaded
  ldr w11, [x19, #psx_gpu_b_dx_offset]
.endif
  shl v6.4s, v6.4s, #2
.if \swizzled
  ushr v2.8h, v1.8h, #8
  bic v1.8h, #0xff, lsl #8
.endif
  dup v26.4s, v6.s[0]
  dup v27.4s, v6.s[1]
.if \shaded
  dup v28.4s, v6.s[2]
  dup v29.4s, v6.s[3]
  lsl w14, w11, #2
  dup v30.4s, w14
.endif
.endm

.macro sb_tex_span_start shaded
  sb_span_start x19, \shaded
  ldp q17, q19, [x19, #psx_gpu_u_block_span_offset]
.if \shaded
  ldp q21, q23, [x19, #psx_gpu_r_block_span_offset]
  ldr q25, [x19, #psx_gpu_b_block_span_offset]
.endif
  dup v16.4s, v5.s[0]
  dup v18.4s, v5.s[1]
.if \shaded
  dup v20.4s, v5.s[2]
  dup v22.4s, v5.s[3]
  dup v24.4s, w10
.endif
  dup v4.2s, w12
  add v16.4s, v16.4s, v17.4s
  add v18.4s, v18.4s, v19.4s
.if \shaded
  add v20.4s, v20.4s, v21.4s
  add v22.4s, v22.4s, v23.4s
  add v24.4s, v24.4s, v25.4s
.endif
  sshll v4.8h, v4.8b, #4                    // dither_offsets
  prfm pldl1keep, [x9]
.endm

.macro sb_tex_block shaded, swizzled, edge
  add v17.4s, v16.4s, v26.4s
  add v19.4s, v18.4s, v27.4s
.if \shaded
  add v21.4s, v20.4s, v28.4s
  add v23.4s, v22.4s, v29.4s
  add v25.4s, v24.4s, v30.4s
.endif
  uzp2 v5.8h, v16.8h, v17.8h
  uzp2 v6.8h, v18.8h, v19.8h
.if \shaded
  uzp2 v7.8h, v20.8h, v21.8h
  uzp2 v0.8h, v22.8h, v23.8h
  uzp2 v3.8h, v24.8h, v25.8h
.endif
.if !\edge
  add v16.4s, v17.4s, v26.4s
  add v18.4s, v19.4s, v27.4s
 .if \shaded
  add v20.4s, v21.4s, v28.4s
  add v22.4s, v23.4s, v29.4s
  add v24.4s, v25.4s, v30.4s
 .endif
.endif
.if \swizzled
  and v5.16b, v5.16b, v1.16b                // u &= texture_mask_width
  and v6.16b, v6.16b, v2.16b                // v &= texture_mask_height
  mov v31.16b, v5.16b
  sli v5.16b, v6.16b, #4                    // u = (v << 4) | (u & 0xf)
  sri v6.16b, v31.16b, #4                   // v = (v & 0xf0) | (u >> 4)
  sli v5.8h, v6.8h, #8                      // uv = u | (v << 8)
.else
  sli v5.8h, v6.8h, #8                      // uv = u | (v << 8)
  and v5.16b, v5.16b, v1.16b
.endif
.if \shaded
  uzp1 v7.16b, v7.16b, v0.16b               // { r, g }
  xtn v3.8b, v3.8h                          // b
.endif
.if \edge
  ldr q0, [x19]                             // test_mask
  dup v31.8h, w15
  cmtst v31.8h, v31.8h, v0.8h               // draw_mask
  bic v5.16b, v5.16b, v31.16b
.endif
.if \shaded
  stp q5, q7, [x2]                          // uv, r, g
  str d3, [x2, #block_b_offset]
.else
  str q5, [x2]
.endif
.if \edge
  stp x15, x9, [x2, #block_draw_mask_bits_offset]
.else
  stp xzr, x9, [x2, #block_draw_mask_bits_offset]
.endif
  stur q4, [x2, #block_dither_offsets_offset]
  add x2, x2, #block_struct_size
.if !\edge
  add x9, x9, #16
  prfm pldl1keep, [x9]
.endif
.endm

.macro sb_tex_func shaded, swizzled
  ldrh w14, [x0, #psx_gpu_num_spans_offset]
  cbnz w14, 10f
  ret
10:
  stp x19, x20, [sp, #-32]!
  str x30, [sp, #16]
  mov x19, x0
  sb_addi x20, x0, psx_gpu_span_edge_data_offset
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  sb_tex_consts \shaded, \swizzled
  sb_span_ptrs
  sb_block_ptr

0:
  ldrh w6, [x20, #edge_data_num_blocks_offset]
  ldrh w7, [x20, #edge_data_y_offset]
  cbz w6, 1f
  ldrh w8, [x20, #edge_data_left_x_offset]
  add w1, w1, w6
  cmp w1, #MAX_BLOCKS
  b.gt 2f

3:
  sb_tex_span_start \shaded
  subs w6, w6, #1
  b.eq 5f

4:
  sb_tex_block \shaded, \swizzled, 0
  subs w6, w6, #1
  b.ne 4b

5:
  ldrh w15, [x20, #edge_data_right_mask_offset]
  sb_tex_block \shaded, \swizzled, 1

1:
  add x20, x20, #8
  add x3, x3, #16
.if \shaded
  add x4, x4, #4
.endif
  cmp x20, x5
  b.ne 0b

  strh w1, [x19, #psx_gpu_num_blocks_offset]
  ldr x30, [sp, #16]
  ldp x19, x20, [sp], #32
  ret

2:
  sub w14, w1, w6
  mov x0, x19
  strh w14, [x19, #psx_gpu_num_blocks_offset]
  bl flush_render_block_buffer
  ldrh w6, [x20, #edge_data_num_blocks_offset]
  ldrh w7, [x20, #edge_data_y_offset]
  ldrh w8, [x20, #edge_data_left_x_offset]
  mov w1, w6
  add x2, x19, #psx_gpu_blocks_offset
  sb_tex_consts \shaded, \swizzled
  sb_span_ptrs
  b 3b

.endm


function(setup_blocks_shaded_textured_dithered_swizzled_indirect)
  sb_tex_func 1, 1

function(setup_blocks_shaded_textured_dithered_unswizzled_indirect)
  sb_tex_func 1, 0

function(setup_blocks_unshaded_textured_dithered_swizzled_indirect)
  sb_tex_func 0, 1

function(setup_blocks_unshaded_textured_dithered_unswizzled_indirect)
  sb_tex_func 0, 0


// ---------------------------------------------------------------------------
// shaded untextured
//  v1: 4 (bytes)       v2: 0xf8 (bytes)       v26: 128 (bytes)
//  v27: 0 (indirect) / mask_msb (direct)
//  v4: dither offsets + 4
//  v20/v21 r_block/r_hi, v22/v23 g, v24/v25 b, v28-v30: r, g, b dx * 4
//  v7, v0, v3: r, g, b; v5, v6: temp, pixels

.macro sb_untex_consts pg, direct
  ldr d6, [\pg, #(psx_gpu_uvrg_dx_offset + 8)]
  ldr w11, [\pg, #psx_gpu_b_dx_offset]
  movi v1.16b, #4
  movi v2.16b, #0xf8
  shl v6.2s, v6.2s, #2
  lsl w14, w11, #2
  movi v26.16b, #128
.if \direct
  add x15, \pg, #psx_gpu_mask_msb_offset
  ld1r { v27.8h }, [x15]
.else
  movi v27.16b, #0
.endif
  dup v28.4s, v6.s[0]
  dup v29.4s, v6.s[1]
  dup v30.4s, w14
.endm

.macro sb_untex_span_start pg, dithered
  sb_span_start \pg, 1
  ldp q21, q23, [\pg, #psx_gpu_r_block_span_offset]
  ldr q25, [\pg, #psx_gpu_b_block_span_offset]
  dup v20.4s, v5.s[2]
  dup v22.4s, v5.s[3]
  dup v24.4s, w10
.if \dithered
  dup v4.4s, w12
.endif
  add v20.4s, v20.4s, v21.4s
  add v22.4s, v22.4s, v23.4s
  add v24.4s, v24.4s, v25.4s
.if \dithered
  add v4.16b, v4.16b, v1.16b                // dither_offsets + 4
.endif
  prfm pldl1keep, [x9]
.endm

// result: v6 = pixels
.macro sb_untex_block dithered, direct, edge
  add v21.4s, v20.4s, v28.4s
  add v23.4s, v22.4s, v29.4s
  add v25.4s, v24.4s, v30.4s
  uzp2 v7.8h, v20.8h, v21.8h
  uzp2 v0.8h, v22.8h, v23.8h
  uzp2 v3.8h, v24.8h, v25.8h
.if !\edge
  add v20.4s, v21.4s, v28.4s
  add v22.4s, v23.4s, v29.4s
  add v24.4s, v25.4s, v30.4s
.endif
  uzp1 v7.16b, v7.16b, v0.16b               // { r, g }
  xtn v3.8b, v3.8h                          // b
.if \dithered
  uqadd v7.16b, v7.16b, v4.16b
  uqadd v3.8b, v3.8b, v4.8b
  uqsub v7.16b, v7.16b, v1.16b
  uqsub v3.8b, v3.8b, v1.8b
.endif
  ushr v5.8b, v7.8b, #3                     // r >> 3
  and v7.16b, v7.16b, v2.16b
  and v3.8b, v3.8b, v2.8b
.if \direct
  uaddw v6.8h, v27.8h, v5.8b
.else
  uxtl v6.8h, v5.8b
.endif
  umlal2 v6.8h, v7.16b, v1.16b              // + (g & 0xf8) * 4
  umlal v6.8h, v3.8b, v26.8b                // + (b & 0xf8) * 128
.endm

// store the first w15 pixels of v6 to x9, where w15 = ctz(right_mask | 0x100)
.macro sb_store_partial
  tbz w15, #3, 81f
  str q6, [x9]
  b 84f
81:
  tbz w15, #2, 82f
  str d6, [x9], #8
  ext v6.16b, v6.16b, v6.16b, #8
82:
  tbz w15, #1, 83f
  str s6, [x9], #4
  ext v6.16b, v6.16b, v6.16b, #4
83:
  tbz w15, #0, 84f
  str h6, [x9]
84:
.endm

// color conversion part of sb_untex_block split into steps for interleaving
// e*, o*: even/odd gradient regs, rg, t, b, r5: temps, o: result pixels
.macro sbu_step n, dithered, direct, er, eg, eb, or, og, ob, rg, t, b, r5, o
.if \n == 1
  uzp2 v\rg\().8h, v\er\().8h, v\or\().8h
.elseif \n == 2
  uzp2 v\t\().8h, v\eg\().8h, v\og\().8h
.elseif \n == 3
  uzp2 v\b\().8h, v\eb\().8h, v\ob\().8h
.elseif \n == 4
  uzp1 v\rg\().16b, v\rg\().16b, v\t\().16b // { r, g }
.elseif \n == 5
  xtn v\b\().8b, v\b\().8h                  // b
.elseif \n == 6
.if \dithered
  uqadd v\rg\().16b, v\rg\().16b, v4.16b
.endif
.elseif \n == 7
.if \dithered
  uqadd v\b\().8b, v\b\().8b, v4.8b
.endif
.elseif \n == 8
.if \dithered
  uqsub v\rg\().16b, v\rg\().16b, v1.16b
.endif
.elseif \n == 9
.if \dithered
  uqsub v\b\().8b, v\b\().8b, v1.8b
.endif
.elseif \n == 10
  ushr v\r5\().8b, v\rg\().8b, #3           // r >> 3
.elseif \n == 11
  and v\rg\().16b, v\rg\().16b, v2.16b
.elseif \n == 12
  and v\b\().8b, v\b\().8b, v2.8b
.elseif \n == 13
.if \direct
  uaddw v\o\().8h, v27.8h, v\r5\().8b
.else
  uxtl v\o\().8h, v\r5\().8b
.endif
.elseif \n == 14
  umlal2 v\o\().8h, v\rg\().16b, v1.16b     // + (g & 0xf8) * 4
.elseif \n == 15
  umlal v\o\().8h, v\b\().8b, v26.8b        // + (b & 0xf8) * 128
.endif
.endm

#define SBU_A 20, 22, 24, 21, 23, 25, 7, 0, 3, 5, 6
#define SBU_B 8, 9, 10, 11, 12, 13, 16, 17, 18, 19, 31

.macro sbu_store_block direct, o
.if \direct
  str q\o, [x9], #16
.else
  stp q27, q\o, [x2]                        // draw_mask, pixels
  str x9, [x2, #block_fb_ptr_offset]
  add x9, x9, #16
  add x2, x2, #block_struct_size
.endif
.endm

// two non-edge blocks of a span, interleaved (uses d8-d13)
.macro sbu_pair dithered, direct
  add v21.4s, v20.4s, v28.4s                // a odd
  add v23.4s, v22.4s, v29.4s
  add v25.4s, v24.4s, v30.4s
  add v8.4s, v21.4s, v28.4s                 // b even
  add v9.4s, v23.4s, v29.4s
  add v10.4s, v25.4s, v30.4s
  sbu_step 1, \dithered, \direct, SBU_A
  sbu_step 2, \dithered, \direct, SBU_A
  sbu_step 3, \dithered, \direct, SBU_A
  add v11.4s, v8.4s, v28.4s                 // b odd
  add v12.4s, v9.4s, v29.4s
  add v13.4s, v10.4s, v30.4s
  sbu_step 4, \dithered, \direct, SBU_A
  sbu_step 5, \dithered, \direct, SBU_A
  sbu_step 1, \dithered, \direct, SBU_B
  sbu_step 2, \dithered, \direct, SBU_B
  sbu_step 3, \dithered, \direct, SBU_B
  add v20.4s, v11.4s, v28.4s                // next even
  add v22.4s, v12.4s, v29.4s
  add v24.4s, v13.4s, v30.4s
  sbu_step 4, \dithered, \direct, SBU_B
  sbu_step 5, \dithered, \direct, SBU_B
.irp n, 6,7,8,9,10,11,12,13,14,15
  sbu_step \n, \dithered, \direct, SBU_A
  sbu_step \n, \dithered, \direct, SBU_B
.endr
  sbu_store_block \direct, 6
  sbu_store_block \direct, 31
  prfm pldl1keep, [x9]
.endm

// loop over w6 (> 0) non-edge blocks of a span, pairs interleaved
.macro sbu_span_blocks dithered, direct
  tbz w6, #0, 6f
  sb_untex_block \dithered, \direct, 0
  sbu_store_block \direct, 6
  prfm pldl1keep, [x9]
  subs w6, w6, #1
  b.eq 5f
6:
  sbu_pair \dithered, \direct
  subs w6, w6, #2
  b.ne 6b
.endm

.macro sb_untex_indirect_func dithered
  ldrh w14, [x0, #psx_gpu_num_spans_offset]
  cbnz w14, 10f
  ret
10:
  stp x19, x20, [sp, #-80]!
  str x30, [sp, #16]
  stp d8, d9, [sp, #32]
  stp d10, d11, [sp, #48]
  stp d12, d13, [sp, #64]
  mov x19, x0
  sb_addi x20, x0, psx_gpu_span_edge_data_offset
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  sb_untex_consts x19, 0
  sb_span_ptrs
  sb_block_ptr

0:
  ldrh w6, [x20, #edge_data_num_blocks_offset]
  ldrh w7, [x20, #edge_data_y_offset]
  cbz w6, 1f
  ldrh w8, [x20, #edge_data_left_x_offset]
  add w1, w1, w6
  cmp w1, #MAX_BLOCKS
  b.gt 2f

3:
  sb_untex_span_start x19, \dithered
  subs w6, w6, #1
  b.eq 5f
  sbu_span_blocks \dithered, 0

5:
  ldrh w15, [x20, #edge_data_right_mask_offset]
  sb_untex_block \dithered, 0, 1
  ldr q31, [x19]                            // test_mask
  dup v0.8h, w15
  cmtst v0.8h, v0.8h, v31.8h                // draw_mask
  stp q0, q6, [x2]
  str x9, [x2, #block_fb_ptr_offset]
  add x2, x2, #block_struct_size

1:
  add x20, x20, #8
  add x3, x3, #16
  add x4, x4, #4
  cmp x20, x5
  b.ne 0b

  strh w1, [x19, #psx_gpu_num_blocks_offset]
  ldp d8, d9, [sp, #32]
  ldp d10, d11, [sp, #48]
  ldp d12, d13, [sp, #64]
  ldr x30, [sp, #16]
  ldp x19, x20, [sp], #80
  ret

2:
  sub w14, w1, w6
  mov x0, x19
  strh w14, [x19, #psx_gpu_num_blocks_offset]
  bl flush_render_block_buffer
  ldrh w6, [x20, #edge_data_num_blocks_offset]
  ldrh w7, [x20, #edge_data_y_offset]
  ldrh w8, [x20, #edge_data_left_x_offset]
  mov w1, w6
  add x2, x19, #psx_gpu_blocks_offset
  sb_untex_consts x19, 0
  sb_span_ptrs
  b 3b
.endm

// leaf function, x0 stays psx_gpu, x20 is not used (x5 = span_edge_data)
.macro sb_untex_direct_func dithered
  ldrh w1, [x0, #psx_gpu_num_spans_offset]
  cbz w1, 9f
  stp d8, d9, [sp, #-48]!
  stp d10, d11, [sp, #16]
  stp d12, d13, [sp, #32]
  sb_untex_consts x0, 1
  sb_addi x5, x0, psx_gpu_span_edge_data_offset
  sb_addi x3, x0, psx_gpu_span_uvrg_offset_offset
  sb_addi x4, x0, psx_gpu_span_b_offset_offset

0:
  ldrh w6, [x5, #edge_data_num_blocks_offset]
  ldrh w7, [x5, #edge_data_y_offset]
  cbz w6, 1f
  ldrh w8, [x5, #edge_data_left_x_offset]

  sb_untex_span_start x0, \dithered
  subs w6, w6, #1
  b.eq 5f
  sbu_span_blocks \dithered, 1

5:
  ldrh w15, [x5, #edge_data_right_mask_offset]
  sb_untex_block \dithered, 1, 1
  orr w15, w15, #0x100
  rbit w15, w15
  clz w15, w15                              // number of pixels to draw
  sb_store_partial

1:
  add x5, x5, #8
  add x3, x3, #16
  add x4, x4, #4
  subs w1, w1, #1
  b.ne 0b
  ldp d10, d11, [sp, #16]
  ldp d12, d13, [sp, #32]
  ldp d8, d9, [sp], #48
9:
  ret
.endm


function(setup_blocks_shaded_untextured_undithered_unswizzled_indirect)
  sb_untex_indirect_func 0

function(setup_blocks_shaded_untextured_dithered_unswizzled_indirect)
  sb_untex_indirect_func 1

function(setup_blocks_shaded_untextured_undithered_unswizzled_direct)
  sb_untex_direct_func 0

function(setup_blocks_shaded_untextured_dithered_unswizzled_direct)
  sb_untex_direct_func 1


// ---------------------------------------------------------------------------
// unshaded untextured

// w14 = triangle color as bgr555
.macro sb_flat_color pg
  ldr w14, [\pg, #psx_gpu_triangle_color_offset]
  ubfx w15, w14, #3, #5
  ubfx w16, w14, #11, #5
  ubfx w17, w14, #19, #5
  orr w15, w15, w16, lsl #5
  orr w14, w15, w17, lsl #10
.endm

.macro sb_flat_consts
  sb_flat_color x19
  movi v27.16b, #0
  ldr q31, [x19]                            // test_mask
  dup v6.8h, w14                            // colors
.endm

function(setup_blocks_unshaded_untextured_undithered_unswizzled_indirect)
  ldrh w14, [x0, #psx_gpu_num_spans_offset]
  cbnz w14, 10f
  ret
10:
  stp x19, x20, [sp, #-32]!
  str x30, [sp, #16]
  mov x19, x0
  sb_addi x20, x0, psx_gpu_span_edge_data_offset
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  sb_flat_consts
  sb_span_ptrs
  sb_block_ptr

0:
  ldrh w6, [x20, #edge_data_num_blocks_offset]
  ldrh w7, [x20, #edge_data_y_offset]
  cbz w6, 1f
  ldrh w8, [x20, #edge_data_left_x_offset]
  add w1, w1, w6
  cmp w1, #MAX_BLOCKS
  b.gt 2f

3:
  ldr x9, [x19, #psx_gpu_vram_out_ptr_offset]
  add x9, x9, x7, lsl #11
  add x9, x9, x8, lsl #1
  prfm pldl1keep, [x9]
  subs w6, w6, #1
  b.eq 5f

4:
  stp q27, q6, [x2]                         // draw_mask, pixels
  str x9, [x2, #block_fb_ptr_offset]
  add x9, x9, #16
  add x2, x2, #block_struct_size
  prfm pldl1keep, [x9]
  subs w6, w6, #1
  b.ne 4b

5:
  ldrh w15, [x20, #edge_data_right_mask_offset]
  dup v0.8h, w15
  cmtst v0.8h, v0.8h, v31.8h                // draw_mask
  stp q0, q6, [x2]
  str x9, [x2, #block_fb_ptr_offset]
  add x2, x2, #block_struct_size

1:
  add x20, x20, #8
  cmp x20, x5
  b.ne 0b

  strh w1, [x19, #psx_gpu_num_blocks_offset]
  ldr x30, [sp, #16]
  ldp x19, x20, [sp], #32
  ret

2:
  sub w14, w1, w6
  mov x0, x19
  strh w14, [x19, #psx_gpu_num_blocks_offset]
  bl flush_render_block_buffer
  ldrh w6, [x20, #edge_data_num_blocks_offset]
  ldrh w7, [x20, #edge_data_y_offset]
  ldrh w8, [x20, #edge_data_left_x_offset]
  mov w1, w6
  add x2, x19, #psx_gpu_blocks_offset
  sb_flat_consts
  sb_span_ptrs
  b 3b


function(setup_blocks_unshaded_untextured_undithered_unswizzled_direct)
  ldrh w1, [x0, #psx_gpu_num_spans_offset]
  cbz w1, 9f
  sb_flat_color x0
  ldrh w15, [x0, #psx_gpu_mask_msb_offset]
  ldr x6, [x0, #psx_gpu_vram_out_ptr_offset]
  sb_addi x5, x0, psx_gpu_span_edge_data_offset
  orr w14, w14, w15
  orr w14, w14, w14, lsl #16
  orr x14, x14, x14, lsl #32                // 4 pixels of color

0:
  ldrh w7, [x5, #edge_data_num_blocks_offset]
  ldrh w8, [x5, #edge_data_y_offset]
  cbz w7, 1f
  ldrh w9, [x5, #edge_data_left_x_offset]
  add x10, x6, x8, lsl #11
  add x10, x10, x9, lsl #1
  subs w7, w7, #1
  b.eq 3f

2:
  stp x14, x14, [x10], #16
  subs w7, w7, #1
  b.ne 2b

3:
  ldrb w15, [x5, #edge_data_right_mask_offset]
  orr w15, w15, #0x100
  rbit w15, w15
  clz w15, w15                              // number of pixels to draw
  tbz w15, #3, 4f
  stp x14, x14, [x10]
  b 1f
4:
  tbz w15, #2, 5f
  str x14, [x10], #8
5:
  tbz w15, #1, 6f
  str w14, [x10], #4
6:
  tbz w15, #0, 1f
  strh w14, [x10]

1:
  add x5, x5, #8
  subs w1, w1, #1
  b.ne 0b
9:
  ret

// texture_blocks_*, shade_blocks_*
//
// block_struct layout: 0: uv/texels/draw_mask (8x16), 16: r, 24: g, 32: b
// (pixels: 8x16 at 16), draw_mask_bits, fb_ptr, dither_offsets (8x16)

function(texture_blocks_untextured)
  ret


// texel addresses for the 8 uvs in w3-w6 -> x7-x10, x13-x16
.macro texture_blocks_8_addrs
  add x7, x11, w3, uxth
  add x8, x11, x3, lsr #16
  add x9, x11, w4, uxth
  add x10, x11, x4, lsr #16
  add x13, x11, w5, uxth
  add x14, x11, x5, lsr #16
  add x15, x11, w6, uxth
  add x16, x11, x6, lsr #16
.endm

// x0: psx_gpu
function(texture_blocks_4bpp)
  ldr w2, [x0, #psx_gpu_current_texture_mask_offset]
  ldr w3, [x0, #psx_gpu_dirty_textures_4bpp_mask_offset]
  tst w2, w3
  b.ne 9f

0:
  ldr x12, [x0, #psx_gpu_clut_ptr_offset]
  ldr x11, [x0, #psx_gpu_texture_page_ptr_offset]
  ldrh w2, [x0, #psx_gpu_num_blocks_offset]
  add x1, x0, #psx_gpu_blocks_offset
  ld2 { v0.16b, v1.16b }, [x12]             // v0 = clut low bytes, v1 = high
  ldp w3, w4, [x1]                          // uv_01, uv_23
  ldp w5, w6, [x1, #8]                      // uv_45, uv_67

  // the next block's uvs are loaded early (may read one block past the end)
1:
  texture_blocks_8_addrs
  ldrb w7, [x7]
  ldrb w13, [x13]
  ldrb w8, [x8]
  ldrb w14, [x14]
  ldp w3, w4, [x1, #block_struct_size]
  ldrb w9, [x9]
  ldrb w15, [x15]
  ldp w5, w6, [x1, #block_struct_size + 8]
  ldrb w10, [x10]
  orr w7, w7, w8, lsl #8
  ldrb w16, [x16]
  orr w13, w13, w14, lsl #8
  orr w7, w7, w9, lsl #16
  orr w13, w13, w15, lsl #16
  orr w7, w7, w10, lsl #24
  orr w13, w13, w16, lsl #24
  orr x7, x7, x13, lsl #32
  fmov d2, x7                               // texel indexes
  subs w2, w2, #1
  tbl v3.8b, { v0.16b }, v2.8b
  tbl v4.8b, { v1.16b }, v2.8b
  st2 { v3.8b, v4.8b }, [x1]
  add x1, x1, #block_struct_size
  b.ne 1b

  ret

9:
  stp x0, x30, [sp, #-16]!
  bl ESYM(update_texture_4bpp_cache)
  ldp x0, x30, [sp], #16
  b 0b


// x0: psx_gpu
function(texture_blocks_8bpp)
  ldr w2, [x0, #psx_gpu_current_texture_mask_offset]
  ldr w3, [x0, #psx_gpu_dirty_textures_8bpp_mask_offset]
  tst w2, w3
  b.ne 9f

0:
  ldr x12, [x0, #psx_gpu_clut_ptr_offset]
  ldr x11, [x0, #psx_gpu_texture_page_ptr_offset]
  ldrh w2, [x0, #psx_gpu_num_blocks_offset]
  add x1, x0, #psx_gpu_blocks_offset
  ldp w3, w4, [x1]                          // uv_01, uv_23
  ldp w5, w6, [x1, #8]                      // uv_45, uv_67

  // the next block's uvs are loaded early (may read one block past the end)
1:
  texture_blocks_8_addrs
  ldrb w7, [x7]
  ldrb w8, [x8]
  ldrb w9, [x9]
  ldrb w10, [x10]
  ldrb w13, [x13]
  ldrb w14, [x14]
  ldrb w15, [x15]
  ldrb w16, [x16]
  ldp w3, w4, [x1, #block_struct_size]
  ldrh w7, [x12, w7, uxtw #1]
  ldrh w8, [x12, w8, uxtw #1]
  ldrh w9, [x12, w9, uxtw #1]
  ldrh w10, [x12, w10, uxtw #1]
  ldrh w13, [x12, w13, uxtw #1]
  ldrh w14, [x12, w14, uxtw #1]
  orr w7, w7, w8, lsl #16
  ldrh w15, [x12, w15, uxtw #1]
  orr w9, w9, w10, lsl #16
  ldrh w16, [x12, w16, uxtw #1]
  orr x7, x7, x9, lsl #32
  ldp w5, w6, [x1, #block_struct_size + 8]
  orr w13, w13, w14, lsl #16
  subs w2, w2, #1
  orr w15, w15, w16, lsl #16
  orr x13, x13, x15, lsl #32
  stp x7, x13, [x1]
  add x1, x1, #block_struct_size
  b.ne 1b

  ret

9:
  stp x0, x30, [sp, #-16]!
  bl update_texture_8bpp_cache
  ldp x0, x30, [sp], #16
  b 0b


// offset = u + v * 1024
.macro texture_blocks_16bpp_offsets uv, o0, o1, t0, t1
  and \o0, \uv, #0xff
  ubfx \t0, \uv, #8, #8
  lsr \t1, \uv, #24
  ubfx \o1, \uv, #16, #8
  add \o0, \o0, \t0, lsl #10
  add \o1, \o1, \t1, lsl #10
.endm

// x0: psx_gpu
function(texture_blocks_16bpp)
  ldrh w2, [x0, #psx_gpu_num_blocks_offset]
  ldr x11, [x0, #psx_gpu_texture_page_ptr_offset]
  add x1, x0, #psx_gpu_blocks_offset

1:
  ldp w3, w4, [x1]                          // uv_01, uv_23
  ldp w5, w6, [x1, #8]                      // uv_45, uv_67
  texture_blocks_16bpp_offsets w3, w7, w8, w12, w13
  texture_blocks_16bpp_offsets w4, w9, w10, w14, w15
  ldrh w7, [x11, w7, uxtw #1]
  ldrh w8, [x11, w8, uxtw #1]
  texture_blocks_16bpp_offsets w5, w3, w4, w12, w13
  ldrh w9, [x11, w9, uxtw #1]
  ldrh w10, [x11, w10, uxtw #1]
  texture_blocks_16bpp_offsets w6, w5, w6, w14, w15
  ldrh w3, [x11, w3, uxtw #1]
  ldrh w4, [x11, w4, uxtw #1]
  orr w7, w7, w8, lsl #16
  ldrh w5, [x11, w5, uxtw #1]
  orr w9, w9, w10, lsl #16
  ldrh w6, [x11, w6, uxtw #1]
  orr x7, x7, x9, lsl #32
  orr w3, w3, w4, lsl #16
  subs w2, w2, #1
  orr w5, w5, w6, lsl #16
  orr x3, x3, x5, lsl #32
  stp x7, x3, [x1]
  add x1, x1, #block_struct_size
  b.ne 1b

  ret


// shade_blocks_*_textured_modulated_*
//
// x0: psx_gpu, w1: num_blocks, x2: block, x3: fb_ptr
// v0: 0x07, v1: 0x1F, v2: 0x8000, v3: test_mask,
// v4: texels, v5: colors_r | colors_g, v7: colors_b (low half),
// v16: draw_mask, v17: texels_r | texels_g, v19: texels_b,
// v20-v22: pixels_r/g/b, v23: pixels, v24: zero_mask,
// v26: msb_mask, v27: fb_pixels, v28: { 4 x8, 128 x8 }

// A load miss stalls the whole A53 pipeline, so framebuffer lines are
// prefetched for a block this many blocks ahead (the reads may go past
// num_blocks, which is harmless as blocks[] is larger than MAX_BLOCKS).
#ifndef FB_PREFETCH_BLOCKS
#define FB_PREFETCH_BLOCKS 4
#endif

// One block of shade_blocks_*_textured_modulated_* split into steps, so that
// two blocks can be interleaved to hide NEON latencies on in-order cores.
// p: block ptr, x: fb ptr (direct), others are v register numbers:
// t: texels, c1: r|g color, c2: b color (| draw_mask_bits when shaded),
// d: draw mask, r: texels_r|g, b: texels_b, p0-p3: pixels, z: zero mask,
// f: fb pixels
.macro smb_step n, shading, dithering, target, p, x, t, c1, c2, d, r, b, p0, p1, p2, p3, z, f
.if \n == 0
.ifc \target, direct
  ldr \x, [\p, #block_fb_ptr_offset]
.endif
.elseif \n == 1
  ldr q\t, [\p]                             // texels
.elseif \n == 2
.ifc \shading, shaded
  ldp q\c1, q\c2, [\p, #16]                 // r, g | b, draw_mask_bits
.else
  ldr h\d, [\p, #block_draw_mask_bits_offset]
.endif
.elseif \n == 3
.ifc \dithering, dithered
  ldur q\p0, [\p, #block_dither_offsets_offset]
.endif
.elseif \n == 4
.ifc \target, direct
  ldr q\f, [\x]                             // fb_pixels
.endif
.elseif \n == 5
  xtn v\r\().8b, v\t\().8h
.elseif \n == 6
  shrn v\b\().8b, v\t\().8h, #7
.elseif \n == 7
  shrn2 v\r\().16b, v\t\().8h, #5
.elseif \n == 8
.ifc \shading, shaded
  dup v\d\().8h, v\c2\().h[4]
.else
  dup v\d\().8h, v\d\().h[0]
.endif
.elseif \n == 9
  ushr v\b\().8b, v\b\().8b, #3             // texels_b
.elseif \n == 10
  and v\r\().16b, v\r\().16b, v1.16b        // texels_r | texels_g
.elseif \n == 11
.ifc \dithering, dithered
  mov v\p1\().16b, v\p0\().16b
  mov v\p2\().16b, v\p0\().16b
.endif
.elseif \n == 12
.ifc \dithering, dithered
  umlal v\p0\().8h, v\r\().8b, v\c1\().8b
.else
  umull v\p0\().8h, v\r\().8b, v\c1\().8b
.endif
.elseif \n == 13
.ifc \dithering, dithered
  umlal2 v\p1\().8h, v\r\().16b, v\c1\().16b
.else
  umull2 v\p1\().8h, v\r\().16b, v\c1\().16b
.endif
.elseif \n == 14
.ifc \dithering, dithered
  umlal v\p2\().8h, v\b\().8b, v\c2\().8b
.else
  umull v\p2\().8h, v\b\().8b, v\c2\().8b
.endif
.elseif \n == 15
  cmtst v\d\().8h, v\d\().8h, v3.8h
.elseif \n == 16
  cmeq v\z\().8h, v\t\().8h, #0
.elseif \n == 17
  and v\p3\().16b, v\t\().16b, v2.16b
.elseif \n == 18
  sqshrun v\p0\().8b, v\p0\().8h, #4
.elseif \n == 19
  sqshrun v\p1\().8b, v\p1\().8h, #4
.elseif \n == 20
  sqshrun2 v\p1\().16b, v\p2\().8h, #4
.elseif \n == 21
  orr v\d\().16b, v\d\().16b, v\z\().16b    // draw_mask |= zero_mask
.elseif \n == 22
.ifc \target, direct
  orr v\p3\().16b, v\p3\().16b, v26.16b
.endif
.elseif \n == 23
  ushr v\p0\().8b, v\p0\().8b, #3
.elseif \n == 24
  bic v\p1\().16b, v\p1\().16b, v0.16b
.elseif \n == 25
  uaddw v\p3\().8h, v\p3\().8h, v\p0\().8b
.elseif \n == 26
  umlal v\p3\().8h, v\p1\().8b, v28.8b
.elseif \n == 27
  umlal2 v\p3\().8h, v\p1\().16b, v28.16b
.elseif \n == 28
.ifc \target, direct
  bit v\p3\().16b, v\f\().16b, v\d\().16b
  str q\p3, [\x]
.else
  stp q\d, q\p3, [\p]
.endif
.endif
.endm

#define SMB_REGS_A(p) p, x3, 4, 5, 7, 16, 17, 19, 20, 21, 22, 23, 24, 27

.macro smb_one shading, dithering, target, p
.irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28
  smb_step \n, \shading, \dithering, \target, SMB_REGS_A(\p)
.endr
.endm

// block a at x2, block b at x4, fb ptrs (direct) already in x3, x5
.macro smb_two shading, dithering, target
.irp n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28
.ifc \target, direct
.if \n == 2
  ldr x9, [x2, #block_fb_ptr_offset + FB_PREFETCH_BLOCKS * block_struct_size]
.elseif \n == 6
  ldr x10, [x4, #block_fb_ptr_offset + FB_PREFETCH_BLOCKS * block_struct_size]
.elseif \n == 10
  prfm pldl1keep, [x9]
.elseif \n == 14
  prfm pldl1keep, [x10]
.endif
.endif
  smb_step \n, \shading, \dithering, \target, SMB_REGS_A(x2)
.ifc \shading, shaded
  smb_step \n, \shading, \dithering, \target, x4, x5, 8, 9, 10, 11, 12, 13, 14, 15, 18, 25, 29, 30
.else
  smb_step \n, \shading, \dithering, \target, x4, x5, 8, 5, 7, 11, 12, 13, 14, 15, 18, 25, 29, 30
.endif
.endr
.endm

.macro shade_blocks_textured_modulated_builder shading, dithering, target
function(shade_blocks_\shading\()_textured_modulated_\dithering\()_\target)
.ifc \shading, unshaded
.ifc \dithering, undithered
  // false modulation check
  ldr w2, [x0, #psx_gpu_triangle_color_offset]
  mov w3, #0x8080
  movk w3, #0x80, lsl #16
  cmp w2, w3
  b.eq shade_blocks_textured_unmodulated_\target
.endif
  ldr s5, [x0, #psx_gpu_triangle_color_offset]
  dup v6.8b, v5.b[1]
  dup v7.8b, v5.b[2]
  dup v5.8b, v5.b[0]
  mov v5.d[1], v6.d[0]
.endif
  stp d8, d9, [sp, #-64]!
  stp d10, d11, [sp, #16]
  stp d12, d13, [sp, #32]
  stp d14, d15, [sp, #48]
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  ldr q3, [x0]                              // test_mask
.ifc \target, direct
  ldrh w2, [x0, #psx_gpu_mask_msb_offset]
  dup v26.8h, w2
.endif
  add x2, x0, #psx_gpu_blocks_offset
  movi v0.16b, #0x07
  movi v1.16b, #0x1f
  movi v2.8h, #0x80, lsl #8
  movi v28.16b, #4
  movi v29.16b, #128
  mov v28.d[1], v29.d[0]

  // odd block first, then pairs
  tbz w1, #0, 2f
  smb_one \shading, \dithering, \target, x2
  add x2, x2, #block_struct_size
  subs w1, w1, #1
  b.eq 9f

2:
  add x4, x2, #block_struct_size
.ifc \target, direct
  // b's fb_pixels are loaded before a is stored, unless they overlap
  ldr x3, [x2, #block_fb_ptr_offset]
  ldr x5, [x4, #block_fb_ptr_offset]
  sub x6, x5, x3
  add x6, x6, #14
  cmp x6, #28
  b.ls 5f
.endif
  smb_two \shading, \dithering, \target
3:
  add x2, x2, #block_struct_size * 2
  subs w1, w1, #2
  b.ne 2b

9:
  ldp d10, d11, [sp, #16]
  ldp d12, d13, [sp, #32]
  ldp d14, d15, [sp, #48]
  ldp d8, d9, [sp], #64
  ret

.ifc \target, direct
5:
  smb_one \shading, \dithering, \target, x2
  smb_one \shading, \dithering, \target, x4
  b 3b
.endif
.endm

shade_blocks_textured_modulated_builder shaded, dithered, direct
shade_blocks_textured_modulated_builder shaded, undithered, direct
shade_blocks_textured_modulated_builder unshaded, dithered, direct
shade_blocks_textured_modulated_builder unshaded, undithered, direct

shade_blocks_textured_modulated_builder shaded, dithered, indirect
shade_blocks_textured_modulated_builder shaded, undithered, indirect
shade_blocks_textured_modulated_builder unshaded, dithered, indirect
shade_blocks_textured_modulated_builder unshaded, undithered, indirect


// args are register numbers
.macro sbtui_block pixels, draw_mask, zero_mask
  cmeq v\zero_mask\().8h, v\pixels\().8h, #0
  cmtst v\draw_mask\().8h, v\draw_mask\().8h, v3.8h
  orr v\draw_mask\().16b, v\draw_mask\().16b, v\zero_mask\().16b
  stp q\draw_mask, q\pixels, [x2]          // draw_mask, pixels
  add x2, x2, #block_struct_size
.endm

// x0: psx_gpu
// unrolled x2 so that the next block's loads are issued a block early
function(shade_blocks_textured_unmodulated_indirect)
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  ldr q3, [x0]                              // test_mask
  add x2, x0, #psx_gpu_blocks_offset
  mov x7, #block_struct_size
  add x6, x2, #block_draw_mask_bits_offset
  ldr q4, [x2]                              // pixels
  ld1r { v16.8h }, [x6], x7                 // draw_mask

0:
  subs w1, w1, #1
  b.eq 1f
  ldr q5, [x2, #block_struct_size]
  ld1r { v17.8h }, [x6], x7
  sbtui_block 4, 16, 24
  subs w1, w1, #1
  b.eq 2f
  ldr q4, [x2, #block_struct_size]
  ld1r { v16.8h }, [x6], x7
  sbtui_block 5, 17, 25
  b 0b

1:
  sbtui_block 4, 16, 24
  ret
2:
  sbtui_block 5, 17, 25
  ret


// x0: psx_gpu
// One block software pipeline like blend_blocks: the next block's fb pixels
// are loaded before the current block is stored, unless the fb_ptrs overlap.
function(shade_blocks_textured_unmodulated_direct)
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  add x5, x0, #psx_gpu_mask_msb_offset
  ldr q3, [x0]                              // test_mask
  ld1r { v26.8h }, [x5]                     // msb_mask
  add x2, x0, #psx_gpu_blocks_offset
  mov x7, #block_struct_size
  add x6, x2, #block_draw_mask_bits_offset

  ldr x14, [x2, #block_fb_ptr_offset]       // fb_ptr_next
  ld1r { v16.8h }, [x6], x7                 // draw_mask
  ldr q4, [x2], #block_struct_size          // pixels
  ldr q18, [x14]                            // fb_pixels_next
  cmeq v24.8h, v4.8h, #0                    // zero_mask
  cmtst v16.8h, v16.8h, v3.8h

  subs w1, w1, #1
  b.eq 1f

0:
  mov x12, x14                              // fb_ptr
  ldr x14, [x2, #block_fb_ptr_offset]
  orr v4.16b, v4.16b, v26.16b
  orr v17.16b, v16.16b, v24.16b             // draw_mask_combined
  mov v27.16b, v18.16b                      // fb_pixels
  ld1r { v16.8h }, [x6], x7
  bif v27.16b, v4.16b, v17.16b
  sub x4, x14, x12
  prfm pldl1keep, [x14, #64]
  add x4, x4, #14
  ldr q4, [x2], #block_struct_size
  cmp x4, #28
  b.ls 4f

  ldr q18, [x14]
  cmeq v24.8h, v4.8h, #0
  str q27, [x12]
  cmtst v16.8h, v16.8h, v3.8h

3:
  subs w1, w1, #1
  b.ne 0b

1:
  orr v4.16b, v4.16b, v26.16b
  orr v17.16b, v16.16b, v24.16b
  bif v18.16b, v4.16b, v17.16b
  str q18, [x14]
  ret

4:
  str q27, [x12]
  cmeq v24.8h, v4.8h, #0
  ldr q18, [x14]
  cmtst v16.8h, v16.8h, v3.8h
  b 3b


function(shade_blocks_unshaded_untextured_indirect)
  ret


// x0: psx_gpu
function(shade_blocks_unshaded_untextured_direct)
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  ldrh w5, [x0, #psx_gpu_mask_msb_offset]
  add x2, x0, #psx_gpu_blocks_offset
  dup v26.8h, w5                            // msb_mask
  ldr q4, [x2, #block_r_offset]             // pixels (same for all blocks)
  orr v4.16b, v4.16b, v26.16b

1:
  ldr x3, [x2, #block_fb_ptr_offset]
  ldr q16, [x2]                             // draw_mask
  ldr q27, [x3]                             // fb_pixels
  subs w1, w1, #1
  bif v27.16b, v4.16b, v16.16b
  str q27, [x3]
  add x2, x2, #block_struct_size
  b.ne 1b

  ret


// blend_blocks_*
//
// x0: psx_gpu
// Blocks are processed with a one block software pipeline: the framebuffer
// pixels for the next block are loaded before the current one is stored,
// unless the two fb_ptrs overlap, in which case the store goes first.

#define bb_num_blocks                            w1
#define bb_block                                 x2
#define bb_tmp                                   x3
#define bb_fb_ptr_cmp                            x4
#define bb_fb_ptr                                x12
#define bb_fb_ptr_next                           x14

#define bb_msb_mask                              v0
#define bb_draw_mask                             v1
#define bb_pixels                                v2
#define bb_fb_pixels                             v3
#define bb_blend_pixels                          v4
#define bb_pixels_no_msb                         v5
#define bb_pixels_rb                             v5
#define bb_blend_mask                            v6
#define bb_fb_pixels_no_msb                      v7
#define bb_pixels_g                              v7
#define bb_pixels_mg                             v7
#define bb_c_0x8000                              v16
#define bb_c_0x7C1F                              v16
#define bb_c_0x0421                              v17
#define bb_c_0x03E0                              v17
#define bb_fb_pixels_next                        v18
#define bb_fb_pixels_rb                          v18
#define bb_blend_pixels_next                     v19
#define bb_fb_pixels_g                           v19
#define bb_pixels_next                           v20
#define bb_draw_mask_next                        v21
#define bb_write_mask                            v22
#define bb_pixels_fourth                         v23
#define bb_fb_pixels_masked                      v24
#define bb_c_0x83E0                              v25
#define bb_c_0x1C07                              v26
#define bb_c_0x00E0                              v27

#define bb_pixels_offset                         block_r_offset

.macro bb_prologue
  add bb_tmp, x0, #psx_gpu_mask_msb_offset
  ldrh bb_num_blocks, [x0, #psx_gpu_num_blocks_offset]
  add bb_block, x0, #psx_gpu_blocks_offset
  ld1r { bb_msb_mask.8h }, [bb_tmp]
.endm

// sets flags for "ls" if fb_ptr and fb_ptr_next overlap
.macro bb_fb_ptr_overlap_check
  sub bb_fb_ptr_cmp, bb_fb_ptr_next, bb_fb_ptr
  add bb_fb_ptr_cmp, bb_fb_ptr_cmp, #14
  cmp bb_fb_ptr_cmp, #28
.endm

.macro bb_load_rb_g_masks
  movi bb_c_0x7C1F.8h, #0x7c, lsl #8
  movi bb_c_0x03E0.8h, #0x03, lsl #8
  orr bb_c_0x7C1F.8h, #0x1f
  orr bb_c_0x03E0.8h, #0xe0
.endm


// average

.macro bb_average_mask_set mask_evaluate
.ifc \mask_evaluate,on
  cmlt bb_write_mask.8h, bb_fb_pixels_next.8h, #0
.endif
.endm

.macro bb_average_mask_copy mask_evaluate
.ifc \mask_evaluate,on
  orr bb_draw_mask.16b, bb_draw_mask_next.16b, bb_write_mask.16b
.else
  mov bb_draw_mask.16b, bb_draw_mask_next.16b
.endif
.endm

.macro bb_average_combine texturing, source
.ifc \texturing,textured
  cmlt bb_blend_mask.8h, \source\().8h, #0
  orr bb_blend_pixels.8h, #0x80, lsl #8
  bif bb_blend_pixels.16b, \source\().16b, bb_blend_mask.16b
.else
  // the averaging can wrap and set bit 15, which must come from mask_msb only
  bic bb_blend_pixels.8h, #0x80, lsl #8
.endif
.endm

// blend_pixels_next = pixels_no_msb - ((pixels ^ fb_pixels) & 0x0421)
// fb_pixels_no_msb = fb_pixels & ~0x8000
.macro bb_average_prepare_next
  eor bb_blend_pixels_next.16b, bb_pixels_next.16b, bb_fb_pixels_next.16b
  bic bb_pixels_no_msb.16b, bb_pixels_next.16b, bb_c_0x8000.16b
  and bb_blend_pixels_next.16b, bb_blend_pixels_next.16b, bb_c_0x0421.16b
  bic bb_fb_pixels_no_msb.16b, bb_fb_pixels_next.16b, bb_c_0x8000.16b
  sub bb_blend_pixels_next.8h, bb_pixels_no_msb.8h, bb_blend_pixels_next.8h
.endm

.macro blend_blocks_average_builder texturing, mask_evaluate
function(blend_blocks_\texturing\()_average_\mask_evaluate)
  bb_prologue
  movi bb_c_0x8000.8h, #0x80, lsl #8
  movi bb_c_0x0421.8h, #0x04, lsl #8
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  ldr q20, [bb_block, #bb_pixels_offset]               // pixels_next
  ldr q21, [bb_block], #block_struct_size              // draw_mask_next
  orr bb_c_0x0421.8h, #0x21
  ldr q18, [bb_fb_ptr_next]                            // fb_pixels_next

  bb_average_prepare_next
  bb_average_mask_set \mask_evaluate

  subs bb_num_blocks, bb_num_blocks, #1
  b.eq 1f

 0:
  mov bb_fb_ptr, bb_fb_ptr_next
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  mov bb_pixels.16b, bb_pixels_next.16b
  ldr q20, [bb_block, #bb_pixels_offset]

  uhadd bb_blend_pixels.8h, bb_fb_pixels_no_msb.8h, bb_blend_pixels_next.8h

  bb_average_mask_copy \mask_evaluate
  ldr q21, [bb_block], #block_struct_size

  mov bb_fb_pixels.16b, bb_fb_pixels_next.16b
  bb_average_combine \texturing, bb_pixels

  bb_fb_ptr_overlap_check
  b.ls 2f

  ldr q18, [bb_fb_ptr_next]
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
  bb_average_prepare_next
  bif bb_fb_pixels.16b, bb_blend_pixels.16b, bb_draw_mask.16b
  bb_average_mask_set \mask_evaluate
  str q3, [bb_fb_ptr]

 3:
  subs bb_num_blocks, bb_num_blocks, #1
  b.ne 0b

 1:
.ifc \mask_evaluate,on
  orr bb_draw_mask_next.16b, bb_draw_mask_next.16b, bb_write_mask.16b
.endif
  uhadd bb_blend_pixels.8h, bb_fb_pixels_no_msb.8h, bb_blend_pixels_next.8h
  bb_average_combine \texturing, bb_pixels_next
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
  bif bb_fb_pixels_next.16b, bb_blend_pixels.16b, bb_draw_mask_next.16b
  str q18, [bb_fb_ptr_next]
  ret

 2:
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
  bif bb_fb_pixels.16b, bb_blend_pixels.16b, bb_draw_mask.16b
  str q3, [bb_fb_ptr]

  ldr q18, [bb_fb_ptr_next]
  bb_average_prepare_next
  // note: the arm32 version doesn't refresh write_mask here
  bb_average_mask_set \mask_evaluate
  b 3b
.endm

blend_blocks_average_builder textured, off
blend_blocks_average_builder untextured, off
blend_blocks_average_builder textured, on
blend_blocks_average_builder untextured, on


// add

.macro bb_add_mask_set_copy mask_evaluate
.ifc \mask_evaluate,on
  cmlt bb_write_mask.8h, bb_fb_pixels.8h, #0
  orr bb_draw_mask.16b, bb_draw_mask.16b, bb_write_mask.16b
.endif
.endm

.macro bb_add_finish_rb_g mask_g
  add bb_fb_pixels_rb.8h, bb_fb_pixels_rb.8h, bb_pixels_rb.8h
  add bb_fb_pixels_g.8h, bb_fb_pixels_g.8h, bb_pixels_g.8h
  umin bb_fb_pixels_rb.16b, bb_fb_pixels_rb.16b, bb_c_0x7C1F.16b
  umin bb_fb_pixels_g.8h, bb_fb_pixels_g.8h, \mask_g\().8h
.endm

.macro blend_blocks_add_textured_builder mask_evaluate
function(blend_blocks_textured_add_\mask_evaluate)
  bb_prologue
  bb_load_rb_g_masks
  movi bb_c_0x83E0.8h, #0x80, lsl #8
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  ldr q2, [bb_block, #bb_pixels_offset]                // pixels
  ldr q1, [bb_block], #block_struct_size               // draw_mask
  orr bb_c_0x83E0.16b, bb_c_0x83E0.16b, bb_c_0x03E0.16b
  cmlt bb_blend_mask.8h, bb_pixels.8h, #0
  ldr q3, [bb_fb_ptr_next]                             // fb_pixels
  bb_add_mask_set_copy \mask_evaluate
  and bb_pixels_rb.16b, bb_pixels.16b, bb_c_0x7C1F.16b
  orr bb_pixels.16b, bb_pixels.16b, bb_msb_mask.16b
  and bb_fb_pixels_masked.16b, bb_fb_pixels.16b, bb_blend_mask.16b
  and bb_pixels_mg.16b, bb_pixels.16b, bb_c_0x83E0.16b
  and bb_fb_pixels_rb.16b, bb_fb_pixels_masked.16b, bb_c_0x7C1F.16b
  and bb_fb_pixels_g.16b, bb_fb_pixels_masked.16b, bb_c_0x03E0.16b
  bb_add_finish_rb_g bb_c_0x83E0

  subs bb_num_blocks, bb_num_blocks, #1
  b.eq 1f

 0:
  mov bb_fb_ptr, bb_fb_ptr_next
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  ldr q2, [bb_block, #bb_pixels_offset]
  cmlt bb_blend_mask.8h, bb_pixels.8h, #0

  orr bb_pixels.16b, bb_pixels.16b, bb_msb_mask.16b
  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  and bb_pixels_mg.16b, bb_pixels.16b, bb_c_0x83E0.16b

  bb_fb_ptr_overlap_check
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b
  ldr q1, [bb_block], #block_struct_size
  b.ls 2f

  ldr q3, [bb_fb_ptr_next]
  bb_add_mask_set_copy \mask_evaluate
  and bb_fb_pixels_masked.16b, bb_fb_pixels.16b, bb_blend_mask.16b
  and bb_pixels_rb.16b, bb_pixels.16b, bb_c_0x7C1F.16b
  and bb_fb_pixels_rb.16b, bb_fb_pixels_masked.16b, bb_c_0x7C1F.16b
  str q4, [bb_fb_ptr]

 3:
  and bb_fb_pixels_g.16b, bb_fb_pixels_masked.16b, bb_c_0x03E0.16b
  bb_add_finish_rb_g bb_c_0x83E0

  subs bb_num_blocks, bb_num_blocks, #1
  b.ne 0b

 1:
  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b
  str q4, [bb_fb_ptr_next]
  ret

 2:
  str q4, [bb_fb_ptr]
  and bb_pixels_rb.16b, bb_pixels.16b, bb_c_0x7C1F.16b

  ldr q3, [bb_fb_ptr_next]
  bb_add_mask_set_copy \mask_evaluate
  and bb_fb_pixels_masked.16b, bb_fb_pixels.16b, bb_blend_mask.16b
  and bb_fb_pixels_rb.16b, bb_fb_pixels_masked.16b, bb_c_0x7C1F.16b
  b 3b
.endm

.macro blend_blocks_add_untextured_builder mask_evaluate
function(blend_blocks_untextured_add_\mask_evaluate)
  bb_prologue
  bb_load_rb_g_masks
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  ldr q2, [bb_block, #bb_pixels_offset]                // pixels
  ldr q1, [bb_block], #block_struct_size               // draw_mask
  ldr q3, [bb_fb_ptr_next]                             // fb_pixels
  bb_add_mask_set_copy \mask_evaluate
  and bb_pixels_rb.16b, bb_pixels.16b, bb_c_0x7C1F.16b
  and bb_pixels_g.16b, bb_pixels.16b, bb_c_0x03E0.16b
  and bb_fb_pixels_rb.16b, bb_fb_pixels.16b, bb_c_0x7C1F.16b
  and bb_fb_pixels_g.16b, bb_fb_pixels.16b, bb_c_0x03E0.16b
  bb_add_finish_rb_g bb_c_0x03E0

  subs bb_num_blocks, bb_num_blocks, #1
  b.eq 1f

 0:
  mov bb_fb_ptr, bb_fb_ptr_next
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  ldr q2, [bb_block, #bb_pixels_offset]

  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
  and bb_pixels_g.16b, bb_pixels.16b, bb_c_0x03E0.16b

  bb_fb_ptr_overlap_check
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b
  ldr q1, [bb_block], #block_struct_size
  b.ls 2f

  ldr q3, [bb_fb_ptr_next]
  bb_add_mask_set_copy \mask_evaluate
  and bb_pixels_rb.16b, bb_pixels.16b, bb_c_0x7C1F.16b
  and bb_fb_pixels_rb.16b, bb_fb_pixels.16b, bb_c_0x7C1F.16b
  str q4, [bb_fb_ptr]

 3:
  and bb_fb_pixels_g.16b, bb_fb_pixels.16b, bb_c_0x03E0.16b
  bb_add_finish_rb_g bb_c_0x03E0

  subs bb_num_blocks, bb_num_blocks, #1
  b.ne 0b

 1:
  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b
  str q4, [bb_fb_ptr_next]
  ret

 2:
  str q4, [bb_fb_ptr]
  and bb_pixels_rb.16b, bb_pixels.16b, bb_c_0x7C1F.16b

  ldr q3, [bb_fb_ptr_next]
  bb_add_mask_set_copy \mask_evaluate
  and bb_fb_pixels_rb.16b, bb_fb_pixels.16b, bb_c_0x7C1F.16b
  b 3b
.endm

blend_blocks_add_textured_builder off
blend_blocks_add_textured_builder on
blend_blocks_add_untextured_builder off
blend_blocks_add_untextured_builder on


// subtract

.macro bb_subtract_mask_set mask_evaluate
.ifc \mask_evaluate,on
  cmlt bb_write_mask.8h, bb_fb_pixels.8h, #0
.endif
.endm

.macro bb_subtract_mask_copy mask_evaluate
.ifc \mask_evaluate,on
  orr bb_draw_mask.16b, bb_draw_mask_next.16b, bb_write_mask.16b
.else
  mov bb_draw_mask.16b, bb_draw_mask_next.16b
.endif
.endm

// textured: blend_pixels = blend_mask ? (blend_pixels | 0x8000) : pixels
// untextured: blend_pixels |= msb_mask
.macro bb_subtract_set_stp_combine texturing
.ifc \texturing,textured
  orr bb_blend_pixels.8h, #0x80, lsl #8
  bif bb_blend_pixels.16b, bb_pixels.16b, bb_blend_mask.16b
.else
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
.endif
.endm

.macro bb_subtract_fb mask_evaluate
  bb_subtract_mask_set \mask_evaluate
  and bb_fb_pixels_rb.16b, bb_fb_pixels.16b, bb_c_0x7C1F.16b
  and bb_fb_pixels_g.16b, bb_fb_pixels.16b, bb_c_0x03E0.16b
  uqsub bb_fb_pixels_rb.16b, bb_fb_pixels_rb.16b, bb_pixels_rb.16b
  uqsub bb_fb_pixels_g.8h, bb_fb_pixels_g.8h, bb_pixels_g.8h
.endm

.macro blend_blocks_subtract_builder texturing, mask_evaluate
function(blend_blocks_\texturing\()_subtract_\mask_evaluate)
  bb_prologue
  bb_load_rb_g_masks
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  ldp q21, q20, [bb_block]                    // draw_mask_next, pixels_next
  add bb_block, bb_block, #block_struct_size
.ifc \texturing,textured
  cmlt bb_blend_mask.8h, bb_pixels_next.8h, #0
.endif
  ldr q3, [bb_fb_ptr_next]                    // fb_pixels
  and bb_pixels_rb.16b, bb_pixels_next.16b, bb_c_0x7C1F.16b
  and bb_pixels_g.16b, bb_pixels_next.16b, bb_c_0x03E0.16b
  bb_subtract_fb \mask_evaluate

  subs bb_num_blocks, bb_num_blocks, #1
  b.eq 1f

 0:
  bb_subtract_mask_copy \mask_evaluate
  mov bb_fb_ptr, bb_fb_ptr_next
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
.ifc \texturing,textured
  orr bb_pixels.16b, bb_pixels_next.16b, bb_msb_mask.16b
.endif
  ldp q21, q20, [bb_block]
  add bb_block, bb_block, #block_struct_size

  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  and bb_pixels_rb.16b, bb_pixels_next.16b, bb_c_0x7C1F.16b
  bb_subtract_set_stp_combine \texturing
  and bb_pixels_g.16b, bb_pixels_next.16b, bb_c_0x03E0.16b
.ifc \texturing,textured
  cmlt bb_blend_mask.8h, bb_pixels_next.8h, #0
.endif
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b

  bb_fb_ptr_overlap_check
  b.ls 2f

  ldr q3, [bb_fb_ptr_next]
  bb_subtract_fb \mask_evaluate
  str q4, [bb_fb_ptr]

 3:
  subs bb_num_blocks, bb_num_blocks, #1
  b.ne 0b

 1:
  bb_subtract_mask_copy \mask_evaluate
.ifc \texturing,textured
  orr bb_pixels.16b, bb_pixels_next.16b, bb_msb_mask.16b
.endif
  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  bb_subtract_set_stp_combine \texturing
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b
  str q4, [bb_fb_ptr_next]
  ret

 2:
  str q4, [bb_fb_ptr]
  ldr q3, [bb_fb_ptr_next]
  bb_subtract_fb \mask_evaluate
  b 3b
.endm

blend_blocks_subtract_builder textured, off
blend_blocks_subtract_builder textured, on
blend_blocks_subtract_builder untextured, off
blend_blocks_subtract_builder untextured, on


// add_fourth

// textured: blend_pixels = blend_mask ? (blend_pixels | 0x8000) : pixels
.macro bb_add_fourth_combine texturing
.ifc \texturing,textured
  orr bb_blend_pixels.8h, #0x80, lsl #8
  bif bb_blend_pixels.16b, bb_pixels.16b, bb_blend_mask.16b
.endif
.endm

.macro blend_blocks_add_fourth_builder texturing, mask_evaluate
function(blend_blocks_\texturing\()_add_fourth_\mask_evaluate)
  bb_prologue
  bb_load_rb_g_masks
  movi bb_c_0x1C07.8h, #0x1c, lsl #8
  movi bb_c_0x00E0.8h, #0xe0
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]
  ldr q2, [bb_block, #bb_pixels_offset]                // pixels
  ldr q1, [bb_block], #block_struct_size               // draw_mask
  orr bb_c_0x1C07.8h, #0x07
.ifc \texturing,textured
  cmlt bb_blend_mask.8h, bb_pixels.8h, #0
.endif
  ldr q3, [bb_fb_ptr_next]                             // fb_pixels
  bb_add_mask_set_copy \mask_evaluate
  sshr bb_pixels_fourth.8h, bb_pixels.8h, #2
  and bb_pixels_rb.16b, bb_pixels_fourth.16b, bb_c_0x1C07.16b
  and bb_pixels_g.16b, bb_pixels_fourth.16b, bb_c_0x00E0.16b
  and bb_fb_pixels_rb.16b, bb_fb_pixels.16b, bb_c_0x7C1F.16b
  and bb_fb_pixels_g.16b, bb_fb_pixels.16b, bb_c_0x03E0.16b
  bb_add_finish_rb_g bb_c_0x03E0

  subs bb_num_blocks, bb_num_blocks, #1
  b.eq 1f

 0:
  mov bb_fb_ptr, bb_fb_ptr_next
  ldr bb_fb_ptr_next, [bb_block, #block_fb_ptr_offset]

  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  bb_add_fourth_combine \texturing

  ldr q2, [bb_block, #bb_pixels_offset]
.ifc \texturing,textured
  cmlt bb_blend_mask.8h, bb_pixels.8h, #0
.endif
  sshr bb_pixels_fourth.8h, bb_pixels.8h, #2
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
  and bb_pixels_rb.16b, bb_pixels_fourth.16b, bb_c_0x1C07.16b

  bb_fb_ptr_overlap_check
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b
  ldr q1, [bb_block], #block_struct_size
  b.ls 2f

  ldr q3, [bb_fb_ptr_next]
  bb_add_mask_set_copy \mask_evaluate
  and bb_pixels_g.16b, bb_pixels_fourth.16b, bb_c_0x00E0.16b
  and bb_fb_pixels_rb.16b, bb_fb_pixels.16b, bb_c_0x7C1F.16b
  str q4, [bb_fb_ptr]

 3:
  and bb_fb_pixels_g.16b, bb_fb_pixels.16b, bb_c_0x03E0.16b
  bb_add_finish_rb_g bb_c_0x03E0

  subs bb_num_blocks, bb_num_blocks, #1
  b.ne 0b

 1:
  orr bb_blend_pixels.16b, bb_fb_pixels_rb.16b, bb_fb_pixels_g.16b
  bb_add_fourth_combine \texturing
  orr bb_blend_pixels.16b, bb_blend_pixels.16b, bb_msb_mask.16b
  bit bb_blend_pixels.16b, bb_fb_pixels.16b, bb_draw_mask.16b
  str q4, [bb_fb_ptr_next]
  ret

 2:
  str q4, [bb_fb_ptr]
  and bb_pixels_g.16b, bb_pixels_fourth.16b, bb_c_0x00E0.16b

  ldr q3, [bb_fb_ptr_next]
  bb_add_mask_set_copy \mask_evaluate
  and bb_fb_pixels_rb.16b, bb_fb_pixels.16b, bb_c_0x7C1F.16b
  b 3b
.endm

blend_blocks_add_fourth_builder textured, off
blend_blocks_add_fourth_builder textured, on
blend_blocks_add_fourth_builder untextured, off
blend_blocks_add_fourth_builder untextured, on


// unblended

function(blend_blocks_textured_unblended_on)
  bb_prologue
  ldr bb_fb_ptr, [bb_block, #block_fb_ptr_offset]
  ldr q2, [bb_block, #bb_pixels_offset]
  ldr q1, [bb_block], #block_struct_size
  ldr q3, [bb_fb_ptr]
  cmlt bb_write_mask.8h, bb_fb_pixels.8h, #0

  subs bb_num_blocks, bb_num_blocks, #1
  b.eq 1f

 0:
  orr bb_pixels.16b, bb_pixels.16b, bb_msb_mask.16b
  orr bb_draw_mask.16b, bb_draw_mask.16b, bb_write_mask.16b
  bif bb_fb_pixels.16b, bb_pixels.16b, bb_draw_mask.16b
  str q3, [bb_fb_ptr]

  ldr bb_fb_ptr, [bb_block, #block_fb_ptr_offset]
  ldr q2, [bb_block, #bb_pixels_offset]
  ldr q1, [bb_block], #block_struct_size
  ldr q3, [bb_fb_ptr]
  cmlt bb_write_mask.8h, bb_fb_pixels.8h, #0

  subs bb_num_blocks, bb_num_blocks, #1
  b.ne 0b

 1:
  orr bb_pixels.16b, bb_pixels.16b, bb_msb_mask.16b
  orr bb_draw_mask.16b, bb_draw_mask.16b, bb_write_mask.16b
  bif bb_fb_pixels.16b, bb_pixels.16b, bb_draw_mask.16b
  str q3, [bb_fb_ptr]
  ret


function(blend_blocks_textured_unblended_off)
  ret


// x0: count, x1: ptr (blocks)
function(warmup)
  mov x3, #block_struct_size
  cbz w0, 1f

 0:
  ld1 { v0.16b, v1.16b }, [x1], x3
  subs w0, w0, #1
  b.ne 0b

 1:
  ret


#undef bb_num_blocks
#undef bb_block
#undef bb_tmp
#undef bb_fb_ptr_cmp
#undef bb_fb_ptr
#undef bb_fb_ptr_next
#undef bb_msb_mask
#undef bb_draw_mask
#undef bb_pixels
#undef bb_fb_pixels
#undef bb_blend_pixels
#undef bb_pixels_no_msb
#undef bb_pixels_rb
#undef bb_blend_mask
#undef bb_fb_pixels_no_msb
#undef bb_pixels_g
#undef bb_pixels_mg
#undef bb_c_0x8000
#undef bb_c_0x7C1F
#undef bb_c_0x0421
#undef bb_c_0x03E0
#undef bb_fb_pixels_next
#undef bb_fb_pixels_rb
#undef bb_blend_pixels_next
#undef bb_fb_pixels_g
#undef bb_pixels_next
#undef bb_draw_mask_next
#undef bb_write_mask
#undef bb_pixels_fourth
#undef bb_fb_pixels_masked
#undef bb_c_0x83E0
#undef bb_c_0x1C07
#undef bb_c_0x00E0
#undef bb_pixels_offset


/*
 * tiled 4bpp/8bpp sprites (including the 4x enhancement versions)
 */


// arguments
// x0: psx_gpu, w1: x, w2: y, w3: u, w4: v, w5: width, w6: height, w7: color

// values that survive the calls to C (callee-saved)
#define spt_psx_gpu                                       x19
#define spt_texture_offset_base                           w20
#define spt_texture_offset                                w21
#define spt_tile_width                                    w22
#define spt_column_data                                   w23
#define spt_tiles_remaining                               w24
#define spt_sub_tile_height                               w25
#define spt_fb_ptr                                        x26
#define spt_fb_ptr_advance_column                         x27
#define spt_texture_mask                                  w28

// caller-saved, recomputed/reloaded after calls
#define spt_num_blocks                                    w13
#define spt_block                                         x14
#define spt_texture_page_ptr                              x15

// vector registers:
// v16, v17: clut low/high bytes (4bpp)
// v18:      block masks { left_block_mask, right_block_mask }
// v2-v5:    draw masks (bytes duplicated), only lane 0 (32 bits) is stored:
//           1x: v2 - left block, v3 - right block
//           4x: v2/v3 - left 16 pixel column (a/b), v4/v5 - right column

#define spt_block_size                                    block_struct_size
#define spt_uv_offset                                     block_uv_offset
#define spt_r_offset                                      block_r_offset
#define spt_mask_offset                                   block_draw_mask_bits_offset
#define spt_fb_offset                                     block_fb_ptr_offset

.align 4

// Flushes the block buffer. Must only be called with x30 pushed by the
// caller function (i.e. from inside the setup_sprite_* functions).
// returns: spt_block = psx_gpu->blocks, reloaded spt_texture_page_ptr and
// vector state, all other caller-saved registers are clobbered
setup_sprite_tiled_flush_blocks:
  add x8, spt_psx_gpu, #psx_gpu_saved_tmp_offset
  str x30, [sp, #-16]!
  st1 { v16.16b, v17.16b }, [x8], #32
  st1 { v2.8b, v3.8b, v4.8b, v5.8b }, [x8], #32
  str d18, [x8]
  mov x0, spt_psx_gpu
  bl flush_render_block_buffer
  add x8, spt_psx_gpu, #psx_gpu_saved_tmp_offset
  ldr spt_texture_page_ptr, [spt_psx_gpu, #psx_gpu_texture_page_ptr_offset]
  ld1 { v16.16b, v17.16b }, [x8], #32
  add spt_block, spt_psx_gpu, #psx_gpu_blocks_offset
  ld1 { v2.8b, v3.8b, v4.8b, v5.8b }, [x8], #32
  ldr d18, [x8]
  ldr x30, [sp], #16
  ret


// num_blocks += sub_tile_height << shift, flush if it doesn't fit
.macro spt_add_blocks shift
  add spt_num_blocks, spt_num_blocks, spt_sub_tile_height, lsl #\shift
  cmp spt_num_blocks, #MAX_BLOCKS
  b.le 5f
  bl setup_sprite_tiled_flush_blocks
  lsl spt_num_blocks, spt_sub_tile_height, #\shift
5:
.endm

.macro spt_tile_end
  add spt_texture_offset, spt_texture_offset, #0xF00
  strh spt_num_blocks, [spt_psx_gpu, #psx_gpu_num_blocks_offset]
.endm

// x8 = texture block ptr offset, x9 = 2nd one (+8 texels)
.macro spt_texture_offsets_2
  and w8, spt_texture_offset, spt_texture_mask
  add w9, spt_texture_offset, #8
  and w9, w9, spt_texture_mask
.endm


/* 1x tiles */

.macro spt_tile_full_4bpp edge
  spt_add_blocks 1
4:
  spt_texture_offsets_2
  add x9, spt_texture_page_ptr, w9, uxtw
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  ld1 { v0.d }[1], [x9]
  add x10, spt_fb_ptr, #16
  tbl v6.16b, { v16.16b }, v0.16b
  tbl v7.16b, { v17.16b }, v0.16b
  add spt_texture_offset, spt_texture_offset, #0x10
  zip1 v20.16b, v6.16b, v7.16b
  zip2 v21.16b, v6.16b, v7.16b
  str s2, [spt_block, #spt_mask_offset]
  str spt_fb_ptr, [spt_block, #spt_fb_offset]
  str s3, [spt_block, #(spt_block_size + spt_mask_offset)]
  str x10, [spt_block, #(spt_block_size + spt_fb_offset)]
  str q20, [spt_block, #spt_uv_offset]
  str q21, [spt_block, #(spt_block_size + spt_uv_offset)]
  add spt_block, spt_block, #(spt_block_size * 2)
  add spt_fb_ptr, spt_fb_ptr, #2048
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_4bpp_m m
  spt_add_blocks 0
4:
  and w8, spt_texture_offset, spt_texture_mask
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  add spt_texture_offset, spt_texture_offset, #0x10
  tbl v6.8b, { v16.16b }, v0.8b
  tbl v7.8b, { v17.16b }, v0.8b
  str s\m, [spt_block, #spt_mask_offset]
  str spt_fb_ptr, [spt_block, #spt_fb_offset]
  zip1 v20.16b, v6.16b, v7.16b
  add spt_fb_ptr, spt_fb_ptr, #2048
  str q20, [spt_block, #spt_uv_offset]
  add spt_block, spt_block, #spt_block_size
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_4bpp edge
.ifc \edge,left
  spt_tile_half_4bpp_m 2
.else
  spt_tile_half_4bpp_m 3
.endif
.endm

.macro spt_tile_full_8bpp edge
  spt_add_blocks 1
4:
  spt_texture_offsets_2
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  ldr d1, [spt_texture_page_ptr, w9, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  add x10, spt_fb_ptr, #16
  add spt_texture_offset, spt_texture_offset, #0x10
  str d0, [spt_block, #spt_r_offset]
  str s2, [spt_block, #spt_mask_offset]
  str spt_fb_ptr, [spt_block, #spt_fb_offset]
  str d1, [spt_block, #(spt_block_size + spt_r_offset)]
  str s3, [spt_block, #(spt_block_size + spt_mask_offset)]
  str x10, [spt_block, #(spt_block_size + spt_fb_offset)]
  add spt_block, spt_block, #(spt_block_size * 2)
  add spt_fb_ptr, spt_fb_ptr, #2048
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_8bpp_m m
  spt_add_blocks 0
4:
  and w8, spt_texture_offset, spt_texture_mask
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  add spt_texture_offset, spt_texture_offset, #0x10
  str d0, [spt_block, #spt_r_offset]
  str s\m, [spt_block, #spt_mask_offset]
  str spt_fb_ptr, [spt_block, #spt_fb_offset]
  add spt_block, spt_block, #spt_block_size
  add spt_fb_ptr, spt_fb_ptr, #2048
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_8bpp edge
.ifc \edge,left
  spt_tile_half_8bpp_m 2
.else
  spt_tile_half_8bpp_m 3
.endif
.endm


/* 4x tiles */

// stores 4 blocks: \ta to rows 0/1 with mask \ma, \tb to rows 0/1 at +8
// pixels with mask \mb; \bo: block index of the 1st block, \fo: byte offset
// from fb_ptr; uses x10-x12, x16 as temps. \dofs: texel data offset in the
// block, \base: block pointer register
.macro spt_store_4x_blocks ta, tb, ma, mb, bo, fo, dofs, sz, base=spt_block
  add x10, spt_fb_ptr, #(\fo + 2048)
  add x11, spt_fb_ptr, #(\fo + 16)
  add x12, spt_fb_ptr, #(\fo + 2048 + 16)
  str \sz\ta, [\base, #((\bo + 0) * spt_block_size + \dofs)]
  str \sz\ta, [\base, #((\bo + 1) * spt_block_size + \dofs)]
  str \sz\tb, [\base, #((\bo + 2) * spt_block_size + \dofs)]
  str \sz\tb, [\base, #((\bo + 3) * spt_block_size + \dofs)]
  str s\ma, [\base, #((\bo + 0) * spt_block_size + spt_mask_offset)]
  str s\ma, [\base, #((\bo + 1) * spt_block_size + spt_mask_offset)]
  str s\mb, [\base, #((\bo + 2) * spt_block_size + spt_mask_offset)]
  str s\mb, [\base, #((\bo + 3) * spt_block_size + spt_mask_offset)]
.if \fo == 0
  str spt_fb_ptr, [\base, #((\bo + 0) * spt_block_size + spt_fb_offset)]
.else
  add x16, spt_fb_ptr, #\fo
  str x16, [\base, #((\bo + 0) * spt_block_size + spt_fb_offset)]
.endif
  str x10, [\base, #((\bo + 1) * spt_block_size + spt_fb_offset)]
  str x11, [\base, #((\bo + 2) * spt_block_size + spt_fb_offset)]
  str x12, [\base, #((\bo + 3) * spt_block_size + spt_fb_offset)]
.endm

.macro spt_tile_full_4bpp_4x edge
  spt_add_blocks 3
4:
  spt_texture_offsets_2
  add x9, spt_texture_page_ptr, w9, uxtw
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  ld1 { v0.d }[1], [x9]
  prfm pldl1keep, [spt_fb_ptr, #2048]
  tbl v6.16b, { v16.16b }, v0.16b
  tbl v7.16b, { v17.16b }, v0.16b
  add spt_texture_offset, spt_texture_offset, #0x10
  zip1 v20.16b, v6.16b, v7.16b
  zip2 v21.16b, v6.16b, v7.16b
  zip1 v22.8h, v20.8h, v20.8h
  zip2 v23.8h, v20.8h, v20.8h
  zip1 v24.8h, v21.8h, v21.8h
  zip2 v25.8h, v21.8h, v21.8h
  spt_store_4x_blocks 22, 23, 2, 3, 0, 0, spt_uv_offset, q
  add x17, spt_block, #(spt_block_size * 4)
  spt_store_4x_blocks 24, 25, 4, 5, 0, 32, spt_uv_offset, q, x17
  add spt_block, spt_block, #(spt_block_size * 8)
  add spt_fb_ptr, spt_fb_ptr, #4096
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_4bpp_4x_m ma, mb
  spt_add_blocks 2
4:
  and w8, spt_texture_offset, spt_texture_mask
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  prfm pldl1keep, [spt_fb_ptr, #2048]
  add spt_texture_offset, spt_texture_offset, #0x10
  tbl v6.8b, { v16.16b }, v0.8b
  tbl v7.8b, { v17.16b }, v0.8b
  zip1 v20.16b, v6.16b, v7.16b
  zip1 v22.8h, v20.8h, v20.8h
  zip2 v23.8h, v20.8h, v20.8h
  spt_store_4x_blocks 22, 23, \ma, \mb, 0, 0, spt_uv_offset, q
  add spt_block, spt_block, #(spt_block_size * 4)
  add spt_fb_ptr, spt_fb_ptr, #4096
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_4bpp_4x edge
.ifc \edge,left
  spt_tile_half_4bpp_4x_m 2, 3
.else
  spt_tile_half_4bpp_4x_m 4, 5
.endif
.endm

.macro spt_tile_full_8bpp_4x edge
  spt_add_blocks 3
4:
  spt_texture_offsets_2
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  ldr d1, [spt_texture_page_ptr, w9, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  prfm pldl1keep, [spt_fb_ptr, #2048]
  add spt_texture_offset, spt_texture_offset, #0x10
  zip1 v20.8b, v0.8b, v0.8b
  zip2 v21.8b, v0.8b, v0.8b
  zip1 v22.8b, v1.8b, v1.8b
  zip2 v23.8b, v1.8b, v1.8b
  spt_store_4x_blocks 20, 21, 2, 3, 0, 0, spt_r_offset, d
  add x17, spt_block, #(spt_block_size * 4)
  spt_store_4x_blocks 22, 23, 4, 5, 0, 32, spt_r_offset, d, x17
  add spt_block, spt_block, #(spt_block_size * 8)
  add spt_fb_ptr, spt_fb_ptr, #4096
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_8bpp_4x_m ma, mb
  spt_add_blocks 2
4:
  and w8, spt_texture_offset, spt_texture_mask
  ldr d0, [spt_texture_page_ptr, w8, uxtw]
  prfm pldl1keep, [spt_fb_ptr]
  prfm pldl1keep, [spt_fb_ptr, #2048]
  add spt_texture_offset, spt_texture_offset, #0x10
  zip1 v20.8b, v0.8b, v0.8b
  zip2 v21.8b, v0.8b, v0.8b
  spt_store_4x_blocks 20, 21, \ma, \mb, 0, 0, spt_r_offset, d
  add spt_block, spt_block, #(spt_block_size * 4)
  add spt_fb_ptr, spt_fb_ptr, #4096
  subs spt_sub_tile_height, spt_sub_tile_height, #1
  b.ne 4b
  spt_tile_end
.endm

.macro spt_tile_half_8bpp_4x edge
.ifc \edge,left
  spt_tile_half_8bpp_4x_m 2, 3
.else
  spt_tile_half_8bpp_4x_m 4, 5
.endif
.endm


/* column handling */

.macro spt_column_pre_adjust edge_mode, edge, x4
.ifc \edge_mode\()_\edge,half_right
  add spt_texture_offset, spt_texture_offset_base, #8
.ifnb \x4
  add spt_fb_ptr, spt_fb_ptr, #32
.else
  add spt_fb_ptr, spt_fb_ptr, #16
.endif
.else
  mov spt_texture_offset, spt_texture_offset_base
.endif
.endm

.macro spt_column_post_adjust edge_mode, edge, x4
.ifc \edge_mode\()_\edge,half_right
.ifnb \x4
  sub spt_fb_ptr, spt_fb_ptr, #32
.else
  sub spt_fb_ptr, spt_fb_ptr, #16
.endif
.endif
.endm

.macro spt_column_height_single edge_mode, edge, tm, x4
  mov spt_sub_tile_height, spt_column_data
  spt_column_pre_adjust \edge_mode, \edge, \x4
  spt_tile_\edge_mode\()_\tm\x4 \edge
  spt_column_post_adjust \edge_mode, \edge, \x4
.endm

.macro spt_column_height_multi edge_mode, edge, tm, x4
  and spt_sub_tile_height, spt_column_data, #0xFF
  lsr spt_tiles_remaining, spt_column_data, #16
  spt_column_pre_adjust \edge_mode, \edge, \x4
  spt_tile_\edge_mode\()_\tm\x4 \edge

  subs spt_tiles_remaining, spt_tiles_remaining, #1
  b.eq 2f

3:
  mov spt_sub_tile_height, #16
  spt_tile_\edge_mode\()_\tm\x4 \edge
  subs spt_tiles_remaining, spt_tiles_remaining, #1
  b.ne 3b

2:
  ubfx spt_sub_tile_height, spt_column_data, #8, #8
  spt_tile_\edge_mode\()_\tm\x4 \edge
  spt_column_post_adjust \edge_mode, \edge, \x4
.endm

// set up draw masks from block_masks (v18)
.macro spt_setup_left_draw_masks x4
  dup v2.8b, v18.b[0]
  dup v3.8b, v18.b[1]
.ifnb \x4
  dup v4.8b, v18.b[2]
  dup v5.8b, v18.b[3]
.endif
.endm

.macro spt_setup_right_draw_masks x4
  dup v2.8b, v18.b[4]
  dup v3.8b, v18.b[5]
.ifnb \x4
  dup v4.8b, v18.b[6]
  dup v5.8b, v18.b[7]
.endif
.endm

.macro spt_epilogue
  ldp x21, x22, [sp, #16]
  ldp x23, x24, [sp, #32]
  ldp x25, x26, [sp, #48]
  ldp x27, x28, [sp, #64]
  ldr x30, [sp, #80]
  ldp x19, x20, [sp], #96
  ret
.endm

.macro spt_advance_column
  add spt_texture_offset_base, spt_texture_offset_base, #0x100
  sub w8, spt_texture_offset_base, #(0x100 + 0xF00)
  tst spt_texture_offset_base, #0xF00
  csel spt_texture_offset_base, w8, spt_texture_offset_base, eq
.endm

.macro spt_column_width_single tm, multi_height, edge_mode, edge, x4
setup_sprite_\tm\()_single_\multi_height\()_\edge_mode\()_\edge\x4:
  ext v19.8b, v18.8b, v18.8b, #4
  orr v18.8b, v18.8b, v19.8b
  spt_setup_left_draw_masks \x4
  spt_column_height_\multi_height \edge_mode, \edge, \tm, \x4
  spt_epilogue
.endm

.macro spt_column_width_multi tm, multi_height, left_mode, right_mode, x4
setup_sprite_\tm\()_multi_\multi_height\()_\left_mode\()_\right_mode\x4:
  spt_setup_left_draw_masks \x4
  spt_column_height_\multi_height \left_mode, right, \tm, \x4

  subs spt_tile_width, spt_tile_width, #2
  add spt_fb_ptr, spt_fb_ptr, spt_fb_ptr_advance_column
  b.eq 1f

  movi v2.16b, #0
  movi v3.16b, #0
  movi v4.16b, #0
  movi v5.16b, #0

0:
  spt_advance_column
  spt_column_height_\multi_height full, none, \tm, \x4
  add spt_fb_ptr, spt_fb_ptr, spt_fb_ptr_advance_column
  subs spt_tile_width, spt_tile_width, #1
  b.ne 0b

1:
  spt_setup_right_draw_masks \x4
  spt_advance_column
  spt_column_height_\multi_height \right_mode, left, \tm, \x4
  spt_epilogue
.endm


.macro setup_sprite_tiled_builder tm, x4

spt_column_width_multi  \tm, multi,  full, full,  \x4
spt_column_width_single \tm, multi,  full, none,  \x4
spt_column_width_multi  \tm, single, full, full,  \x4
spt_column_width_single \tm, single, full, none,  \x4
spt_column_width_multi  \tm, multi,  half, full,  \x4
spt_column_width_single \tm, multi,  half, right, \x4
spt_column_width_multi  \tm, single, half, full,  \x4
spt_column_width_single \tm, single, half, right, \x4
spt_column_width_multi  \tm, multi,  full, half,  \x4
spt_column_width_single \tm, multi,  half, left,  \x4
spt_column_width_multi  \tm, single, full, half,  \x4
spt_column_width_single \tm, single, half, left,  \x4
spt_column_width_multi  \tm, multi,  half, half,  \x4
spt_column_width_multi  \tm, single, half, half,  \x4

function(setup_sprite_\tm\x4)
  stp x19, x20, [sp, #-96]!
  stp x21, x22, [sp, #16]
  stp x23, x24, [sp, #32]
  stp x25, x26, [sp, #48]
  stp x27, x28, [sp, #64]
  str x30, [sp, #80]

  mov spt_psx_gpu, x0
  and w8, w3, #0xF                          // w8 = offset_u
  and w9, w4, #0xF                          // w9 = offset_v
  ldr spt_fb_ptr, [x0, #psx_gpu_vram_out_ptr_offset]
  add w10, w8, w5
  add w11, w9, w6
  add w10, w10, #15                         // w10 = width_rounded
  add w11, w11, #15                         // w11 = height_rounded
  lsr spt_tile_width, w10, #4
  lsr w12, w11, #4                          // w12 = tile_height
  and w13, w10, #0xF                        // w13 = offset_u_right
.ifnb \x4
  lsl w13, w13, #1
  lsl w8, w8, #1
  add w13, w13, #1
.endif
  add w14, w1, w2, lsl #10                  // x + y * 1024
  ldrh spt_texture_mask, [x0, #psx_gpu_texture_mask_width_offset]
  sub w14, w14, w8
  // texture_offset_base = VH-VL-00-00
  lsl spt_texture_offset_base, w4, #8
  add spt_fb_ptr, spt_fb_ptr, w14, sxtw #1
  // texture_offset_base = VH-UH-UL-00
  bfi spt_texture_offset_base, w3, #4, #8
  mov w15, #0xFFFFFFFF
  mov w16, #0xFFFFFFFE
  // texture_offset_base = VH-UH-VL-00
  bfi spt_texture_offset_base, w4, #4, #4
  lsl w15, w15, w8
  // texture_mask = HH-HL-WH-WL, w17 = WH-WL-HH-HL
  rev16 w17, spt_texture_mask
  mvn w15, w15                              // w15 = left_block_mask
  lsl w16, w16, w13                         // w16 = right_block_mask
  // texture_mask = HH-HL-HL-WL
  bfi spt_texture_mask, w17, #4, #4
  lsr w17, w17, #12
  // texture_mask = HH-WH-HL-WL
  bfi spt_texture_mask, w17, #8, #4

  // control_mask
  cmp spt_tile_width, #1
  cset w7, eq
  cmp w12, #1
  cset w1, eq
  orr w7, w7, w1, lsl #1
.ifnb \x4
  sxth w1, w15
  cmn w1, #1
.else
  and w1, w15, #0xFF
  cmp w1, #0xFF
.endif
  cset w1, eq
  orr w7, w7, w1, lsl #2
.ifnb \x4
  asr w1, w16, #16
  cmn w1, #1
.else
  ubfx w1, w16, #8, #8
  cmp w1, #0xFF
.endif
  cset w1, eq
  orr spt_tiles_remaining, w7, w1, lsl #3   // control mask (temporarily)
  orr x21, x15, x16, lsl #32                // block masks (temporarily)

  // column_data
  mov w1, #16
  and w2, w11, #0xF
  sub w1, w1, w9
  add w2, w2, #1
  orr w1, w1, w2, lsl #8
  sub w2, w12, #1
  orr w1, w1, w2, lsl #16
  cmp w12, #1
  csel spt_column_data, w6, w1, eq

  // fb_ptr_advance_column
.ifnb \x4
  mov w1, #(32 * 2)
  sub w1, w1, w6, lsl #(11 + 1)
.else
  mov w1, #32
  sub w1, w1, w6, lsl #11
.endif
  sxtw spt_fb_ptr_advance_column, w1

  setup_sprite_tiled_initialize_\tm\x4

  ldrh spt_num_blocks, [spt_psx_gpu, #psx_gpu_num_blocks_offset]
  add spt_block, spt_psx_gpu, #psx_gpu_blocks_offset
  mov w1, #spt_block_size
  ldr spt_texture_page_ptr, [spt_psx_gpu, #psx_gpu_texture_page_ptr_offset]
  umaddl spt_block, spt_num_blocks, w1, spt_block
  fmov d18, x21

  adr x8, setup_sprite_\tm\x4\()_jt
  ldrsw x9, [x8, spt_tiles_remaining, uxtw #2]
  add x8, x8, x9
  br x8

.align 2
setup_sprite_\tm\x4\()_jt:
  .word setup_sprite_\tm\()_multi_multi_full_full\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_single_multi_full_none\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_single_full_full\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_single_single_full_none\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_multi_half_full\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_single_multi_half_right\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_single_half_full\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_single_single_half_right\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_multi_full_half\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_single_multi_half_left\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_single_full_half\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_single_single_half_left\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_multi_half_half\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_multi_half_half\x4 - setup_sprite_\tm\x4\()_jt  // impossible
  .word setup_sprite_\tm\()_multi_single_half_half\x4 - setup_sprite_\tm\x4\()_jt
  .word setup_sprite_\tm\()_multi_single_half_half\x4 - setup_sprite_\tm\x4\()_jt  // impossible
.endm

.macro setup_sprite_tiled_initialize_4bpp
  ldr w1, [spt_psx_gpu, #psx_gpu_dirty_textures_4bpp_mask_offset]
  ldr w2, [spt_psx_gpu, #psx_gpu_current_texture_mask_offset]
  tst w1, w2
  b.eq 1f
  mov x0, spt_psx_gpu
  bl ESYM(update_texture_4bpp_cache)
1:
  ldr x1, [spt_psx_gpu, #psx_gpu_clut_ptr_offset]
  ld2 { v16.16b, v17.16b }, [x1]
.endm

.macro setup_sprite_tiled_initialize_8bpp
  ldr w1, [spt_psx_gpu, #psx_gpu_dirty_textures_8bpp_mask_offset]
  ldr w2, [spt_psx_gpu, #psx_gpu_current_texture_mask_offset]
  tst w1, w2
  b.eq 1f
  mov x0, spt_psx_gpu
  bl update_texture_8bpp_cache
1:
.endm

.macro setup_sprite_tiled_initialize_4bpp_4x
  ldr x1, [spt_psx_gpu, #psx_gpu_clut_ptr_offset]
  ld2 { v16.16b, v17.16b }, [x1]
.endm

.macro setup_sprite_tiled_initialize_8bpp_4x
.endm

setup_sprite_tiled_builder 4bpp
setup_sprite_tiled_builder 8bpp
setup_sprite_tiled_builder 4bpp, _4x
setup_sprite_tiled_builder 8bpp, _4x

#undef spt_psx_gpu
#undef spt_texture_offset_base
#undef spt_texture_offset
#undef spt_tile_width
#undef spt_column_data
#undef spt_tiles_remaining
#undef spt_sub_tile_height
#undef spt_fb_ptr
#undef spt_fb_ptr_advance_column
#undef spt_texture_mask
#undef spt_num_blocks
#undef spt_block
#undef spt_texture_page_ptr
#undef spt_block_size
#undef spt_uv_offset
#undef spt_r_offset
#undef spt_mask_offset
#undef spt_fb_offset


// ---------------------------------------------------------------------------
// misc: texture_sprite_blocks_8bpp, 16bpp/untextured sprites, texture cache
// updates, scale2x_tiles8
// ---------------------------------------------------------------------------


#if block_fb_ptr_offset != block_draw_mask_bits_offset + 8
#error "draw_mask_bits and fb_ptr are assumed to be stored with a single stp"
#endif

#define psx_gpu_test_mask_offset                          0

// rd = (rs & 0xff) * 0x01010101 (what arm32's vdup.u8 produced)
.macro misc_dup_byte32 rd, rs, lsb
  ubfx \rd, \rs, #\lsb, #8
  orr \rd, \rd, \rd, lsl #8
  orr \rd, \rd, \rd, lsl #16
.endm

// wd = texture_mask_width * 2 + texture_mask_height * 2048
.macro misc_load_texture_mask wd, wt
  ldrb \wd, [x19, #psx_gpu_texture_mask_width_offset]
  ldrb \wt, [x19, #psx_gpu_texture_mask_height_offset]
  add \wd, \wd, \wd
  add \wd, \wd, \wt, lsl #11
.endm


// x0: psx_gpu
function(texture_sprite_blocks_8bpp)
  ldrh w1, [x0, #psx_gpu_num_blocks_offset]
  ldr x2, [x0, #psx_gpu_clut_ptr_offset]
  add x0, x0, #psx_gpu_blocks_offset
  cbz w1, 1f
  ldr x12, [x0, #block_r_offset]              // 8 texel indexes

 0:
  mov x3, x12
  // next block's indexes (like arm32, may read one block past the end)
  ldr x12, [x0, #block_struct_size + block_r_offset]
  subs w1, w1, #1
  and x4, x3, #0xff
  ubfx x5, x3, #8, #8
  ubfx x6, x3, #16, #8
  ubfx x7, x3, #24, #8
  ldrh w4, [x2, x4, lsl #1]
  ubfx x8, x3, #32, #8
  ldrh w5, [x2, x5, lsl #1]
  ubfx x9, x3, #40, #8
  ldrh w6, [x2, x6, lsl #1]
  ubfx x10, x3, #48, #8
  ldrh w7, [x2, x7, lsl #1]
  lsr x11, x3, #56
  ldrh w8, [x2, x8, lsl #1]
  orr w4, w4, w5, lsl #16
  ldrh w9, [x2, x9, lsl #1]
  orr w6, w6, w7, lsl #16
  ldrh w10, [x2, x10, lsl #1]
  orr x4, x4, x6, lsl #32
  ldrh w11, [x2, x11, lsl #1]
  orr w8, w8, w9, lsl #16
  orr w10, w10, w11, lsl #16
  orr x8, x8, x10, lsl #32
  stp x4, x8, [x0], #block_struct_size        // block->texels
  b.ne 0b

 1:
  ret


// void setup_sprite_16bpp(psx_gpu_struct *psx_gpu, s32 x, s32 y, s32 u,
//  s32 v, s32 width, s32 height, u32 color)
//
// live across flush_render_block_buffer() calls:
#define sp16_psx_gpu                                      x19
#define sp16_height                                       w20
#define sp16_texture_offset_base                          w21
#define sp16_fb_ptr                                       x22
#define sp16_block_width                                  w23
#define sp16_left_mask                                    x24 // also combined
#define sp16_right_mask                                   x25
#define sp16_mask_a                                       x24 // 4x: left / combined
#define sp16_mask_b                                       x25
#define sp16_right_mask_a                                 x26 // 4x only
#define sp16_right_mask_b                                 x27
// temporaries:
#define sp16_num_blocks                                   w4
#define sp16_block                                        x5
#define sp16_texture_offset                               w8
#define sp16_fb_ptr_tmp                                   x9
#define sp16_blocks_remaining                             w10
#define sp16_texture_page_ptr                             x12
#define sp16_texture_mask                                 w13
#define sp16_texture_block_offset                         x16 // w16

// common setup, leaves left_mask_bits in w14, right_mask_bits in w15,
// block_width (unscaled) in sp16_block_width, compares it to 1
.macro misc_sprite_16bpp_prologue x4mode
  mov sp16_psx_gpu, x0
  ldr sp16_fb_ptr, [x0, #psx_gpu_vram_out_ptr_offset]
  and w8, w3, #0x7                            // left_offset
  sbfiz x17, x2, #11, #32
  add w9, w5, #7
  add sp16_fb_ptr, sp16_fb_ptr, x17
  add sp16_fb_ptr, sp16_fb_ptr, w1, sxtw #1
  add w9, w9, w8                              // width_rounded
  add sp16_texture_offset_base, w3, w3
  misc_load_texture_mask sp16_texture_mask, w11
  add sp16_texture_offset_base, sp16_texture_offset_base, w4, lsl #11
  and w10, w9, #0x7                           // right_width
  lsr sp16_block_width, w9, #3
  and sp16_texture_offset_base, sp16_texture_offset_base, #~0xF
  mov sp16_height, w6
  ldrh sp16_num_blocks, [x0, #psx_gpu_num_blocks_offset]
  add sp16_block, x0, #psx_gpu_blocks_offset
  ldr sp16_texture_page_ptr, [x0, #psx_gpu_texture_page_ptr_offset]
  mov w16, #block_struct_size
  umaddl sp16_block, sp16_num_blocks, w16, sp16_block
.if \x4mode
  sub sp16_fb_ptr, sp16_fb_ptr, x8, lsl #2
  lsl w8, w8, #1
  lsl w10, w10, #1
  mov w14, #0xFFFF
  mov w15, #0xFFFC
.else
  sub sp16_fb_ptr, sp16_fb_ptr, x8, lsl #1
  mov w14, #0xFF
  mov w15, #0xFE
.endif
  lsl w14, w14, w8
  lsl w15, w15, w10                           // right_mask_bits
  mvn w14, w14                                // left_mask_bits
  cmp sp16_block_width, #1
.endm

.macro misc_sprite_16bpp_save_regs
  stp x19, x20, [sp, #-80]!
  stp x21, x22, [sp, #16]
  stp x23, x24, [sp, #32]
  stp x25, x26, [sp, #48]
  stp x27, x30, [sp, #64]
.endm

.macro misc_sprite_16bpp_restore_regs_ret
  ldp x21, x22, [sp, #16]
  ldp x23, x24, [sp, #32]
  ldp x25, x26, [sp, #48]
  ldp x27, x30, [sp, #64]
  ldp x19, x20, [sp], #80
  ret
.endm

// flush the block buffer and reload the state not kept in callee-saved regs
.macro misc_sprite_16bpp_flush num_blocks_new
  mov x0, sp16_psx_gpu
  bl flush_render_block_buffer
  add sp16_block, sp16_psx_gpu, #psx_gpu_blocks_offset
  ldr sp16_texture_page_ptr, [sp16_psx_gpu, #psx_gpu_texture_page_ptr_offset]
  mov sp16_num_blocks, \num_blocks_new
  misc_load_texture_mask sp16_texture_mask, w11
.endm

// texels in v2
.macro misc_sprite_16bpp_write_block mask, fb_ptr_
  stp \mask, \fb_ptr_, [sp16_block, #block_draw_mask_bits_offset]
  str q2, [sp16_block], #block_struct_size
.endm

function(setup_sprite_16bpp)
  misc_sprite_16bpp_save_regs
  misc_sprite_16bpp_prologue 0
  b.ne 4f

  orr w14, w14, w15
  misc_dup_byte32 w24, w14, 0                 // sp16_left_mask = combined

 1:
  add sp16_num_blocks, sp16_num_blocks, #1
  cmp sp16_num_blocks, #MAX_BLOCKS
  b.gt 3f
 2:
  and w16, sp16_texture_offset_base, sp16_texture_mask
  subs sp16_height, sp16_height, #1
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_texture_offset_base, sp16_texture_offset_base, #2048
  prfm pldl1keep, [sp16_fb_ptr]
  misc_sprite_16bpp_write_block sp16_left_mask, sp16_fb_ptr
  add sp16_fb_ptr, sp16_fb_ptr, #2048
  strh sp16_num_blocks, [sp16_psx_gpu, #psx_gpu_num_blocks_offset]
  b.ne 1b

  misc_sprite_16bpp_restore_regs_ret

 3:
  misc_sprite_16bpp_flush #1
  b 2b

 4:
  misc_dup_byte32 w24, w14, 0                 // left mask
  misc_dup_byte32 w25, w15, 0                 // right mask

 5:
  add sp16_num_blocks, sp16_num_blocks, sp16_block_width
  cmp sp16_num_blocks, #MAX_BLOCKS
  b.gt 9f
 6:
  and w16, sp16_texture_offset_base, sp16_texture_mask
  add sp16_texture_offset, sp16_texture_offset_base, #16
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_texture_offset_base, sp16_texture_offset_base, #2048
  prfm pldl1keep, [sp16_fb_ptr]
  misc_sprite_16bpp_write_block sp16_left_mask, sp16_fb_ptr
  subs sp16_blocks_remaining, sp16_block_width, #2
  add sp16_fb_ptr_tmp, sp16_fb_ptr, #16
  b.eq 8f

 7:
  and w16, sp16_texture_offset, sp16_texture_mask
  subs sp16_blocks_remaining, sp16_blocks_remaining, #1
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_texture_offset, sp16_texture_offset, #16
  prfm pldl1keep, [sp16_fb_ptr_tmp]
  misc_sprite_16bpp_write_block xzr, sp16_fb_ptr_tmp
  add sp16_fb_ptr_tmp, sp16_fb_ptr_tmp, #16
  b.ne 7b

 8:
  and w16, sp16_texture_offset, sp16_texture_mask
  subs sp16_height, sp16_height, #1
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_fb_ptr, sp16_fb_ptr, #2048
  misc_sprite_16bpp_write_block sp16_right_mask, sp16_fb_ptr_tmp
  strh sp16_num_blocks, [sp16_psx_gpu, #psx_gpu_num_blocks_offset]
  b.ne 5b

  misc_sprite_16bpp_restore_regs_ret

 9:
  misc_sprite_16bpp_flush sp16_block_width
  b 6b


// 4x version: each texel block is widened into 4 blocks
// texels in v2, scratch: v3, v4, x17
.macro misc_sprite_16bpp_4x_write_blocks fb_ptr_, mask_a, mask_b
  zip1 v3.8h, v2.8h, v2.8h
  add x17, \fb_ptr_, #1024*2
  zip2 v4.8h, v2.8h, v2.8h
  stp \mask_a, \fb_ptr_, [sp16_block, #block_draw_mask_bits_offset]
  str q3, [sp16_block], #block_struct_size
  stp \mask_a, x17, [sp16_block, #block_draw_mask_bits_offset]
  add x17, \fb_ptr_, #8*2
  str q3, [sp16_block], #block_struct_size
  stp \mask_b, x17, [sp16_block, #block_draw_mask_bits_offset]
  add x17, x17, #1024*2
  str q4, [sp16_block], #block_struct_size
  stp \mask_b, x17, [sp16_block, #block_draw_mask_bits_offset]
  str q4, [sp16_block], #block_struct_size
.endm

function(setup_sprite_16bpp_4x)
  misc_sprite_16bpp_save_regs
  misc_sprite_16bpp_prologue 1
  lsl sp16_block_width, sp16_block_width, #2  // keeps flags
  b.ne 4f

  orr w14, w14, w15
  misc_dup_byte32 w24, w14, 0
  misc_dup_byte32 w25, w14, 8

 1:
  add sp16_num_blocks, sp16_num_blocks, sp16_block_width
  cmp sp16_num_blocks, #MAX_BLOCKS
  b.gt 3f
 2:
  and w16, sp16_texture_offset_base, sp16_texture_mask
  subs sp16_height, sp16_height, #1
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_texture_offset_base, sp16_texture_offset_base, #2048
  misc_sprite_16bpp_4x_write_blocks sp16_fb_ptr, sp16_mask_a, sp16_mask_b
  add sp16_fb_ptr, sp16_fb_ptr, #2048*2
  strh sp16_num_blocks, [sp16_psx_gpu, #psx_gpu_num_blocks_offset]
  b.ne 1b

  misc_sprite_16bpp_restore_regs_ret

 3:
  misc_sprite_16bpp_flush sp16_block_width
  b 2b

 4:
  misc_dup_byte32 w24, w14, 0                 // left_mask_bits
  misc_dup_byte32 w25, w14, 8
  misc_dup_byte32 w26, w15, 0                 // right_mask_bits
  misc_dup_byte32 w27, w15, 8

 5:
  add sp16_num_blocks, sp16_num_blocks, sp16_block_width
  cmp sp16_num_blocks, #MAX_BLOCKS
  b.gt 9f
 6:
  and w16, sp16_texture_offset_base, sp16_texture_mask
  add sp16_texture_offset, sp16_texture_offset_base, #16
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_texture_offset_base, sp16_texture_offset_base, #2048
  misc_sprite_16bpp_4x_write_blocks sp16_fb_ptr, sp16_mask_a, sp16_mask_b
  subs sp16_blocks_remaining, sp16_block_width, #2*4
  add sp16_fb_ptr_tmp, sp16_fb_ptr, #16*2
  b.eq 8f

 7:
  and w16, sp16_texture_offset, sp16_texture_mask
  subs sp16_blocks_remaining, sp16_blocks_remaining, #4
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_texture_offset, sp16_texture_offset, #16
  misc_sprite_16bpp_4x_write_blocks sp16_fb_ptr_tmp, xzr, xzr
  add sp16_fb_ptr_tmp, sp16_fb_ptr_tmp, #16*2
  b.gt 7b

 8:
  and w16, sp16_texture_offset, sp16_texture_mask
  subs sp16_height, sp16_height, #1
  ldr q2, [sp16_texture_page_ptr, sp16_texture_block_offset]
  add sp16_fb_ptr, sp16_fb_ptr, #2048*2
  misc_sprite_16bpp_4x_write_blocks sp16_fb_ptr_tmp, sp16_right_mask_a, sp16_right_mask_b
  strh sp16_num_blocks, [sp16_psx_gpu, #psx_gpu_num_blocks_offset]
  b.ne 5b

  misc_sprite_16bpp_restore_regs_ret

 9:
  misc_sprite_16bpp_flush sp16_block_width
  b 6b

#undef sp16_psx_gpu
#undef sp16_height
#undef sp16_texture_offset_base
#undef sp16_fb_ptr
#undef sp16_block_width
#undef sp16_left_mask
#undef sp16_right_mask
#undef sp16_mask_a
#undef sp16_mask_b
#undef sp16_right_mask_a
#undef sp16_right_mask_b
#undef sp16_num_blocks
#undef sp16_block
#undef sp16_texture_offset
#undef sp16_fb_ptr_tmp
#undef sp16_blocks_remaining
#undef sp16_texture_page_ptr
#undef sp16_texture_mask
#undef sp16_texture_block_offset


// void setup_sprite_untextured_512(psx_gpu_struct *psx_gpu, s32 x, s32 y,
//  s32 u, s32 v, s32 width, s32 height, u32 color)
//
// live across flush_render_block_buffer() calls:
#define spu_psx_gpu                                       x19
#define spu_height                                        w20
#define spu_fb_ptr                                        x21
#define spu_block_width                                   w22
#define spu_color                                         w23
#define spu_right_mask_bits                               w24
// temporaries:
#define spu_num_blocks                                    w4
#define spu_block                                         x5
#define spu_blocks_remaining                              w6
#define spu_fb_ptr_tmp                                    x9
// vector temporaries: v16 colors, v17 right_mask, v18 test_mask, v19 zero

.macro misc_sprite_untextured_512_vectors
  ldr q18, [spu_psx_gpu, #psx_gpu_test_mask_offset]
  dup v17.8h, spu_right_mask_bits
  dup v16.8h, spu_color
  cmtst v17.8h, v17.8h, v18.8h                // right_mask
  movi v19.16b, #0                            // zero_mask
.endm

function(setup_sprite_untextured_512)
  stp x19, x20, [sp, #-64]!
  stp x21, x22, [sp, #16]
  stp x23, x24, [sp, #32]
  str x30, [sp, #48]

  mov spu_psx_gpu, x0
  ldr spu_fb_ptr, [x0, #psx_gpu_vram_out_ptr_offset]
  sub w8, w5, #1
  sbfiz x17, x2, #11, #32
  and w8, w8, #7
  add spu_fb_ptr, spu_fb_ptr, x17
  add spu_fb_ptr, spu_fb_ptr, w1, sxtw #1
  add w8, w8, #1                              // right_width
  add spu_block_width, w5, #7
  mov spu_right_mask_bits, #0xff
  lsr spu_block_width, spu_block_width, #3
  lsl spu_right_mask_bits, spu_right_mask_bits, w8
  ubfx w1, w7, #3, #5                         // color_r
  ubfx w2, w7, #11, #5                        // color_g
  ubfx w3, w7, #19, #5                        // color_b
  orr spu_color, w1, w3, lsl #10
  mov spu_height, w6
  orr spu_color, spu_color, w2, lsl #5
  ldrh spu_num_blocks, [x0, #psx_gpu_num_blocks_offset]
  add spu_block, x0, #psx_gpu_blocks_offset
  mov w16, #block_struct_size
  umaddl spu_block, spu_num_blocks, w16, spu_block
  misc_sprite_untextured_512_vectors

 0:
  add spu_num_blocks, spu_num_blocks, spu_block_width
  cmp spu_num_blocks, #MAX_BLOCKS
  b.gt 3f
 1:
  sub spu_blocks_remaining, spu_block_width, #1
  mov spu_fb_ptr_tmp, spu_fb_ptr
  cmp spu_blocks_remaining, #0
  b.le 2f

 4:
  stp q19, q16, [spu_block]                   // draw_mask = 0, pixels
  subs spu_blocks_remaining, spu_blocks_remaining, #1
  stp xzr, spu_fb_ptr_tmp, [spu_block, #block_draw_mask_bits_offset]
  add spu_block, spu_block, #block_struct_size
  add spu_fb_ptr_tmp, spu_fb_ptr_tmp, #8*2
  b.gt 4b

 2:
  stp q17, q16, [spu_block]                   // draw_mask = right_mask
  subs spu_height, spu_height, #1
  stp xzr, spu_fb_ptr_tmp, [spu_block, #block_draw_mask_bits_offset]
  add spu_block, spu_block, #block_struct_size
  add spu_fb_ptr, spu_fb_ptr, #1024*2
  strh spu_num_blocks, [spu_psx_gpu, #psx_gpu_num_blocks_offset]
  b.gt 0b

  ldp x21, x22, [sp, #16]
  ldp x23, x24, [sp, #32]
  ldr x30, [sp, #48]
  ldp x19, x20, [sp], #64
  ret

 3:
  mov x0, spu_psx_gpu
  bl flush_render_block_buffer
  add spu_block, spu_psx_gpu, #psx_gpu_blocks_offset
  mov spu_num_blocks, spu_block_width
  misc_sprite_untextured_512_vectors
  b 1b

#undef spu_psx_gpu
#undef spu_height
#undef spu_fb_ptr
#undef spu_block_width
#undef spu_color
#undef spu_right_mask_bits
#undef spu_num_blocks
#undef spu_block
#undef spu_blocks_remaining
#undef spu_fb_ptr_tmp


// leaf, only uses caller-saved registers
function(update_texture_4bpp_cache)
  ldrb w1, [x0, #psx_gpu_current_texture_page_offset]
  ldr x2, [x0, #psx_gpu_texture_page_base_offset]
  ldr x3, [x0, #psx_gpu_vram_ptr_offset]
  ldr w5, [x0, #psx_gpu_dirty_textures_4bpp_mask_offset]
  ldr w9, [x0, #psx_gpu_current_texture_mask_offset]
  and w12, w1, #0xF                           // current_texture_page_x
  lsr w4, w1, #4                              // current_texture_page_y
  add x3, x3, x4, lsl #19
  add x3, x3, x12, lsl #7                     // vram_ptr_a
  bic w5, w5, w9
  str w5, [x0, #psx_gpu_dirty_textures_4bpp_mask_offset]
  mov w6, #16                                 // tile_y
  mov w7, #16                                 // tile_x
  mov w8, #8                                  // sub_y
  mov x10, #4096
  movi v7.16b, #0x0F
  add x11, x3, #2048                          // vram_ptr_b
  // vram rows are 2 cache lines wide here: prefetch the 2nd line while
  // the 1st is processed, then the 1st line of the next 16 rows
  mov x15, #64
  mov x14, #(16 * 2048 - 64)
  mov x13, x15                                // prefetch offset

 0:
  prfm pldl1keep, [x3, x13]
  ld1 { v0.8b }, [x3], x10
  prfm pldl1keep, [x11, x13]
  ld1 { v1.8b }, [x11], x10
  subs w8, w8, #1
  and v2.8b, v0.8b, v7.8b                     // low nibbles
  ushr v3.8b, v0.8b, #4                       // high nibbles
  and v4.8b, v1.8b, v7.8b
  ushr v5.8b, v1.8b, #4
  zip1 v2.16b, v2.16b, v3.16b
  zip1 v4.16b, v4.16b, v5.16b
  stp q2, q4, [x2], #32
  b.ne 0b

  mov w8, #8
  add x3, x3, #8
  add x11, x11, #8
  sub x3, x3, #(16 * 2048)
  sub x11, x11, #(16 * 2048)
  cmp w7, #9                                  // next tile in the 2nd line?
  csel x13, x14, x13, eq
  subs w7, w7, #1
  b.ne 0b

  mov w7, #16
  mov x13, x15
  add x3, x3, #(16 * 2048)
  add x11, x11, #(16 * 2048)
  sub x3, x3, #(8 * 16)
  sub x11, x11, #(8 * 16)
  subs w6, w6, #1
  b.ne 0b

  ret


// void update_texture_8bpp_cache_slice(psx_gpu_struct *psx_gpu,
//  u32 texture_page)
// leaf, only uses caller-saved registers
function(update_texture_8bpp_cache_slice)
  ldrb w5, [x0, #psx_gpu_current_texture_page_offset]
  ldr x3, [x0, #psx_gpu_vram_ptr_offset]
  ldr x2, [x0, #psx_gpu_texture_page_base_offset]
  and w12, w1, #0xF                           // texture_page_x
  lsr w4, w1, #4                              // texture_page_y
  add x3, x3, x12, lsl #7
  add x3, x3, x4, lsl #19                     // vram_ptr_a
  eor w5, w5, w1
  add x6, x2, #(8 * 16 * 16)
  tst w5, #0x1
  csel x2, x6, x2, ne                         // texture_page_ptr
  mov w6, #16                                 // tile_y
  mov w7, #8                                  // tile_x
  mov w8, #4                                  // sub_y
  mov x10, #4096
  add x11, x3, #2048                          // vram_ptr_b
  // same prefetch scheme as update_texture_4bpp_cache
  mov x15, #64
  mov x14, #(16 * 2048 - 64)
  mov x13, x15                                // prefetch offset

 0:
  prfm pldl1keep, [x3, x13]
  ld1 { v0.16b }, [x3], x10
  prfm pldl1keep, [x11, x13]
  ld1 { v1.16b }, [x11], x10
  prfm pldl1keep, [x3, x13]
  ld1 { v2.16b }, [x3], x10
  prfm pldl1keep, [x11, x13]
  ld1 { v3.16b }, [x11], x10
  subs w8, w8, #1
  st1 { v0.16b, v1.16b, v2.16b, v3.16b }, [x2], #64
  b.ne 0b

  mov w8, #4
  add x3, x3, #16
  add x11, x11, #16
  sub x3, x3, #(16 * 2048)
  sub x11, x11, #(16 * 2048)
  cmp w7, #5                                  // next tile in the 2nd line?
  csel x13, x14, x13, eq
  subs w7, w7, #1
  b.ne 0b

  mov w7, #8
  mov x13, x15
  add x3, x3, #(16 * 2048)
  add x11, x11, #(16 * 2048)
  sub x3, x3, #(8 * 16)
  sub x11, x11, #(8 * 16)
  subs w6, w6, #1
  add x2, x2, #(8 * 16 * 16)
  b.ne 0b

  ret


// void scale2x_tiles8(void *dst, const void *src, int w8, int h)
function(scale2x_tiles8)
  mov x4, x1                                  // src row
  add x12, x0, #1024*2                        // dst row 2
  sbfiz x13, x2, #4+1, #32                    // w8 * 8 * 2 * 2
  mov w14, w2

 0:
  prfm pldl1keep, [x1, #1024*2]
  ldp q0, q2, [x1], #32
  zip1 v4.8h, v0.8h, v0.8h
  zip2 v5.8h, v0.8h, v0.8h
  zip1 v6.8h, v2.8h, v2.8h
  zip2 v7.8h, v2.8h, v2.8h
  subs w14, w14, #2
  stp q4, q5, [x0], #32
  stp q4, q5, [x12], #32
  b.lt 1f
  stp q6, q7, [x0], #32
  stp q6, q7, [x12], #32
  b.gt 0b

 1:
  subs w3, w3, #1
  mov w14, w2
  add x0, x0, #1024*2*2
  add x4, x4, #1024*2
  sub x0, x0, x13
  mov x1, x4
  add x12, x0, #1024*2
  b.gt 0b

  ret

#undef psx_gpu_test_mask_offset

#ifdef __ELF__
.section .note.GNU-stack,"",%progbits
#endif
