/*
 * This work is licensed under the terms of GNU GPL version 2 or later.
 * See the COPYING file in the top-level directory.
 *
 * mdec.c rl2blk() (with idct()) and yuv2rgb24/15() for ARMv5+,
 * must match the C versions bit-exactly
 */

#include "arm_features.h"

#ifdef __MACH__
#define mdec_rl2blk_arm    ESYM(mdec_rl2blk_arm)
#define mdec_yuv2rgb24_arm ESYM(mdec_yuv2rgb24_arm)
#define mdec_yuv2rgb15_arm ESYM(mdec_yuv2rgb15_arm)
#endif

.syntax unified
.text
.arm
.align 2

@ rd = usat(rs >> shift, bits), only for the result stored with strb or
@ masked later (pre-ARMv6: out of range values become 0 or ~0)
.macro usat_asr rd rs bits shift
#ifdef HAVE_ARMV6
    usat     \rd, #\bits, \rs, asr #\shift
#else
    cmp      \rs, #(1 << (\bits + \shift))
    mvnhs    \rs, \rs, asr #31
    mov      \rd, \rs, asr #\shift
#endif
.endm

@ the aan idct constants (SCALER(x, AAN_CONST_SCALE) in mdec.c)
#define FIX_1_082392200 4433
#define FIX_1_414213562 5793
#define FIX_1_847759065 7568
#define FIX_2_613125930 10703

@ one 8 point idct: in/out r1-r8 (p0-p7), trashes r9-r12, lr
.macro idct_1d
    @ even part
    add      r9,  r1, r5               @ z10 = p0 + p4
    sub      r10, r1, r5               @ z11 = p0 - p4
    add      r11, r3, r7               @ z13 = p2 + p6
    sub      r12, r3, r7               @ p2 - p6
    ldr      r1, =FIX_1_414213562
    @ odd part, interleaved
    add      r7, r4, r6                @ z13o = p3 + p5
    mul      r3, r12, r1
    sub      r4, r4, r6                @ z10o = p3 - p5
    add      r5, r2, r8                @ z11o = p1 + p7
    sub      r2, r2, r8                @ z12o = p1 - p7
    rsb      r3, r11, r3, asr #12      @ z12 = MULS(p2 - p6, A4) - z13
    add      r12, r9, r11              @ tmp0
    sub      r11, r9, r11              @ tmp3
    add      r9, r10, r3               @ tmp1
    sub      r10, r10, r3              @ tmp2
    ldr      r6, =FIX_1_847759065
    sub      r3, r2, r4                @ z12o - z10o
    add      r8, r5, r7                @ tmp7 = z11o + z13o
    mul      lr, r3, r6                @ z5
    sub      r5, r5, r7                @ z11o - z13o
    ldr      r6, =FIX_2_613125930
    mul      r3, r5, r1
    ldr      r1, =FIX_1_082392200
    mla      r7, r4, r6, lr            @ z10o * B2 + z5
    mul      r4, r2, r1                @ z12o * B6
    rsb      r7, r8, r7, asr #12       @ tmp6 = SCALE(..) - tmp7
    rsb      r6, r7, r3, asr #12       @ tmp5 = MULS(z11o - z13o, A4) - tmp6
    sub      r4, r4, lr
    add      r4, r6, r4, asr #12       @ tmp4 = SCALE(z12o * B6 - z5) + tmp5
    add      r1, r12, r8               @ tmp0 + tmp7
    sub      r8, r12, r8               @ tmp0 - tmp7
    add      r2, r9, r7                @ tmp1 + tmp6
    sub      r7, r9, r7                @ tmp1 - tmp6
    add      r3, r10, r6               @ tmp2 + tmp5
    sub      r6, r10, r6               @ tmp2 - tmp5
    add      r5, r11, r4               @ tmp3 + tmp4
    sub      r4, r11, r4               @ tmp3 - tmp4
.endm

