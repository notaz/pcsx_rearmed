/*
 * (C) Gražvydas "notaz" Ignotas, 2011
 *
 * This work is licensed under the terms of any of these licenses
 * (at your option):
 *  - GNU GPL, version 2 or later.
 *  - GNU LGPL, version 2.1 or later.
 * See the COPYING file in the top-level directory.
 */

#include "arm_features.h"

#ifdef TEXRELS_FORBIDDEN
.data
.align 2
ptr_ChanBuf:   .word ESYM(ChanBuf)
#endif

.syntax unified
.text
.align 2

.macro load_varadr reg var
#if defined(HAVE_ARMV7) && defined(TEXRELS_FORBIDDEN)
	movw	\reg, #:lower16:(ptr_\var-(1678f+8))
	movt	\reg, #:upper16:(ptr_\var-(1678f+8))
1678:
	ldr	\reg, [pc, \reg]
#elif defined(HAVE_ARMV7) && !defined(__PIC__)
	movw	\reg, #:lower16:ESYM(\var)
	movt	\reg, #:upper16:ESYM(\var)
#else
	ldr	\reg, =ESYM(\var)
#endif
.endm

#ifdef __ARM_NEON__

FUNCTION(mix_chan): @ (int *SSumLR, int count, int lv, int rv)
    vmov.32     d30[0], r2
    vmov.32     d30[1], r3             @ multipliers
    mov         r2, r0
    load_varadr r0, ChanBuf
0:
    vldmia      r0!, {d0-d1}
    vldmia      r2, {d2-d5}
    vmul.s32    d20, d30, d0[0]
    vmul.s32    d21, d30, d0[1]
    vmul.s32    d22, d30, d1[0]
    vmul.s32    d23, d30, d1[1]
    vsra.s32    q1, q10, #14
    vsra.s32    q2, q11, #14
    subs        r1, #4
    blt         mc_finish
    vstmia      r2!, {d2-d5}
    bgt         0b
    nop
    bxeq        lr

mc_finish:
    vstmia      r2!, {d2}
    cmp         r1, #-2
    vstmiage    r2!, {d3}
    cmp         r1, #-1
    vstmiage    r2!, {d4}
    bx          lr


FUNCTION(mix_chan_rvb): @ (int *SSumLR, int count, int lv, int rv, int *rvb)
    vmov.32     d30[0], r2
    vmov.32     d30[1], r3             @ multipliers
    mov         r2, r0
    load_varadr r0, ChanBuf
    ldr         r3, [sp]               @ rvb
0:
    vldmia      r0!, {d0-d1}
    vldmia      r2, {d2-d5}
    vldmia      r3, {d24-d27}
    vmul.s32    d20, d30, d0[0]
    vmul.s32    d21, d30, d0[1]
    vmul.s32    d22, d30, d1[0]
    vmul.s32    d23, d30, d1[1]
    vsra.s32    q1, q10, #14
    vsra.s32    q2, q11, #14
    vsra.s32    q12, q10, #14
    vsra.s32    q13, q11, #14
    subs        r1, #4
    blt         mcr_finish
    vstmia      r2!, {d2-d5}
    vstmia      r3!, {d24-d27}
    bgt         0b
    nop
    bxeq        lr

mcr_finish:
    vstmia      r2!, {d2}
    vstmia      r3!, {d24}
    cmp         r1, #-2
    vstmiage    r2!, {d3}
    vstmiage    r3!, {d25}
    cmp         r1, #-1
    vstmiage    r2!, {d4}
    vstmiage    r3!, {d26}
    bx          lr

#elif defined(HAVE_ARMV5)

FUNCTION(mix_chan): @ (int *SSumLR, int count, int lv, int rv)
    stmfd       sp!, {r4-r8,lr}
    orr         r3, r2, r3, lsl #16
    lsl         r3, #1                 @ packed multipliers << 1
    mov         r2, r0
    load_varadr r0, ChanBuf
0:
    ldmia       r0!, {r4,r5}
    ldmia       r2, {r6-r8,lr}
    lsl         r4, #1                 @ adjust for mul
    lsl         r5, #1
    smlawb      r6, r4, r3, r6
    smlawt      r7, r4, r3, r7
    smlawb      r8, r5, r3, r8
    smlawt      lr, r5, r3, lr
    subs        r1, #2
    blt         mc_finish
    stmia       r2!, {r6-r8,lr}
    bgt         0b
    ldmfdeq     sp!, {r4-r8,pc}

