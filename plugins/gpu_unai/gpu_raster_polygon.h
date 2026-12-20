/***************************************************************************
*   Copyright (C) 2010 PCSX4ALL Team                                      *
*   Copyright (C) 2010 Unai                                               *
*                                                                         *
*   This program is free software; you can redistribute it and/or modify  *
*   it under the terms of the GNU General Public License as published by  *
*   the Free Software Foundation; either version 2 of the License, or     *
*   (at your option) any later version.                                   *
*                                                                         *
*   This program is distributed in the hope that it will be useful,       *
*   but WITHOUT ANY WARRANTY; without even the implied warranty of        *
*   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the         *
*   GNU General Public License for more details.                          *
*                                                                         *
*   You should have received a copy of the GNU General Public License     *
*   along with this program; if not, write to the                         *
*   Free Software Foundation, Inc.,                                       *
*   51 Franklin Street, Fifth Floor, Boston, MA 02111-1307 USA.           *
***************************************************************************/

#ifndef __GPU_UNAI_GPU_RASTER_POLYGON_H__
#define __GPU_UNAI_GPU_RASTER_POLYGON_H__

//senquack - NOTE: GPU Unai poly routines have been rewritten/adapted
// from DrHell routines to fix multiple issues. See README_senquack.txt

///////////////////////////////////////////////////////////////////////////////
// Shared poly vertex buffer, able to handle 3 or 4-pt polys of any type.
///////////////////////////////////////////////////////////////////////////////

struct PolyVertex {
	s32 x, y; // Sign-extended 11-bit X,Y coords
	union {
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
		struct { u8 pad[2], v, u; } tex; // Texture coords (if used)
#else
		struct { u8 u, v, pad[2]; } tex; // Texture coords (if used)
#endif
		u32 tex_word;
	};
	union {
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
		struct { u8 pad, b, g, r; } col; // 24-bit RGB color (if used)
#else
		struct { u8 r, g, b, pad; } col; // 24-bit RGB color (if used)
#endif
		u32 col_word;
	};
};

enum PolyAttribute {
	POLYATTR_TEXTURE = (1 << 0),
	POLYATTR_GOURAUD = (1 << 1)
};

enum PolyType {
	POLYTYPE_F  = 0,
	POLYTYPE_FT = (POLYATTR_TEXTURE),
	POLYTYPE_G  = (POLYATTR_GOURAUD),
	POLYTYPE_GT = (POLYATTR_TEXTURE | POLYATTR_GOURAUD)
};

///////////////////////////////////////////////////////////////////////////////
// polyInitVertexBuffer()
// Fills vbuf[] array with data from any type of poly draw-command packet.
///////////////////////////////////////////////////////////////////////////////
static void polyInitVertexBuffer(PolyVertex *vbuf, const PtrUnion packet, PolyType ptype, u32 is_quad)
{
	bool texturing = ptype & POLYATTR_TEXTURE;
	bool gouraud   = ptype & POLYATTR_GOURAUD;

	int vert_stride = 1; // Stride of vertices in cmd packet, in 32-bit words
	if (texturing)
		vert_stride++;
	if (gouraud)
		vert_stride++;

	int num_verts = (is_quad) ? 4 : 3;
	le32_t *ptr;

	// X,Y coords
	ptr = &packet.U4[1];
	for (int i=0;  i < num_verts; ++i, ptr += vert_stride) {
		u32 coords = le32_to_u32(*ptr);
		vbuf[i].x = GPU_EXPANDSIGN(coords);
		vbuf[i].y = GPU_EXPANDSIGN(coords >> 16);
	}

	// U,V texture coords (if applicable)
	if (texturing) {
		ptr = &packet.U4[2];
		for (int i=0;  i < num_verts; ++i, ptr += vert_stride)
			vbuf[i].tex_word = le32_to_u32(*ptr);
	}

	// Colors (if applicable)
	if (gouraud) {
		ptr = &packet.U4[0];
		for (int i=0;  i < num_verts; ++i, ptr += vert_stride)
			vbuf[i].col_word = le32_to_u32(*ptr);
	}
}

///////////////////////////////////////////////////////////////////////////////
// Triangle setup, ported from gpu_neon (psx_gpu.c and the simd/asm
// compute_all_gradients(), see also psx_gpu_standard.c for a simpler
// version of the same logic), which matches the hardware:
// - attributes (u, v, r, g, b) are evaluated from plane equations anchored at
//   the leftmost vertex, with x/y gradients computed with 12 fractional bits
//   from a single reciprocal of the triangle area,
// - edges are stepped with 32 fractional bits using a 1/height table,
//   anchored at the vertices gpu_neon uses, so that the rounding is the same.
// The inner drivers still step u, v with 10 and r, g, b with 8 fractional
// bits (instead of 12), so the results can deviate a bit along longer spans.
///////////////////////////////////////////////////////////////////////////////