@ zigzag table: byte offset in the block | column mask bits << 8, where the
@ column bit (0-7) is set for rows 1-7 and bit 8 for row 0 columns 1-7
@ (used to choose the fast paths only)
.align 2
mdec_zscan_tab:
    .word 0x0000,0x10004,0x0120,0x0140,0x0224,0x10008,0x1000c,0x0428
    .word 0x0244,0x0160,0x0180,0x0264,0x0448,0x082c,0x10010,0x10014
    .word 0x1030,0x084c,0x0468,0x0284,0x01a0,0x01c0,0x02a4,0x0488
    .word 0x086c,0x1050,0x2034,0x10018,0x1001c,0x4038,0x2054,0x1070
    .word 0x088c,0x04a8,0x02c4,0x01e0,0x02e4,0x04c8,0x08ac,0x1090
    .word 0x2074,0x4058,0x803c,0x805c,0x4078,0x2094,0x10b0,0x08cc
    .word 0x04e8,0x08ec,0x10d0,0x20b4,0x4098,0x807c,0x809c,0x40b8
    .word 0x20d4,0x10f0,0x20f4,0x40d8,0x80bc,0x80dc,0x40f8,0x80fc

@ stack frame of mdec_rl2blk_arm
#define SF_BLK   0  /* current 8x8 block */
#define SF_RL    4
#define SF_IQ    8  /* iq_uv, iq_y */
#define SF_IQY   12
#define SF_CNT   16  /* blocks left */
#define SF_MASK  20  /* column mask (idct column pass) */
#define SF_END   24  /* end of the row pass */
#define SF_ROWS  28  /* nonzero: the row pass needs the full idct */
#define SF_COL   32  /* column offset (idct column pass) */
#define SF_LR    36  /* idct_col_sub return address */
#define SF_SIZE  44

@ fill 8 words at r0 with r1, r0 += 32
.macro fill8
    mov      r2, r1
    mov      r3, r1
    mov      r4, r1
    mov      r5, r1
    mov      r6, r1
    mov      r7, r1
    mov      r8, r1
    stmia    r0!, {r1-r8}
.endm

