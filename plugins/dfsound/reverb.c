/***************************************************************************
                          reverb.c  -  description
                             -------------------
    begin                : Wed May 15 2002
    copyright            : (C) 2002 by Pete Bernert
    email                : BlackDove@addcom.de

 Portions (C) Gražvydas "notaz" Ignotas, 2010-2011
 Portions (C) SPU2-X, gigaherz, Pcsx2 Development Team

 ***************************************************************************/
/***************************************************************************
 *                                                                         *
 *   This program is free software; you can redistribute it and/or modify  *
 *   it under the terms of the GNU General Public License as published by  *
 *   the Free Software Foundation; either version 2 of the License, or     *
 *   (at your option) any later version. See also the license.txt file for *
 *   additional informations.                                              *
 *                                                                         *
 ***************************************************************************/

#include "stdafx.h"
#include "spu.h"
#include <assert.h>

#define _IN_REVERB

// will be included from spu.c
#ifdef _IN_SPU

////////////////////////////////////////////////////////////////////////
// START REVERB
////////////////////////////////////////////////////////////////////////

INLINE void StartREVERB(int ch)
{
 if(spu.s_chan[ch].bReverb && (spu.spuCtrl&0x80))      // reverb possible?
  {
   spu.s_chan[ch].bRVBActive=!!spu_config.iUseReverb;
  }
 else spu.s_chan[ch].bRVBActive=0;                     // else -> no reverb
}

////////////////////////////////////////////////////////////////////////

INLINE int rvb_wrap(int ofs, int space)
{
#if 0
 int mask = (0x3ffff - ofs) >> 31;
 ofs = ofs - (space & mask);
#else
 if (ofs >= 0x40000)
  ofs -= space;
#endif
 //assert(ofs >= 0x40000 - space);
 //assert(ofs < 0x40000);
 return ofs;
}

INLINE int rvb2ram_offs(int curr, int space, int ofs)
{
 ofs += curr;
 return rvb_wrap(ofs, space);
}

// get_buffer content helper: takes care about wraps
#define g_buffer(var) \
 ((int)(signed short)LE16TOH(spuMem[rvb2ram_offs(curr_addr, space, var)]))

// saturate iVal and store it as var
#define s_buffer_w(var, iVal) \
 ssat32_to_16(iVal); \
 spuMem[rvb2ram_offs(curr_addr, space, var)] = HTOLE16(iVal)

////////////////////////////////////////////////////////////////////////

#if 0
static void reverb_interpolate(sample_buf_rvb *sb, int curr_addr,
  int out0[2], int out1[2])
{
 int spos = (curr_addr - 3) & 3;
 int dpos = curr_addr & 3;
 int i;

 for (i = 0; i < 2; i++)
  sb->sample[i][dpos] = sb->sample[i][4 | dpos] = out0[i];

 // mednafen uses some 20 coefs here, we just reuse gauss [0] and [128]
 for (i = 0; i < 2; i++)
 {
  const int *s;
  s = &sb->sample[i][spos];
  out0[i] = (s[0] * 0x12c7 + s[1] * 0x59b3 + s[2] * 0x1307) >> 15;
  out1[i] = (s[0] * 0x019c + s[1] * 0x3def + s[2] * 0x3e4c + s[3] * 0x01a8) >> 15;
 }
}
#endif

// offsets (in halfwords from curr_addr) of the reverb buffer accesses
enum {
 RO_MLSAME_M2, RO_MRSAME_M2, RO_MLDIFF_M2, RO_MRDIFF_M2,
 RO_DLSAME, RO_DRSAME, RO_DLDIFF, RO_DRDIFF,
 RO_MLSAME, RO_MRSAME, RO_MLDIFF, RO_MRDIFF,
 RO_MLCOMB1, RO_MLCOMB2, RO_MLCOMB3, RO_MLCOMB4,
 RO_MRCOMB1, RO_MRCOMB2, RO_MRCOMB3, RO_MRCOMB4,
 RO_MLAPF1_D, RO_MRAPF1_D, RO_MLAPF1, RO_MRAPF1,
 RO_MLAPF2_D, RO_MRAPF2_D, RO_MLAPF2, RO_MRAPF2,
 RO_CNT
};

#ifdef HAVE_ARMV5
// arm_utils.S, the inner loop below
void reverb_run_arm(const unsigned char *p, int n, int *SSumLR, const int *RVB,
  const int *ctx);
#endif