// (1 << 51) / height reciprocals, normalized, in the format of
// gpu_neon's reciprocal_table: (reciprocal << 10) | shift
static u32 poly_edge_recip[CHKMAX_Y];

static void polyInitTables(void)
{
	for (u32 h = 1; h < CHKMAX_Y; h++) {
		u32 s = __builtin_clz(h);
		u32 hn = h << s;
		u32 r = (u32)(((1ull << 51) + (hn - 1)) / hn);
		poly_edge_recip[h] = (r << 10) | (s - 19);
	}
}

// Reciprocal of the (doubled) triangle area, the only division per triangle.
// Same result as gpu_neon's asm/simd versions use (except for very rare
// rounding differences of the double precision division):
//  floor(((1 << 62) + (an & ~0x3ff)) / an), an = area << clz(area)
GPU_INLINE u32 polyAreaRecip(u32 area, u32 &shift)
{
	u32 s = __builtin_clz(area);
	u32 an = area << s;
	shift = s;
#if defined(GPU_UNAI_USE_FLOATMATH)
	return (u32)(((double)(1ull << 62) + (double)(an & ~0x3ffu)) / (double)an);
#elif defined(__SIZEOF_POINTER__) && __SIZEOF_POINTER__ >= 8
	return (u32)(((1ull << 62) + (an & ~0x3ffu)) / an);
#else
	// No fast 64bit division, so refine an estimate from the edge table
	// (~8 bits) with 2 Newton-Raphson iterations, then make it exact.
	u32 r = (poly_edge_recip[an >> 23] >> 10) << 11;
	s64 e;
	e = (s64)((1ull << 62) - (u64)an * r);
	r += (s32)(((s64)r * (s32)(e >> 23)) >> 39);
	e = (s64)((1ull << 62) - (u64)an * r);
	r += (s32)(((s64)r * (s32)(e >> 16)) >> 46);
	e = (s64)((1ull << 62) - (u64)an * r);
	while (e < 0)        { r--; e += an; }
	while (e >= (s64)an) { r++; e -= an; }
	// + 1 if e + (an & ~0x3ff) >= an, without overflowing
	return r + ((u32)e >= (an & 0x3ffu));
#endif
}

// gradient in 16.16 (with 12 fractional bits like gpu_neon) from the
// "gradient area" g, area_sign is the sign of the area with the same
// vertex order
GPU_INLINE s32 polyGradient(s32 g, s32 area_sign, u32 recip, u32 shift)
{
	u32 m = (u32)(((u64)((u32)abs(g) << 13) * recip) >> 32) >> (31 - shift);
	m <<= 4;
	return ((g ^ area_sign) < 0) ? -(s32)m : (s32)m;
}

// 16.16 increment to fewer fractional bits for the inner drivers.
// Colors are rounded towards zero, so that they never overshoot what the
// hardware would interpolate to (could wrap around near 0/255), u, v are
// rounded to nearest (they wrap anyway), which deviates less.
GPU_INLINE s32 polyIncShiftTz(s32 v, int bits)
{
	return v < 0 ? -(-v >> bits) : v >> bits;
}

GPU_INLINE s32 polyIncShiftRn(s32 v, int bits)
{
	return (v + (1 << (bits - 1))) >> bits;
}

// Packed 8.8 Gouraud increment. Except for the ARMv6 version (adds each
// lane separately), gcol_t addition carries between the lanes, so pack
// the increments as one signed number then, which makes the carries of
// negative increments cancel out instead of spilling into the next color.
GPU_INLINE gcol_t polyGouraudInc(s32 dr, s32 dg, s32 db)
{
	gcol_t inc;
#if defined(HAVE_ARMV6)
	inc = (gcol_t){{ (u16)dr, (u16)dg, (u16)db, 0 }};
#elif defined(__SIZEOF_SIZE_T__) && __SIZEOF_SIZE_T__ == 4
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
	inc.raw32[0] = ((u32)dr << 16) + (u32)dg;
	inc.raw32[1] = (u32)db << 16;
#else
	inc.raw32[0] = (u32)dr + ((u32)dg << 16);
	inc.raw32[1] = (u32)db;
#endif
#else
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
	inc.raw = ((u64)(s64)dr << 48) + ((u64)(s64)dg << 32) + ((u64)(s64)db << 16);
#else
	inc.raw = (u64)(s64)dr + ((u64)(s64)dg << 16) + ((u64)(s64)db << 32);
#endif
#endif
	return inc;
}