mc_finish:
    stmia       r2!, {r6,r7}
    ldmfd       sp!, {r4-r8,pc}


FUNCTION(mix_chan_rvb): @ (int *SSumLR, int count, int lv, int rv, int *rvb)
    stmfd       sp!, {r4-r8,lr}
    orr         lr, r2, r3, lsl #16
    lsl         lr, #1
    mov         r2, r0
    load_varadr r0, ChanBuf
    ldr         r3, [sp, #6*4]         @ rvb
0:
    ldr         r4, [r0], #4
    ldmia       r2, {r6,r7}
    ldmia       r3, {r8,r12}
    lsl         r4, #1
    smlawb      r6, r4, lr, r6         @ supposedly takes single cycle?
    smlawt      r7, r4, lr, r7
    smlawb      r8, r4, lr, r8
    smlawt      r12,r4, lr, r12
    subs        r1, #1
    stmia       r2!, {r6,r7}
    stmia       r3!, {r8,r12}
    bgt         0b
    ldmfd       sp!, {r4-r8,pc}

#endif

#if defined(HAVE_ARMV5)

@ rd = ssat(rd, 16), t is trashed (pre-ARMv6: lr must be 0x7fff)
.macro ssat16_ rd t
#ifdef HAVE_ARMV6
    ssat        \rd, #16, \rd
#else
    mov         \t, \rd, asr #15
    teq         \t, \rd, asr #31
    eorne       \rd, lr, \rd, asr #31
#endif
.endm

@ adpcm: x[i] = ssat16((nibble << 12 >> shift) + (x[i-1] * f0 >> 6) + (x[i-2] * f1 >> 6))
@ the (x * f) >> 6 terms are smlawb with f << 10, which is exact.
@ Only x[i-1] -> smlawb -> ssat -> x[i] is serial, so the nibble and the
@ x[i-2] term (A) of the next sample are computed while waiting for it.
@ regs: r0 buf + 2 (out), r1 src, r2 f0 << 10, r3 shift + 16, r4 r5 x,
@ r6 r7 bytes, r8 A, r9 temp, r10 count, r12 f1 << 10, lr 0x7fff (pre-ARMv6)

@ 2 samples from byte bc (A of its low nibble already in r8), bn gets the
@ next byte, after this r8 has the A of the next byte's low nibble
@ (last: no next byte)
.macro adpcm_byte bc bn last=0
    smlawb      r5, r2, r4, r8         @ lo: x[i-1] in r4
.if !\last
    ldrb        \bn, [r1], #1
.endif
    and         r9, \bc, #0xf0
    mov         r9, r9, lsl #24
    mov         r9, r9, asr r3
    smlawb      r8, r12, r4, r9        @ A for hi
    ssat16_     r5, r9
    strh        r5, [r0], #2
    smlawb      r4, r2, r5, r8         @ hi
.if !\last
    mov         r9, \bn, lsl #28
    mov         r9, r9, asr r3
    smlawb      r8, r12, r5, r9        @ A for the next lo
.endif
    ssat16_     r4, r9
    strh        r4, [r0], #2
.endm

@ like spu.c decode_block_data(): 28 samples from 14 bytes to buf[2..29],
@ the history (2 previous samples) is buf[0], buf[1]
FUNCTION(decode_block_data_arm): @ (short *buf, const u8 *src, int predict_nr, int shift_factor)
    stmfd       sp!, {r4-r10,lr}
    cmp         r2, #4
    movhi       r2, #0                 @ filters 5-15: all 0 like filter 0
    adr         r12, adpcm_coefs
    ldr         r12, [r12, r2, lsl #2]
    ldrb        r6, [r1], #1
    ldrsh       r5, [r0], #2           @ x[i-2] = buf[0]
    ldrsh       r4, [r0], #2           @ x[i-1] = buf[1]
    mov         r2, r12, lsl #16
    mov         r12, r12, asr #16
    add         r3, r3, #16
    mov         r2, r2, asr #6         @ f0 << 10
    mov         r12, r12, lsl #10      @ f1 << 10
#ifndef HAVE_ARMV6
    mov         lr, #0x7f00
    orr         lr, lr, #0xff
#endif
    mov         r9, r6, lsl #28
    mov         r9, r9, asr r3
    smlawb      r8, r12, r5, r9        @ A for the first lo
    mov         r10, #6
0:
    adpcm_byte  r6, r7
    adpcm_byte  r7, r6
    subs        r10, r10, #1
    bne         0b
    adpcm_byte  r6, r7
    adpcm_byte  r7, r6, 1
    ldmfd       sp!, {r4-r10,pc}

@ f1 << 16 | f0, one cache line
.align 5
adpcm_coefs:
    .word       0, 60, (-52 << 16) | 115, (-55 << 16) | 98, (-60 << 16) | 122

@ dst[i] = buf[pos >> 16], pos += sinc
FUNCTION(interp_loop_none_arm): @ (int *dst, const short *buf, int pos, int sinc, int n)
    ldr         r12, [sp]
    stmfd       sp!, {r4-r6,lr}
    tst         r12, #1
    beq         1f
    mov         lr, r2, lsr #16
    add         lr, r1, lr, lsl #1
    add         r2, r2, r3
    ldrsh       r4, [lr]
    subs        r12, r12, #1
    str         r4, [r0], #4
    popeq       {r4-r6,pc}
1:
    add         r4, r2, r3
    mov         lr, r2, lsr #16
    mov         r6, r4, lsr #16
    add         lr, r1, lr, lsl #1
    add         r6, r1, r6, lsl #1
    add         r2, r4, r3
    ldrsh       r5, [lr]
    ldrsh       r6, [r6]
    subs        r12, r12, #2
    stmia       r0!, {r5,r6}
    bgt         1b
    ldmfd       sp!, {r4-r6,pc}

@ rd = rs & 0xffff (rs < 1 << 25)
.macro low16 rd rs
#ifdef HAVE_ARMV6
    uxth        \rd, \rs
#else
    bic         \rd, \rs, #0x00ff0000
    bic         \rd, \rd, #0x01000000
#endif
.endm

@ dst[i] = (buf[j-2] * (0x10000 - w) + buf[j-1] * w) >> 16, j = pos >> 16,
@ w = pos & 0xffff, pos += sinc
@ computed as (a << 16 + (b - a) * w) >> 16, which can overflow in the
@ middle, but the final value fits in 32 bits, so it's exact (mod 2^32)
FUNCTION(interp_loop_simple_arm): @ (int *dst, const short *buf, int pos, int sinc, int n)
    ldr         r12, [sp]
    stmfd       sp!, {r4-r11,lr}
    sub         r1, r1, #4             @ buf - 2
    tst         r12, #1
    beq         1f
    mov         r4, r2, lsr #16
    add         r4, r1, r4, lsl #1
    ldrsh       r7, [r4]
    ldrsh       r8, [r4, #2]
    low16       r9, r2
    add         r2, r2, r3
    sub         r8, r8, r7
    mov         r7, r7, lsl #16
    mla         r7, r8, r9, r7
    subs        r12, r12, #1
    mov         r7, r7, asr #16
    str         r7, [r0], #4
    popeq       {r4-r11,pc}
1:
    mov         r4, r2, lsr #16
    add         r6, r2, r3             @ pos for the 2nd sample
    add         r4, r1, r4, lsl #1
    mov         r5, r6, lsr #16
    ldrsh       r7, [r4]               @ a0
    add         r5, r1, r5, lsl #1
    ldrsh       r8, [r4, #2]           @ b0
    low16       r9, r2
    ldrsh       r10, [r5]              @ a1
    ldrsh       r11, [r5, #2]          @ b1
    sub         r8, r8, r7
    mov         r7, r7, lsl #16
    mla         r7, r8, r9, r7
    low16       r9, r6
    sub         r11, r11, r10
    mov         r10, r10, lsl #16
    mla         r10, r11, r9, r10
    add         r2, r6, r3
    mov         r7, r7, asr #16
    mov         r10, r10, asr #16
    subs        r12, r12, #2
    stmia       r0!, {r7,r10}
    bgt         1b
    ldmfd       sp!, {r4-r11,pc}


@ rd = ssat16(rd >> sh), t: temp (pre-ARMv6 only)
.macro ssat16_asr rd sh t
#ifdef HAVE_ARMV6
.if \sh
    ssat        \rd, #16, \rd, asr #\sh
.else
    ssat        \rd, #16, \rd
.endif
#else
.if \sh
    mov         \rd, \rd, asr #\sh
.endif
    mov         \t, \rd, asr #15
    teq         \t, \rd, asr #31
    movne       \rd, \rd, asr #31
    eorne       \rd, \rd, #0x7f00
    eorne       \rd, \rd, #0x00ff
#endif
.endm

@ reverb.c MixREVERB() inner loop, n steps without any buffer wraps
@ ctx: vLIN | vRIN << 16, vWALL, vIIR, vCOMB1 | vCOMB2 << 16,
@  vCOMB3 | vCOMB4 << 16, vAPF1 | vAPF2 << 16, VolLeft, VolRight,
@  28 byte offsets from p (order of enum RO_*)
@ ctx is copied to the stack. The coefficient regs are reloaded per phase
@ to have more regs for scheduling. The buffer accesses are in the same
@ order as in the C code (they may alias).
#define S_VLR     0
#define S_C12     12
#define S_C34     16
#define S_VOLL    24
#define S_VOLR    28
#define S_D(i)    (32 + (i) * 4)
#define S_CNT     144
#define S_RVB     148
#define S_SUM     152
#define S_FRAME   156
FUNCTION(reverb_run_arm): @ (const u8 *p, int n, int *SSumLR, const int *RVB, const int *ctx)
    stmfd       sp!, {r4-r11,lr}
    ldr         r12, [sp, #9*4]        @ ctx
    sub         sp, sp, #S_FRAME
    str         r1, [sp, #S_CNT]
    str         r2, [sp, #S_SUM]
    str         r3, [sp, #S_RVB]
    mov         lr, sp
    mov         r11, #36/4
0:
    ldmia       r12!, {r4-r7}
    subs        r11, r11, #1
    stmia       lr!, {r4-r7}
    bgt         0b
    ldmia       sp, {r4,r8,r9}         @ vLIN|vRIN, vWALL, vIIR

1:
    @ same/diff side reflection, r4 vLIN|vRIN, r8 vWALL, r9 vIIR
    ldr         r1, [sp, #S_D(0)]      @ mLSAME - 1
    ldr         r2, [sp, #S_D(1)]
    ldr         r3, [sp, #S_D(2)]
    ldr         r5, [sp, #S_D(3)]
    ldr         r12, [sp, #S_RVB]
    ldr         r6, [sp, #S_D(4)]      @ dLSAME
    ldrsh       r1, [r0, r1]
    ldrsh       r2, [r0, r2]
    ldrsh       r3, [r0, r3]
    ldrsh       r5, [r0, r5]
    ldr         r7, [sp, #S_D(5)]
    ldr         r10, [r12], #16
    ldr         r11, [r12, #-12]
    ldrsh       r6, [r0, r6]
    str         r12, [sp, #S_RVB]
    ldr         r12, [sp, #S_D(6)]
    ldrsh       r7, [r0, r7]
    ssat16_asr  r10, 0, lr
    ssat16_asr  r11, 0, lr
    ldr         lr, [sp, #S_D(7)]
    smulbb      r10, r10, r4           @ Lin
    smulbt      r11, r11, r4           @ Rin
    ldrsh       r12, [r0, r12]
    mov         r1, r1, lsl #14
    ldrsh       lr, [r0, lr]
    mov         r2, r2, lsl #14
    smlabb      r6, r6, r8, r10        @ Lin + dLSAME * vWALL
    smlabb      r7, r7, r8, r11
    mov         r3, r3, lsl #14
    mov         r5, r5, lsl #14
    smlabb      r12, r12, r8, r10
    smlabb      lr, lr, r8, r11
    sub         r6, r6, r1
    sub         r7, r7, r2
    sub         r12, r12, r3
    sub         lr, lr, r5
    mov         r6, r6, asr #15
    mov         r7, r7, asr #15
    mov         r12, r12, asr #15
    mov         lr, lr, asr #15
    mla         r1, r6, r9, r1         @ lsame
    mla         r2, r7, r9, r2         @ rsame
    ldr         r6, [sp, #S_D(8)]      @ mLSAME
    ldr         r7, [sp, #S_D(9)]
    mla         r3, r12, r9, r3        @ ldiff
    mla         r5, lr, r9, r5         @ rdiff
    ldr         r10, [sp, #S_D(10)]
    ldr         r11, [sp, #S_D(11)]
    ssat16_asr  r1, 14, lr
    ssat16_asr  r2, 14, lr
    ldr         r4, [sp, #S_D(12)]     @ mLCOMB1
    ldr         r8, [sp, #S_D(13)]
    ssat16_asr  r3, 14, lr
    ssat16_asr  r5, 14, lr
    ldr         r9, [sp, #S_D(14)]
    ldr         r12, [sp, #S_D(15)]
    strh        r1, [r0, r6]
    strh        r2, [r0, r7]
    strh        r3, [r0, r10]
    strh        r5, [r0, r11]

    @ comb, r5 vCOMB1|2, r6 vCOMB3|4, r7 vAPF1|2
    ldr         r1, [sp, #S_D(16)]     @ mRCOMB1
    ldr         r2, [sp, #S_D(17)]
    ldrsh       r4, [r0, r4]
    ldrsh       r8, [r0, r8]
    ldr         r3, [sp, #S_D(18)]
    ldr         lr, [sp, #S_D(19)]
    ldrsh       r9, [r0, r9]
    ldrsh       r12, [r0, r12]
    ldr         r5, [sp, #S_C12]
    ldrsh       r1, [r0, r1]
    ldrsh       r2, [r0, r2]
    ldrd        r6, r7, [sp, #S_C34]
    ldrsh       r3, [r0, r3]
    ldrsh       lr, [r0, lr]
    smulbb      r4, r4, r5
    smulbb      r1, r1, r5
    smlabt      r4, r8, r5, r4
    smlabt      r1, r2, r5, r1
    smlabb      r4, r9, r6, r4
    smlabb      r1, r3, r6, r1
    ldr         r8, [sp, #S_D(20)]     @ mLAPF1 - dAPF1
    ldr         r9, [sp, #S_D(21)]
    smlabt      r4, r12, r6, r4        @ Lout
    smlabt      r1, lr, r6, r1         @ Rout
    ldr         r12, [sp, #S_D(22)]    @ mLAPF1
    ldr         lr, [sp, #S_D(23)]

    @ all-pass 1
    ldrsh       r10, [r0, r8]
    ldrsh       r11, [r0, r9]
    ldr         r2, [sp, #S_D(24)]     @ mLAPF2 - dAPF2
    ldr         r3, [sp, #S_D(25)]
    smulbb      r10, r10, r7
    smulbb      r11, r11, r7
    ldr         r5, [sp, #S_D(26)]     @ mLAPF2
    ldr         r6, [sp, #S_D(27)]
    sub         r4, r4, r10
    sub         r1, r1, r11
    ssat16_asr  r4, 14, r10
    ssat16_asr  r1, 14, r10
    strh        r4, [r0, r12]
    strh        r1, [r0, lr]
    ldrsh       r10, [r0, r8]
    ldrsh       r11, [r0, r9]
    ldr         r12, [sp, #S_VOLL]
    ldr         lr, [sp, #S_VOLR]
    mov         r10, r10, lsl #14
    mov         r11, r11, lsl #14
    smlabb      r4, r4, r7, r10
    smlabb      r1, r1, r7, r11

    @ all-pass 2
    ldrsh       r10, [r0, r2]
    ldrsh       r11, [r0, r3]
    ldr         r8, [sp, #S_SUM]
    smulbt      r10, r10, r7
    smulbt      r11, r11, r7
    sub         r4, r4, r10
    sub         r1, r1, r11
    ssat16_asr  r4, 14, r10
    ssat16_asr  r1, 14, r10
    strh        r4, [r0, r5]
    strh        r1, [r0, r6]
    ldrsh       r10, [r0, r2]
    ldrsh       r11, [r0, r3]
    ldmia       r8, {r2,r3,r5,r6}      @ SSumLR
    mov         r10, r10, lsl #14
    mov         r11, r11, lsl #14
    smlabt      r4, r4, r7, r10
    smlabt      r1, r1, r7, r11

    @ output
    add         r0, r0, #2
    mov         r4, r4, asr #14
    mov         r1, r1, asr #14
    mul         r4, r12, r4
    mul         r1, lr, r1
    ldr         r9, [sp, #S_CNT]
    add         r2, r2, r4, asr #15
    add         r3, r3, r1, asr #15
    add         r5, r5, r4, asr #15
    add         r6, r6, r1, asr #15
    stmia       r8!, {r2,r3,r5,r6}
    subs        r9, r9, #1
    str         r8, [sp, #S_SUM]
    str         r9, [sp, #S_CNT]
    ldmia       sp, {r4,r8,r9}         @ vLIN|vRIN, vWALL, vIIR
    bgt         1b

    add         sp, sp, #S_FRAME
    ldmfd       sp!, {r4-r11,pc}

#endif /* HAVE_ARMV5 */

#ifdef __ELF__
.section .note.GNU-stack,"",%progbits
#endif
@ vim:filetype=armasm