@ const u16 *mdec_rl2blk_arm(int *blk, const u16 *rl, const int *iq_uv,
@                            const int *iq_y)
@ decodes 6 blocks (Cr, Cb, Y1-Y4) and idcts them
FUNCTION(mdec_rl2blk_arm):
    push     {r4-r11,lr}
    sub      sp, sp, #SF_SIZE
    mov      r12, #6
    str      r0, [sp, #SF_BLK]
    str      r2, [sp, #SF_IQ]
    str      r3, [sp, #SF_IQY]
    str      r12, [sp, #SF_CNT]
    mov      r12, r1                   @ rl
    mov      r1, #0
    mov      r2, #0
    mov      r3, #0
    mov      r4, #0
    mov      r5, #0
    mov      r6, #0
    mov      r7, #0
    mov      r8, #0
    mov      lr, #6*64*4/32
0:
    stmia    r0!, {r1-r8}              @ memset(blk, 0, 6 * 64 * 4)
    subs     lr, lr, #1
    bne      0b
    mov      r1, r12

rl2blk_block:
    @ r0 blk, r1 rl, r2 iqtab, r3 zscan table, r4 k, r5 q_scale,
    @ r6 column mask, r7 rounding
    ldr      r0, [sp, #SF_BLK]
    ldr      r12, [sp, #SF_CNT]
    ldrh     r8, [r1], #2
    ldr      r2, [sp, #SF_IQ]
    adr      r3, mdec_zscan_tab
    cmp      r12, #4
    ldrle    r2, [sp, #SF_IQY]         @ Y blocks
    mov      r9, r8, lsl #22
    mov      r9, r9, asr #22           @ RLE_VAL
    ldr      r10, [r2]
    mov      r5, r8, lsr #10           @ q_scale
    mov      r4, #0
    mov      r6, #0
    mul      r11, r9, r10
    mov      r7, #2048
    add      r11, r11, #256
    mov      r11, r11, asr #9          @ SCALER(iqtab[0] * val, 9)
    ldrh     r8, [r1], #2
    str      r11, [r0]
    add      r4, r4, r8, lsr #10
1:
    add      r4, r4, #1                @ k += RLE_RUN + 1
    cmp      r4, #63                   @ (0xfe00 always ends up here too)
    bgt      2f
    ldr      r10, [r2, r4, lsl #2]
    mov      r9, r8, lsl #22
    ldr      r11, [r3, r4, lsl #2]
    mov      r9, r9, asr #22
    mul      r12, r9, r5               @ (mod 2^32 the order doesn't matter)
    ldrh     r8, [r1], #2              @ next
    and      lr, r11, #0xff
    orr      r6, r6, r11, lsr #8
    mla      r12, r10, r12, r7
    add      r4, r4, r8, lsr #10
    mov      r12, r12, asr #12         @ SCALER(val * iqtab[k] * q_scale, 12)
    str      r12, [r0, lr]
    b        1b
2:
    str      r1, [sp, #SF_RL]
    sub      r4, r4, r8, lsr #10
    cmp      r4, #1                    @ k was 0: only the DC coefficient
    beq      idct_fill_dc

    @ idct column pass: the full one only for columns with coefficients
    @ in rows 1-7, the rest just get row 0 copied (if nonzero). The C
    @ version's used_col == 1 row pass case is when only column 0 can be
    @ nonzero after it (where both paths work they give the same result)
    bics     r11, r6, #1               @ any column but 0
    str      r11, [sp, #SF_ROWS]
    tst      r6, #1
    blne     idct_col_sub              @ (doesn't change the flags)
    ldreq    r1, [r0]
    .irp i, 1,2,3,4,5,6,7
    streq    r1, [r0, #32*\i]
    .endr
    tst      r6, #0x100
    bne      idct_cols_all
    @ no row 0 coefficients in columns 1-7: only the columns with data
    ands     r6, r6, #0xfe
    beq      idct_rows
0:
    clz      r12, r6
    rsb      r12, r12, #31
    mov      r11, #1
    bic      r6, r6, r11, lsl r12
    add      r0, r0, r12, lsl #2
    str      r12, [sp, #SF_COL]
    bl       idct_col_sub
    ldr      r12, [sp, #SF_COL]
    cmp      r6, #0
    sub      r0, r0, r12, lsl #2
    bne      0b
    b        idct_rows

idct_cols_all:
    .irp i, 1,2,3,4,5,6,7
    tst      r6, #1 << \i
    beq      1f
    add      r0, r0, #4*\i
    bl       idct_col_sub
    sub      r0, r0, #4*\i
    b        2f
1:
    ldr      r1, [r0, #4*\i]
    cmp      r1, #0
    .irp j, 1,2,3,4,5,6,7
    strne    r1, [r0, #4*\i + 32*\j]
    .endr
2:
    .endr

idct_rows:
    ldr      r11, [sp, #SF_ROWS]
    add      r12, r0, #64*4
    cmp      r11, #0
    beq      idct_fill_rows
    str      r12, [sp, #SF_END]
idct_row:
    ldmia    r0, {r1-r8}
    idct_1d
    stmia    r0!, {r1-r8}
    ldmia    r0, {r1-r8}
    idct_1d
    ldr      r12, [sp, #SF_END]
    stmia    r0!, {r1-r8}
    cmp      r0, r12
    bne      idct_row
    b        rl2blk_next

idct_fill_rows:
    @ only column 0 is nonzero: each row is filled with its first value
    .rept 8
    ldr      r1, [r0]
    fill8
    .endr
    b        rl2blk_next

idct_fill_dc:
    @ only the DC coefficient
    ldr      r1, [r0]
    .rept 8
    fill8
    .endr
    b        rl2blk_next

@ full idct of the column at r0, preserves r0 r6
idct_col_sub:
    str      r6, [sp, #SF_MASK]
    str      lr, [sp, #SF_LR]
    ldr      r1, [r0, #32*0]
    ldr      r2, [r0, #32*1]
    ldr      r3, [r0, #32*2]
    ldr      r4, [r0, #32*3]
    ldr      r5, [r0, #32*4]
    ldr      r6, [r0, #32*5]
    ldr      r7, [r0, #32*6]
    ldr      r8, [r0, #32*7]
    idct_1d
    str      r1, [r0, #32*0]
    str      r2, [r0, #32*1]
    str      r3, [r0, #32*2]
    ldr      lr, [sp, #SF_LR]
    str      r4, [r0, #32*3]
    str      r5, [r0, #32*4]
    str      r6, [r0, #32*5]
    ldr      r6, [sp, #SF_MASK]
    str      r7, [r0, #32*6]
    str      r8, [r0, #32*7]
    bx       lr

rl2blk_next:
    ldr      r12, [sp, #SF_CNT]
    ldr      r0, [sp, #SF_BLK]
    ldr      r1, [sp, #SF_RL]
    subs     r12, r12, #1
    add      r0, r0, #64*4
    str      r12, [sp, #SF_CNT]
    str      r0, [sp, #SF_BLK]
    bne      rl2blk_block
    mov      r0, r1
    add      sp, sp, #SF_SIZE
    pop      {r4-r11,pc}
    .ltorg
    ESIZE(mdec_rl2blk_arm, .-mdec_rl2blk_arm)

@ yuv2rgb24() color case:
@  R = Cr * 1434 + bias, G = Cb * -351 + Cr * -728 + bias, B = Cb * 1807 + bias
@  out = usat8((Y << 10 + R/G/B) >> 20), bias = (1 << 19) + (128 << 20)
@ regs: r0 Y row, r1 image, r2 Cr (Cb at +256), r3-r7 constants,
@ r8-r10 R G B (Cr Cb while loading), r11 r12 lr Y/temps (rotated so that
@ the next Y is loaded early)

@ one pixel: y has Y, the next Y is loaded to a (unless nyo is -1)
.macro yuv_pixel y a b io nyo
    add      \a, r10, \y, lsl #10
    add      \b, r9,  \y, lsl #10
    add      \y, r8,  \y, lsl #10
    usat_asr \a, \a, 8, 20
    usat_asr \b, \b, 8, 20
    strb     \a, [r1, #\io+2]
.if \nyo >= 0
    ldr      \a, [r0, #\nyo]
.endif
    usat_asr \y, \y, 8, 20
    strb     \b, [r1, #\io+1]
    strb     \y, [r1, #\io]
.endm

@ 2x2 pixels: Cr at r2+co, Y at r0+yo, output at r1+io
.macro yuv_quad co yo io
    ldr      r10, [r2, #\co+256]       @ Cb
    ldr      r8,  [r2, #\co]           @ Cr
    ldr      r11, [r0, #\yo]
    mla      r9,  r10, r5, r7
    mla      r10, r4, r10, r7          @ B
    mla      r9,  r8,  r6, r9          @ G
    mla      r8,  r3, r8,  r7          @ R
    yuv_pixel r11, r12, lr,  \io,      \yo+4
    yuv_pixel r12, lr,  r11, \io+3,    \yo+32
    yuv_pixel lr,  r11, r12, \io+48,   \yo+36
    yuv_pixel r11, r12, lr,  \io+48+3, -1
.endm

FUNCTION(mdec_yuv2rgb24_arm): @ const int *blk, u8 *image
    push     {r4-r11,lr}
    mov      r2, r0
    add      r0, r0, #64*2*4           @ Y1
    ldr      r3, =1434
    ldr      r4, =1807
    ldr      r5, =-351
    ldr      r6, =-728
    ldr      r7, =(1 << 19) + (128 << 20)
    mov      r12, #8
    str      r12, [sp, #-8]!
0:
    @ 2 lines: 4 quads from Y1/Y3, 4 from Y2/Y4
    yuv_quad  0,  0,       0
    yuv_quad  4,  8,       6
    yuv_quad  8,  16,      12
    yuv_quad 12,  24,      18
    yuv_quad 16,  256,     24
    yuv_quad 20,  256+8,   30
    yuv_quad 24,  256+16,  36
    yuv_quad 28,  256+24,  42
    ldr      r12, [sp]
    add      r0, r0, #8*2*4
    add      r1, r1, #16*3*2
    add      r2, r2, #8*4
    subs     r12, r12, #1
    str      r12, [sp]
    addeq    sp, sp, #8
    popeq    {r4-r11,pc}
    cmp      r12, #4
    addeq    r0, r0, #64*4             @ Y1 -> Y3
    b        0b
    .ltorg
    ESIZE(mdec_yuv2rgb24_arm, .-mdec_yuv2rgb24_arm)

@ yuv2rgb15() color case, like yuv2rgb24 but with 5 bit channels:
@  out = usat5((Y << 10 + R/G/B) >> 23), bias = (1 << 22) + (16 << 23)
@ two pixels are packed per word: r0 | g0 << 5 | b0 << 10 | r1 << 16 ... | stp
@ the bias is an immediate here, so r7 is free as a temp
#define YUV15_BIAS ((1 << 22) + (16 << 23))

@ clamp v to 5 bits at bit 23 (ARMv6), or to 0..31 << 23 masked in place (v5)
.macro clamp5 v
#ifdef HAVE_ARMV6
    usat     \v, #5, \v, asr #23
#else
    cmp      \v, #(1 << 28)
    mvnhs    \v, \v, asr #31
    and      \v, \v, #(31 << 23)
#endif
.endm

@ w |= clamped v at bit fs
.macro pack5 w v fs
#ifdef HAVE_ARMV6
    orr      \w, \w, \v, lsl #\fs
#else
.if (\fs) >= 23
    orr      \w, \w, \v, lsl #((\fs) - 23)
.else
    orr      \w, \w, \v, lsr #(23 - (\fs))
.endif
#endif
.endm

@ one pixel from Y in lr to r11 bits fs..fs+14, next Y to lr (if nyo != -1)
.macro yuv15_pixel fs nyo
    add      r12, r8,  lr, lsl #10
    add      r7,  r9,  lr, lsl #10
    clamp5   r12
    clamp5   r7
    pack5    r11, r12, \fs
    add      r12, r10, lr, lsl #10
.if \nyo >= 0
    ldr      lr, [r0, #\nyo]
.endif
    clamp5   r12
    pack5    r11, r7,  \fs+5
    pack5    r11, r12, \fs+10
.endm

.macro yuv15_quad co yo io
    ldr      r10, [r2, #\co+256]       @ Cb
    ldr      r8,  [r2, #\co]           @ Cr
    ldr      lr,  [r0, #\yo]
    mul      r9,  r10, r5
    mul      r10, r4, r10
    mla      r9,  r8,  r6, r9
    mul      r8,  r3, r8
    ldr      r11, [sp, #4]             @ stp
    add      r10, r10, #YUV15_BIAS     @ B
    add      r9,  r9,  #YUV15_BIAS     @ G
    add      r8,  r8,  #YUV15_BIAS     @ R
    yuv15_pixel 0,  \yo+4
    yuv15_pixel 16, \yo+32
    str      r11, [r1, #\io]
    ldr      r11, [sp, #4]
    yuv15_pixel 0,  \yo+36
    yuv15_pixel 16, -1
    str      r11, [r1, #\io+32]
.endm

FUNCTION(mdec_yuv2rgb15_arm): @ const int *blk, u16 *image, int stp
    push     {r4-r11,lr}
    subs     r2, r2, #0
    movne    r2, #0x80000000
    orrne    r2, r2, #0x8000
    mov      r12, #8
    str      r2,  [sp, #-4]!           @ [sp, #4] stp bits
    str      r12, [sp, #-4]!           @ [sp] counter
    mov      r2, r0
    add      r0, r0, #64*2*4           @ Y1
    ldr      r3, =1434
    ldr      r4, =1807
    ldr      r5, =-351
    ldr      r6, =-728
0:
    yuv15_quad  0,  0,       0
    yuv15_quad  4,  8,       4
    yuv15_quad  8,  16,      8
    yuv15_quad 12,  24,      12
    yuv15_quad 16,  256,     16
    yuv15_quad 20,  256+8,   20
    yuv15_quad 24,  256+16,  24
    yuv15_quad 28,  256+24,  28
    ldr      r12, [sp]
    add      r0, r0, #8*2*4
    add      r1, r1, #16*2*2
    add      r2, r2, #8*4
    subs     r12, r12, #1
    str      r12, [sp]
    addeq    sp, sp, #8
    popeq    {r4-r11,pc}
    cmp      r12, #4
    addeq    r0, r0, #64*4             @ Y1 -> Y3
    b        0b
    .ltorg
    ESIZE(mdec_yuv2rgb15_arm, .-mdec_yuv2rgb15_arm)

#ifdef __ELF__
.section .note.GNU-stack,"",%progbits
#endif
@ vim:filetype=armasm