GPU_INLINE s32 polyAttr(const PolyVertex *v, int i)
{
	switch (i) {
	case 0:  return v->tex.u;
	case 1:  return v->tex.v;
	case 2:  return v->col.r;
	case 3:  return v->col.g;
	default: return v->col.b;
	}
}

struct PolyVtx { s32 x, y; };

// x of an edge with 32 fractional bits, rounded up like in gpu_neon
struct PolyEdge { s64 x, dx; };

// The edge from p to q, anchored at p: x(y) = x0 + |y - p.y| * dx.
// Sets it up for the top-down row y.
GPU_INLINE void polyEdgeInit(PolyEdge &e, const PolyVtx &p, const PolyVtx &q, s32 y)
{
	s32 h = q.y - p.y, dist = y - p.y;
	if (h < 0) { h = -h; dist = -dist; }
	u32 rt = poly_edge_recip[h];
	s32 r = rt >> 10, sh = rt & 0x1f;
	s32 d = (q.x - p.x) * r;
	e.x = ((s64)((h - 1) + p.x * h) * r + (s64)d * dist) << sh;
	e.dx = (s64)(q.y > p.y ? d : -d) << sh;
}

///////////////////////////////////////////////////////////////////////////////
// polyDrawTriangle()
//  Draws the triangle tri[0..2], interpolating the attributes of TYPE.
///////////////////////////////////////////////////////////////////////////////
template<int TYPE>
static void polyDrawTriangle(const PolyVertex *tri, const PP gpuPolySpanDriver)
{
	const int texturing = TYPE & POLYATTR_TEXTURE;
	const int gouraud   = TYPE & POLYATTR_GOURAUD;
	const int a_first = texturing ? 0 : 2;
	const int a_end   = gouraud ? 5 : 2;
	const PolyVertex *a = &tri[0], *b = &tri[1], *c = &tri[2], *t;

	s32 area0 = (b->x - a->x) * (c->y - b->y) - (c->x - b->x) * (b->y - a->y);
	if (area0 == 0)
		return;

	// same sort as gpu_neon to get the same base vertex 'a' on x ties,
	// area tracks the area sign of the current a, b, c order
	s32 area = area0;
	#define POLY_VSWAP(p_, q_) { t = p_; p_ = q_; q_ = t; area = -area; }
	if (b->y < a->y)
		POLY_VSWAP(a, b);
	if (c->y < b->y) {
		POLY_VSWAP(b, c);
		if (b->y < a->y)
			POLY_VSWAP(a, b);
	}
	s32 y_top = a->y, y_bottom = c->y;
	if (y_bottom - y_top >= CHKMAX_Y)
		return;
	if (area0 < 0)
		POLY_VSWAP(a, c);
	if (b->x < a->x)
		POLY_VSWAP(a, b);
	if (c->x < b->x) {
		POLY_VSWAP(b, c);
		if (b->x < a->x)
			POLY_VSWAP(a, b);
	}
	#undef POLY_VSWAP
	if (c->x - a->x >= CHKMAX_X)
		return;

	s32 x_off = GPU_EXPANDSIGN(a->x + gpu_unai.DrawingOffset[0]) - a->x;
	s32 y_off = GPU_EXPANDSIGN(y_top + gpu_unai.DrawingOffset[1]) - y_top;

	s32 xmin, xmax, ymin, ymax;
	xmin = gpu_unai.DrawingArea[0];  xmax = gpu_unai.DrawingArea[2];
	ymin = gpu_unai.DrawingArea[1];  ymax = gpu_unai.DrawingArea[3];
	if (a->x + x_off >= xmax || c->x + x_off <= xmin ||
	    y_top + y_off >= ymax || y_bottom + y_off <= ymin)
		return;

	PolyVtx va = { a->x + x_off, a->y + y_off };
	PolyVtx vp = { b->x + x_off, b->y + y_off };
	PolyVtx vq = { c->x + x_off, c->y + y_off };
	if (vq.y < vp.y) { PolyVtx tmp = vp; vp = vq; vq = tmp; }

	// Rows [y_s, y_e) use the long edge, rows < ys the short edge s0 and
	// rows >= ys the short edge s1. Anchors as in gpu_neon (see
	// psx_gpu_standard.c render_spans_*): edges from 'a' at 'a', the other
	// edge at its end closer to 'a', or the bottom one if 'a' is in between.
	const PolyVtx *l0, *l1, *s0p, *s0q, *s1p, *s1q, *m;
	s32 ys;
	if (va.y <= vp.y) {         // 'a' at the top
		l0 = &va; l1 = &vq; m = &vp;
		s0p = &va; s0q = &vp;
		s1p = &vp; s1q = &vq;
		ys = (vp.y == va.y) ? va.y : vp.y + 1;
	} else if (va.y >= vq.y) {  // 'a' at the bottom
		l0 = &va; l1 = &vp; m = &vq;
		s0p = &vq; s0q = &vp;
		s1p = &va; s1q = &vq;
		ys = vq.y;
	} else {                    // 'a' in the middle
		l0 = &vq; l1 = &vp; m = &va;
		s0p = &va; s0q = &vp;
		s1p = &va; s1q = &vq;
		ys = va.y;
	}
	s32 y = Max2(vp.y < va.y ? vp.y : va.y, ymin);
	s32 y_end = Min2(vq.y > va.y ? vq.y : va.y, ymax);
	if (y >= y_end)
		return;

	// is 'm', the vertex not on the long edge, to the left of it?
	bool shorts_left = (l1->x - l0->x) * (m->y - l0->y) -
	                   (m->x - l0->x) * (l1->y - l0->y) > 0;
	// keep the expression independent of the long edge direction
	if (l1->y < l0->y)
		shorts_left = !shorts_left;

	PolyEdge el, es;
	polyEdgeInit(el, *l0, *l1, y);

	// attribute planes: value(x, y) = base + x * dx + (y - a.y) * dy,
	// g_row[] is the value at (0, y) during the row loop
	s32 g_dx[5], g_dy[5];
	u32 g_row[5];
	if (texturing || gouraud) {
		u32 shift, recip = polyAreaRecip(abs(area), shift);
		s32 x10 = b->x - a->x, x21 = c->x - b->x;
		s32 y10 = b->y - a->y, y21 = c->y - b->y;
		for (int i = a_first; i < a_end; i++) {
			s32 f0 = polyAttr(a, i), f1 = polyAttr(b, i), f2 = polyAttr(c, i);
			s32 f10 = f1 - f0, f21 = f2 - f1;
			g_dx[i] = polyGradient(f10 * y21 - f21 * y10, area, recip, shift);
			g_dy[i] = polyGradient(x10 * f21 - x21 * f10, area, recip, shift);
			g_row[i] = ((u32)f0 << 16) + 0x8000 - (u32)va.x * (u32)g_dx[i]
			         + (u32)(y - va.y) * (u32)g_dy[i];
		}
	}
	if (texturing) {
		gpu_unai.inn.u_inc = polyIncShiftRn(g_dx[0], 6);
		gpu_unai.inn.v_inc = polyIncShiftRn(g_dx[1], 6);
	}
	if (gouraud) {
		gpu_unai.inn.gInc = polyGouraudInc(polyIncShiftTz(g_dx[2], 8),
			polyIncShiftTz(g_dx[3], 8), polyIncShiftTz(g_dx[4], 8));
	}

	le16_t* PixelBase = &gpu_unai.vram[FRAME_OFFSET(0, y)];
	int li=gpu_unai.inn.ilace_mask;
	int pi=(ProgressiveInterlaceEnabled()?(gpu_unai.inn.ilace_mask+1):0);
	int pif=(ProgressiveInterlaceEnabled()?(gpu_unai.prog_ilace_flag?(gpu_unai.inn.ilace_mask+1):0):1);

	for (int seg = 0; seg < 2; seg++)
	{
		s32 ye = seg ? y_end : Min2(ys, y_end);
		if (y >= ye)
			continue;
		if (seg == 0)
			polyEdgeInit(es, *s0p, *s0q, y);
		else
			polyEdgeInit(es, *s1p, *s1q, y);
		// edges in locals, so that they can stay in registers
		s64 lx  = shorts_left ? es.x  : el.x,  rx  = shorts_left ? el.x  : es.x;
		s64 ldx = shorts_left ? es.dx : el.dx, rdx = shorts_left ? el.dx : es.dx;

		for (; y < ye; y++, PixelBase += FRAME_WIDTH, lx += ldx, rx += rdx)
		{
			if ((y&li) || (y&pi)==pif)
				goto next_row;
			{
				s32 xa = (s32)(lx >> 32), xb = (s32)(rx >> 32);
				if (xa < xmin) xa = xmin;
				if (xb > xmax) xb = xmax;
				if (xb <= xa)
					goto next_row;

				if (texturing) {
					gpu_unai.inn.u = (g_row[0] + (u32)xa * (u32)g_dx[0]) >> 6;
					gpu_unai.inn.v = (g_row[1] + (u32)xa * (u32)g_dx[1]) >> 6;
				}
				if (gouraud) {
					gpu_unai.inn.gCol = (gcol_t){{
						(u16)((g_row[2] + (u32)xa * (u32)g_dx[2]) >> 8),
						(u16)((g_row[3] + (u32)xa * (u32)g_dx[3]) >> 8),
						(u16)((g_row[4] + (u32)xa * (u32)g_dx[4]) >> 8),
						0
					}};
				}
				gpuPolySpanDriver(gpu_unai, PixelBase + xa, xb - xa, y);
			}
next_row:
			for (int i = a_first; i < a_end; i++)
				g_row[i] += g_dy[i];
		}

		// only the long edge continues into the next segment
		if (shorts_left)
			el.x = rx;
		else
			el.x = lx;
	}
}