// The accesses are at curr_addr + offset, wrapping to StartAddr once past
// 0x40000. The samples are processed in runs where nothing wraps, so that
// within a run all accesses are at fixed distances from the current
// position, kept as byte deltas in d[].
static void MixREVERB(int *SSumLR, int *RVB, int ns_to, int curr_addr,
  int do_filter)
{
 unsigned short *spuMem = spu.spuMem;
 const REVERBInfo *rvb = spu.rvb;
 int space = 0x40000 - rvb->StartAddr;
 int vCOMB1 = rvb->vCOMB1 >> 1, vCOMB2 = rvb->vCOMB2 >> 1;
 int vCOMB3 = rvb->vCOMB3 >> 1, vCOMB4 = rvb->vCOMB4 >> 1;
 int vAPF1 = rvb->vAPF1 >> 1, vAPF2 = rvb->vAPF2 >> 1;
 int vLIN = rvb->vLIN >> 1, vRIN = rvb->vRIN >> 1;
 int vWALL = rvb->vWALL >> 1;
 int vIIR = rvb->vIIR;
 int ofs[RO_CNT], ctx[8 + RO_CNT], *d = ctx + 8;
 int i, n, left = ns_to / 2;

 ofs[RO_MLSAME_M2] = rvb->mLSAME + space - 1;
 ofs[RO_MRSAME_M2] = rvb->mRSAME + space - 1;
 ofs[RO_MLDIFF_M2] = rvb->mLDIFF + space - 1;
 ofs[RO_MRDIFF_M2] = rvb->mRDIFF + space - 1;
 for (i = RO_MLSAME_M2; i <= RO_MRDIFF_M2; i++)
  if (ofs[i] >= space) ofs[i] -= space;
 ofs[RO_DLSAME] = rvb->dLSAME;   ofs[RO_DRSAME] = rvb->dRSAME;
 ofs[RO_DLDIFF] = rvb->dLDIFF;   ofs[RO_DRDIFF] = rvb->dRDIFF;
 ofs[RO_MLSAME] = rvb->mLSAME;   ofs[RO_MRSAME] = rvb->mRSAME;
 ofs[RO_MLDIFF] = rvb->mLDIFF;   ofs[RO_MRDIFF] = rvb->mRDIFF;
 ofs[RO_MLCOMB1] = rvb->mLCOMB1; ofs[RO_MLCOMB2] = rvb->mLCOMB2;
 ofs[RO_MLCOMB3] = rvb->mLCOMB3; ofs[RO_MLCOMB4] = rvb->mLCOMB4;
 ofs[RO_MRCOMB1] = rvb->mRCOMB1; ofs[RO_MRCOMB2] = rvb->mRCOMB2;
 ofs[RO_MRCOMB3] = rvb->mRCOMB3; ofs[RO_MRCOMB4] = rvb->mRCOMB4;
 ofs[RO_MLAPF1_D] = rvb->mLAPF1_dAPF1; ofs[RO_MRAPF1_D] = rvb->mRAPF1_dAPF1;
 ofs[RO_MLAPF1] = rvb->mLAPF1;   ofs[RO_MRAPF1] = rvb->mRAPF1;
 ofs[RO_MLAPF2_D] = rvb->mLAPF2_dAPF2; ofs[RO_MRAPF2_D] = rvb->mRAPF2_dAPF2;
 ofs[RO_MLAPF2] = rvb->mLAPF2;   ofs[RO_MRAPF2] = rvb->mRAPF2;

 // for reverb_run_arm()
 ctx[0] = (vLIN & 0xffff) | (vRIN << 16);
 ctx[1] = vWALL;
 ctx[2] = vIIR;
 ctx[3] = (vCOMB1 & 0xffff) | (vCOMB2 << 16);
 ctx[4] = (vCOMB3 & 0xffff) | (vCOMB4 << 16);
 ctx[5] = (vAPF1 & 0xffff) | (vAPF2 << 16);
 ctx[6] = rvb->VolLeft;
 ctx[7] = rvb->VolRight;

 for (; left > 0; left -= n)
 {
  const unsigned char *p;
  n = left;
  if (n > 0x40000 - curr_addr)
   n = 0x40000 - curr_addr;
  for (i = 0; i < RO_CNT; i++) {
   int a = rvb2ram_offs(curr_addr, space, ofs[i]);
   if (n > 0x40000 - a)
    n = 0x40000 - a;
   d[i] = (a - curr_addr) * 2;
  }
  p = (const unsigned char *)(spuMem + curr_addr);
  curr_addr += n;
  curr_addr = rvb_wrap(curr_addr, space);

#ifdef HAVE_ARMV5
  reverb_run_arm(p, n, SSumLR, RVB, ctx);
  SSumLR += n * 4;
  RVB += n * 4;
#else
  {
  int j;
  #define rd(i) ((int)(signed short)LE16TOH(*(const unsigned short *)(p + d[i])))
  #define wr(i, v) ssat32_to_16(v); *(unsigned short *)(p + d[i]) = HTOLE16(v)
  for (j = 0; j < n; j++, p += 2)
  {
   int Lin = RVB[0];
   int Rin = RVB[1];
   int mlsame_m2 = rd(RO_MLSAME_M2) << (15-1);
   int mrsame_m2 = rd(RO_MRSAME_M2) << (15-1);
   int mldiff_m2 = rd(RO_MLDIFF_M2) << (15-1);
   int mrdiff_m2 = rd(RO_MRDIFF_M2) << (15-1);
   int Lout, Rout;
   RVB += 4; // every other input sample

   ssat32_to_16(Lin); Lin *= vLIN;
   ssat32_to_16(Rin); Rin *= vRIN;

   // from nocash psx-spx
   mlsame_m2 += ((Lin + rd(RO_DLSAME) * vWALL - mlsame_m2) >> 15) * vIIR;
   mrsame_m2 += ((Rin + rd(RO_DRSAME) * vWALL - mrsame_m2) >> 15) * vIIR;
   mldiff_m2 += ((Lin + rd(RO_DLDIFF) * vWALL - mldiff_m2) >> 15) * vIIR;
   mrdiff_m2 += ((Rin + rd(RO_DRDIFF) * vWALL - mrdiff_m2) >> 15) * vIIR;
   mlsame_m2 >>= (15-1); wr(RO_MLSAME, mlsame_m2);
   mrsame_m2 >>= (15-1); wr(RO_MRSAME, mrsame_m2);
   mldiff_m2 >>= (15-1); wr(RO_MLDIFF, mldiff_m2);
   mrdiff_m2 >>= (15-1); wr(RO_MRDIFF, mrdiff_m2);

   Lout = vCOMB1 * rd(RO_MLCOMB1) + vCOMB2 * rd(RO_MLCOMB2)
        + vCOMB3 * rd(RO_MLCOMB3) + vCOMB4 * rd(RO_MLCOMB4);
   Rout = vCOMB1 * rd(RO_MRCOMB1) + vCOMB2 * rd(RO_MRCOMB2)
        + vCOMB3 * rd(RO_MRCOMB3) + vCOMB4 * rd(RO_MRCOMB4);

   preload(SSumLR + 64*2/4);

   Lout -= vAPF1 * rd(RO_MLAPF1_D); Lout >>= (15-1);
   Rout -= vAPF1 * rd(RO_MRAPF1_D); Rout >>= (15-1);
   wr(RO_MLAPF1, Lout);
   wr(RO_MRAPF1, Rout);
   Lout = Lout * vAPF1 + (rd(RO_MLAPF1_D) << (15-1));
   Rout = Rout * vAPF1 + (rd(RO_MRAPF1_D) << (15-1));

   preload(RVB + 64*2/4);

   Lout -= vAPF2 * rd(RO_MLAPF2_D); Lout >>= (15-1);
   Rout -= vAPF2 * rd(RO_MRAPF2_D); Rout >>= (15-1);
   wr(RO_MLAPF2, Lout);
   wr(RO_MRAPF2, Rout);
   Lout = Lout * vAPF2 + (rd(RO_MLAPF2_D) << (15-1));
   Rout = Rout * vAPF2 + (rd(RO_MRAPF2_D) << (15-1));

   Lout = (Lout >> (15-1)) * rvb->VolLeft  >> 15;
   Rout = (Rout >> (15-1)) * rvb->VolRight >> 15;

   SSumLR[0] += Lout;
   SSumLR[1] += Rout;
   SSumLR[2] += Lout;
   SSumLR[3] += Rout;
   SSumLR += 4;
  }
  #undef rd
  #undef wr
  }
#endif
 }
}