///////////////////////////////////////////////////////////////////////////////
//  GPU internal polygon drawing functions
///////////////////////////////////////////////////////////////////////////////

/*----------------------------------------------------------------------
gpuDrawPolyF - Flat-shaded, untextured poly
----------------------------------------------------------------------*/
void gpuDrawPolyF(const PtrUnion packet, const PP gpuPolySpanDriver, u32 is_quad,
	PolyType ptype = POLYTYPE_F)
{
	// Set up bgr555 color to be used across calls in inner driver
	gpu_unai.inn.PixelData = GPU_RGB16(le32_to_u32(packet.U4[0]));

	PolyVertex vbuf[4];
	polyInitVertexBuffer(vbuf, packet, ptype, is_quad);

	polyDrawTriangle<POLYTYPE_F>(&vbuf[0], gpuPolySpanDriver);
	if (is_quad)
		polyDrawTriangle<POLYTYPE_F>(&vbuf[1], gpuPolySpanDriver);
}

/*----------------------------------------------------------------------
gpuDrawPolyFT - Flat-shaded, textured poly
----------------------------------------------------------------------*/
void gpuDrawPolyFT(const PtrUnion packet, const PP gpuPolySpanDriver, u32 is_quad,
	PolyType ptype = POLYTYPE_FT)
{
	// r8/g8/b8 used if texture-blending & dithering is applied (24-bit light)
	gpu_unai.inn.r8 = packet.U1[0];
	gpu_unai.inn.g8 = packet.U1[1];
	gpu_unai.inn.b8 = packet.U1[2];

	PolyVertex vbuf[4];
	polyInitVertexBuffer(vbuf, packet, ptype, is_quad);

	polyDrawTriangle<POLYTYPE_FT>(&vbuf[0], gpuPolySpanDriver);
	if (is_quad)
		polyDrawTriangle<POLYTYPE_FT>(&vbuf[1], gpuPolySpanDriver);
}