static void MixREVERB_off(int *SSumLR, int ns_to, int curr_addr)
{
 const REVERBInfo *rvb = spu.rvb;
 unsigned short *spuMem = spu.spuMem;
 int space = 0x40000 - rvb->StartAddr;
 int vAPF1 = rvb->vAPF1 >> 1, vAPF2 = rvb->vAPF2 >> 1;
 int Lout, Rout, ns;

 if (vAPF1 || vAPF2)
 {
  for (ns = 0; ns < ns_to * 2; )
  {
   int lapf1 = g_buffer(rvb->mLAPF1_dAPF1);
   int rapf1 = g_buffer(rvb->mRAPF1_dAPF1);
   int lapf2 = g_buffer(rvb->mLAPF2_dAPF2);
   int rapf2 = g_buffer(rvb->mRAPF2_dAPF2);
   preload(SSumLR + ns + 64*2/4 - 4);

   Lout = Rout = 0; // but should be COMB?

   Lout -= vAPF1 * lapf1; Lout >>= (15-1);
   Rout -= vAPF1 * rapf1; Rout >>= (15-1);
   Lout = Lout * vAPF1 + (lapf1 << (15-1));
   Rout = Rout * vAPF1 + (rapf1 << (15-1));

   Lout -= vAPF2 * lapf2; Lout >>= (15-1);
   Rout -= vAPF2 * rapf2; Rout >>= (15-1);
   Lout = Lout * vAPF2 + (lapf2 << (15-1));
   Rout = Rout * vAPF2 + (rapf2 << (15-1));

   Lout = (Lout >> (15-1)) * rvb->VolLeft  >> 15;
   Rout = (Rout >> (15-1)) * rvb->VolRight >> 15;

   SSumLR[ns++] += Lout;
   SSumLR[ns++] += Rout;
   SSumLR[ns++] += Lout;
   SSumLR[ns++] += Rout;

   curr_addr++;
   if (curr_addr >= 0x40000) curr_addr = rvb->StartAddr;
  }
 }
 else
 {
  for (ns = 0; ns < ns_to * 2; )
  {
   preload(SSumLR + ns + 64*2/4 - 4);

   Lout = g_buffer(rvb->mLAPF2_dAPF2);
   Rout = g_buffer(rvb->mRAPF2_dAPF2);

   Lout = (Lout * rvb->VolLeft)  >> 15;
   Rout = (Rout * rvb->VolRight) >> 15;

   SSumLR[ns++] += Lout;
   SSumLR[ns++] += Rout;
   SSumLR[ns++] += Lout;
   SSumLR[ns++] += Rout;

   curr_addr++;
   if (curr_addr >= 0x40000) curr_addr = rvb->StartAddr;
  }
 }
}