/*----------------------------------------------------------------------
gpuDrawPolyG - Gouraud-shaded, untextured poly
----------------------------------------------------------------------*/
void gpuDrawPolyG(const PtrUnion packet, const PP gpuPolySpanDriver, u32 is_quad)
{
	PolyVertex vbuf[4];
	polyInitVertexBuffer(vbuf, packet, POLYTYPE_G, is_quad);

	polyDrawTriangle<POLYTYPE_G>(&vbuf[0], gpuPolySpanDriver);
	if (is_quad)
		polyDrawTriangle<POLYTYPE_G>(&vbuf[1], gpuPolySpanDriver);
}

/*----------------------------------------------------------------------
gpuDrawPolyGT - Gouraud-shaded, textured poly
----------------------------------------------------------------------*/
void gpuDrawPolyGT(const PtrUnion packet, const PP gpuPolySpanDriver, u32 is_quad)
{
	PolyVertex vbuf[4];
	polyInitVertexBuffer(vbuf, packet, POLYTYPE_GT, is_quad);

	polyDrawTriangle<POLYTYPE_GT>(&vbuf[0], gpuPolySpanDriver);
	if (is_quad)
		polyDrawTriangle<POLYTYPE_GT>(&vbuf[1], gpuPolySpanDriver);
}

#endif /* __GPU_UNAI_GPU_RASTER_POLYGON_H__ */