static void REVERBPrep(void)
{
 REVERBInfo *rvb = spu.rvb;
 int space, t;

 t = regAreaGet(H_SPUReverbAddr);
 if (t == 0xFFFF || t <= 0x200)
  spu.rvb->StartAddr = spu.rvb->CurrAddr = 0;
 else if (spu.rvb->StartAddr != (t << 2))
  spu.rvb->StartAddr = spu.rvb->CurrAddr = t << 2;

 space = 0x40000 - rvb->StartAddr;

 #define prep_offs(v, r) \
   t = spu.regArea[(0x1c0 + r) >> 1] * 4; \
   while (t >= space) \
     t -= space; \
   rvb->v = t
 #define prep_offs2(d, r1, r2) \
   t = spu.regArea[(0x1c0 + r1) >> 1] * 4; \
   t -= spu.regArea[(0x1c0 + r2) >> 1] * 4; \
   while (t < 0) \
     t += space; \
   while (t >= space) \
     t -= space; \
   rvb->d = t

 prep_offs(mLSAME,  0x14);
 prep_offs(mRSAME,  0x16);
 prep_offs(mLCOMB1, 0x18);
 prep_offs(mRCOMB1, 0x1a);
 prep_offs(mLCOMB2, 0x1c);
 prep_offs(mRCOMB2, 0x1e);
 prep_offs(dLSAME,  0x20);
 prep_offs(dRSAME,  0x22);
 prep_offs(mLDIFF,  0x24);
 prep_offs(mRDIFF,  0x26);
 prep_offs(mLCOMB3, 0x28);
 prep_offs(mRCOMB3, 0x2a);
 prep_offs(mLCOMB4, 0x2c);
 prep_offs(mRCOMB4, 0x2e);
 prep_offs(dLDIFF,  0x30);
 prep_offs(dRDIFF,  0x32);
 prep_offs(mLAPF1,  0x34);
 prep_offs(mRAPF1,  0x36);
 prep_offs(mLAPF2,  0x38);
 prep_offs(mRAPF2,  0x3a);
 prep_offs2(mLAPF1_dAPF1, 0x34, 0);
 prep_offs2(mRAPF1_dAPF1, 0x36, 0);
 prep_offs2(mLAPF2_dAPF2, 0x38, 2);
 prep_offs2(mRAPF2_dAPF2, 0x3a, 2);

#undef prep_offs
#undef prep_offs2
 rvb->dirty = 0;
}

INLINE void REVERBDo(int *SSumLR, int *RVB, int ns_to, int curr_addr)
{
 if (spu.spuCtrl & 0x80)                               // -> reverb on? oki
 {
  MixREVERB(SSumLR, RVB, ns_to, curr_addr, 0); //spu.interpolation > 1);
 }
 else if (spu.rvb->VolLeft || spu.rvb->VolRight)
 {
  MixREVERB_off(SSumLR, ns_to, curr_addr);
 }
}

////////////////////////////////////////////////////////////////////////

#endif

// vim:shiftwidth=1:expandtab
