/*
 * Random command list test for gpu_neon.
 *
 * Generates random GPU command lists (polygons, rectangles made of quads,
 * lines, sprites, fills, environment commands), random vram updates and
 * optionally enhanced resolution scanouts, renders them and prints
 * a checksum of vram (and the enhancement buffers) after every batch.
 * The output only depends on the seed and options, so builds using
 * different implementations (C, C SIMD, arm32/arm64 asm) can be compared,
 * see psx_rand_check.sh.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <assert.h>
#include <sys/mman.h>
#include "compiler_features.h"

#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#ifndef min
#define min(a, b) ((a) < (b) ? (a) : (b))
#endif
#ifndef max
#define max(a, b) ((a) > (b) ? (a) : (b))
#endif

#define PCSX

static noinline void sync_enhancement_buffers(int x, int y, int w, int h);

#include "../../plugins/gpulib/gpu.h"
#include "psx_gpu.c"
#include "psx_gpu_parse.c"

#pragma GCC diagnostic ignored "-Wunused-function"

static psx_gpu_struct egpu __attribute__((aligned(256)));
static u16 *vram;
static int scr_x, scr_y, scr_w, scr_h;

static struct {
  int enhanced;      // 0 off, 1 width only, 2 height only, 3 both
  int no_far;        // no vertices far from the current area
  int no_lines;
  int no_dither;
  int no_hack;       // no enhancement texture adjust hack
  int no_ilace;
  int no_ext;        // no extended scanouts for single axis enhancement
  int stop_batch;
  int stop_ncmd;
  const char *vram_out;
  const char *enh_out;
} opt = { .stop_batch = -1, .stop_ncmd = -1 };

static u32 rs;
static u32 rnd(void)
{
  rs ^= rs << 13;
  rs ^= rs >> 17;
  rs ^= rs << 5;
  return rs;
}
#define rndr(n) (rnd() % (n))
#define chance(n) (rndr(100) < (n))

// same as in psx_gpu_if.c
static void enhancement_copy_tiles8(u16 *dst, const u16 *src, int w8, int h)
{
  int i;
  if (egpu.enhancement_shift_x && egpu.enhancement_shift_y) {
    scale2x_tiles8(dst, src, w8, h);
    return;
  }
  for (; h > 0; h--, src += 1024) {
    if (egpu.enhancement_shift_x) {
      for (i = 0; i < w8 * 8; i++)
        dst[i * 2] = dst[i * 2 + 1] = src[i];
      dst += 1024;
    }
    else {
      memcpy(dst, src, w8 * 8 * 2);
      memcpy(dst + 1024, src, w8 * 8 * 2);
      dst += 2048;
    }
  }
}

// simplified version of the one in psx_gpu_if.c
static noinline void sync_enhancement_buffers(int x, int y, int w, int h)
{
  int i, right = x + w, bottom = y + h;
  const u16 *src = vram;
  int s_w = min(scr_w, egpu.enhancement_shift_x ? 512 : 1024);
  int s_h = scr_h;
  for (i = 0; i < ARRAY_SIZE(egpu.enhancement_scanouts); i++) {
    const struct psx_gpu_scanout *s = &egpu.enhancement_scanouts[i];
    u16 *dst = select_enhancement_buf_by_index(&egpu, i);
    int x1, x2, y1, y2;
    if (s->w == 0) continue;
    if (s->x >= right) continue;
    if (s->x + s_w <= x) continue;
    if (s->y >= bottom) continue;
    if (s->y + s_h <= y) continue;
    x1 = max(x, s->x);
    x2 = min(right, s->x + s_w);
    y1 = max(y, s->y);
    y2 = min(bottom, s->y + s_h);
    x2 += x1 & 7;
    x1 &= ~7;
    enhancement_copy_tiles8(dst + (y1 << egpu.enhancement_shift_y) * 1024
        + (x1 << egpu.enhancement_shift_x),
        src + y1 * 1024 + x1, (x2 - x1 + 7) / 8u, y2 - y1);
  }
}

static void enhancement_disable_(psx_gpu_struct *psx_gpu)
{
  enhancement_disable();
}

static u32 crc(const void *p, size_t len)
{
  const u32 *d = p;
  u32 h = 0x811c9dc5;
  size_t i;
  for (i = 0; i < len / 4; i++)
    h = (h ^ d[i]) * 0x01000193;
  return h;
}

static void dump(const char *name, const void *p, size_t len)
{
  FILE *f = fopen(name, "wb");
  if (f == NULL) {
    perror(name);
    exit(1);
  }
  fwrite(p, 1, len, f);
  fclose(f);
}

static u32 *out;

static u32 rnd_color(void)
{
  switch (rndr(4)) {
  case 0: return rnd() & 0xffffff;
  case 1: return 0x808080;
  case 2: return rnd() & 0x7f7f7f;
  default: return (rnd() & 0xffffff) | 0x808080;
  }
}

static int cx, cy, size_lim;
static u32 rnd_xy(void)
{
  int x, y;
  if (!opt.no_far && chance(5)) {
    x = (int)rndr(1400) - 200;
    y = (int)rndr(800) - 150;
  } else {
    x = cx + (int)rndr(size_lim * 2 + 1) - size_lim;
    y = cy + (int)rndr(size_lim * 2 + 1) - size_lim;
  }
  return ((u32)(y & 0xffff) << 16) | (x & 0xffff);
}

static u32 rnd_uv(void)
{
  return rnd() & 0xffff;
}

static u32 rnd_clut(void)
{
  return (rndr(64) | (rndr(512) << 6)) << 16;
}

static u32 rnd_tpage(void)
{
  u32 t = rndr(16) | (rndr(2) << 4) | (rndr(4) << 5) | (rndr(3) << 7);
  if (chance(10))
    t |= 3 << 7;
  return t << 16;
}

static void gen_cmd(void)
{
  u32 c = rndr(110), cmd, i, nv;
  if (chance(30)) {
    // new locality
    cx = rndr(1024);
    cy = rndr(512);
    if (scr_w && chance(70)) {
      cx = scr_x + rndr(scr_w);
      cy = scr_y + rndr(scr_h);
    }
    size_lim = chance(20) ? 600 : chance(50) ? 100 : 20;
  }
  if (c < 4) {
    *out++ = 0x02000000 | rnd_color();
    *out++ = (rndr(512) << 16) | rndr(1024);
    *out++ = (rndr(520) << 16) | rndr(1040);
  }
  else if (c < 20) {
    // axis aligned rectangle made of a quad
    int x, y, w, h, u, v, du, dv;
    u32 xy = rnd_xy(), clut = rnd_clut(), tpage = rnd_tpage();
    cmd = 0x28 | rndr(8) | (rndr(2) << 4);
    x = (s16)xy; y = (s16)(xy >> 16);
    w = 1 + rndr(size_lim + 16); h = 1 + rndr(size_lim + 16);
    u = rndr(256); v = rndr(256);
    du = chance(50) ? w - 1 : rndr(256); dv = chance(50) ? h - 1 : rndr(256);
    if (chance(30)) du = -du;
    *out++ = (cmd << 24) | rnd_color();
    for (i = 0; i < 4; i++) {
      int vx = x + ((i & 1) ? w : 0), vy = y + ((i & 2) ? h : 0);
      int vu = u + ((i & 1) ? du : 0), vv = v + ((i & 2) ? dv : 0);
      if (i > 0 && (cmd & 0x10))
        *out++ = rnd_color();
      *out++ = ((vy & 0xffff) << 16) | (vx & 0xffff);
      if (cmd & 4)
        *out++ = (vu & 0xff) | ((vv & 0xff) << 8) | (i == 0 ? clut : 0) | (i == 1 ? tpage : 0);
    }
  }
  else if (c < 50) {
    cmd = 0x20 | rndr(32);
    nv = (cmd & 8) ? 4 : 3;
    *out++ = (cmd << 24) | rnd_color();
    for (i = 0; i < nv; i++) {
      if (i > 0 && (cmd & 0x10))
        *out++ = rnd_color();
      *out++ = rnd_xy();
      if (cmd & 4) {
        u32 uv = rnd_uv();
        if (i == 0) uv |= rnd_clut();
        if (i == 1) uv |= rnd_tpage();
        *out++ = uv;
      }
    }
  }
  else if (c < 56 && opt.no_lines) {
    // replace with a fill to keep the random sequence similar
    *out++ = 0x02000000 | rnd_color();
    *out++ = (rndr(512) << 16) | rndr(1024);
    *out++ = (rndr(64) << 16) | rndr(64);
  }
  else if (c < 56) {
    cmd = 0x40 | rndr(4) | (rndr(2) << 4);
    *out++ = (cmd << 24) | rnd_color();
    *out++ = rnd_xy();
    if (cmd & 0x10)
      *out++ = rnd_color();
    *out++ = rnd_xy();
  }
  else if (c < 85) {
    cmd = 0x60 | rndr(32);
    *out++ = (cmd << 24) | rnd_color();
    *out++ = rnd_xy();
    if (cmd & 4)
      *out++ = rnd_uv() | rnd_clut();
    if (((cmd >> 3) & 3) == 0) {
      u32 w = chance(30) ? rndr(40) : rndr(size_lim * 2 + 8);
      u32 h = chance(30) ? rndr(40) : rndr(size_lim * 2 + 8);
      *out++ = (h << 16) | w;
    }
  }
  else {
    switch (rndr(6)) {
    case 0: // texpage
      *out++ = 0xe1000000 | (rnd_tpage() >> 16) | (rndr(2) << 9) | (rndr(2) << 10);
      break;
    case 1: // texture window
      *out++ = 0xe2000000 | (chance(60) ? 0 : (rnd() & 0xfffff));
      break;
    case 2: // draw area
    case 3:
      if (scr_w) {
        u32 x1 = scr_x, y1 = scr_y;
        u32 x2 = min(1023, x1 + scr_w - 1), y2 = min(511, y1 + scr_h - 1);
        if (chance(30)) {
          x1 += rndr(32); y1 += rndr(16);
          x2 -= rndr(32); y2 -= rndr(16);
        }
        *out++ = 0xe3000000 | (y1 << 10) | x1;
        *out++ = 0xe4000000 | (y2 << 10) | x2;
      } else if (chance(50)) {
        *out++ = 0xe3000000;
        *out++ = 0xe4000000 | (511 << 10) | 1023;
      } else {
        u32 x1 = rndr(1024), y1 = rndr(512);
        u32 x2 = min(1023, x1 + rndr(400)), y2 = min(511, y1 + rndr(300));
        *out++ = 0xe3000000 | (y1 << 10) | x1;
        *out++ = 0xe4000000 | (y2 << 10) | x2;
      }
      break;
    case 4: // offset
      *out++ = 0xe5000000 | (chance(50) ? 0 :
        (((rndr(256) - 128) & 0x7ff) | (((rndr(256) - 128) & 0x7ff) << 11)));
      break;
    case 5: // mask
      *out++ = 0xe6000000 | rndr(4);
      break;
    }
  }
}

static void new_scanout(void)
{
  static const int ws[] = { 256, 320, 368, 384, 512, 640 };
  int ext = !opt.no_ext;
  // always consume the same random numbers regardless of the mode
  int c1, w1, c2, h2, xr;

  scr_w = ws[rndr(ARRAY_SIZE(ws) - 1)];
  scr_h = chance(50) ? 240 : 256;
  c1 = chance(50), w1 = ws[rndr(ARRAY_SIZE(ws))];
  c2 = chance(50), h2 = chance(50) ? 480 : 512;
  xr = rnd();
  if (ext && opt.enhanced == 2 && c1)
    scr_w = w1;                  // height only: also hi-res widths
  if (ext && opt.enhanced == 1 && c2)
    scr_h = h2;                  // width only: also 480/512 lines
  // with x scaled the enhancement buffer covers only 512 columns
  scr_x = chance(50) ? 0 :
    (xr % ((ext && opt.enhanced == 2 ? 1024 : 512) - scr_w + 1)) & ~7;
  scr_y = chance(30) ? 0 : chance(50) ? 512 - scr_h : rndr(512 - scr_h + 1);

  memset(egpu.enhancement_scanouts, 0, sizeof(egpu.enhancement_scanouts));
  egpu.enhancement_scanout_eselect = 0;
  update_enhancement_buf_scanouts(&egpu, scr_x, scr_y, scr_w, scr_h);
}

static void usage(const char *argv0)
{
  printf("usage:\n%s [options] <seed> <batches>\n"
    "  -e <n>     enhanced resolution: 0 off, 1 width, 2 height, 3 both\n"
    "  -F         no vertices far from the current drawing area\n"
    "  -l         no lines\n"
    "  -d         no dithering\n"
    "  -t         no enhancement texture adjust hack\n"
    "  -i         no interlace\n"
    "  -x         no extended scanouts for single axis enhancement\n"
    "  -s <n>     stop after batch n, print its command list to stderr\n"
    "  -c <n>     only use the first n commands of the stop batch\n"
    "  -o <file>  dump vram at the end/stop batch\n"
    "  -E <file>  dump the enhancement buffers at the end/stop batch\n",
    argv0);
  exit(1);
}

int main(int argc, char *argv[])
{
  static u32 list[0x10000];
  int batches, b, c, i;
  u32 ex_regs[8] = { 0, };
  s32 dummy0 = 0, dummy1 = 0;
  u32 dummy2 = 0;

  while ((c = getopt(argc, argv, "e:Fldtixs:c:o:E:")) != -1) {
    switch (c) {
    case 'e': opt.enhanced = atoi(optarg) & 3; break;
    case 'F': opt.no_far = 1; break;
    case 'l': opt.no_lines = 1; break;
    case 'd': opt.no_dither = 1; break;
    case 't': opt.no_hack = 1; break;
    case 'i': opt.no_ilace = 1; break;
    case 'x': opt.no_ext = 1; break;
    case 's': opt.stop_batch = atoi(optarg); break;
    case 'c': opt.stop_ncmd = atoi(optarg); break;
    case 'o': opt.vram_out = optarg; break;
    case 'E': opt.enh_out = optarg; break;
    default: usage(argv[0]);
    }
  }
  if (argc - optind != 2)
    usage(argv[0]);
  rs = strtoul(argv[optind], NULL, 0) * 2654435761u + 1;
  batches = atoi(argv[optind + 1]);

  vram = mmap(NULL, 1024 * 1024 * 2 + 4096, PROT_READ | PROT_WRITE,
    MAP_ANONYMOUS | MAP_PRIVATE, -1, 0);
  if (vram == MAP_FAILED) {
    perror("mmap");
    return 1;
  }
  vram += 2048;
  for (i = 0; i < 1024 * 512; i++)
    vram[i] = rnd();
  initialize_psx_gpu(&egpu, vram);
  egpu.allow_dithering = 1;
  egpu.enhancement_shift_x = opt.enhanced & 1;
  egpu.enhancement_shift_y = opt.enhanced >> 1;

  if (opt.enhanced) {
    size_t sz = 1024 * 1024 * 2 * 4 + 4096 * 2;
    egpu.enhancement_buf_ptr = mmap(NULL, sz, PROT_READ | PROT_WRITE,
      MAP_ANONYMOUS | MAP_PRIVATE, -1, 0);
    if (egpu.enhancement_buf_ptr == MAP_FAILED) {
      perror("mmap");
      return 1;
    }
    egpu.enhancement_buf_ptr += 4096 / 2;
    egpu.hack_texture_adj = rndr(2);
    egpu.hack_disable_main = chance(20);
  }

  for (b = 0; b < batches; b++) {
    u32 *list_end;

    if (chance(30)) {
      // change some vram (textures)
      int x = rndr(1024), y = rndr(512);
      int w = 1 + rndr(256), h = 1 + rndr(256), yy, xx;
      if (x + w > 1024) w = 1024 - x;
      if (y + h > 512) h = 512 - y;
      for (yy = y; yy < y + h; yy++)
        for (xx = x; xx < x + w; xx++)
          vram[yy * 1024 + xx] = rnd();
      update_texture_cache_region(&egpu, x, y, x + w - 1, y + h - 1);
      if (opt.enhanced)
        sync_enhancement_buffers(x, y, w, h);
    }
    if (opt.enhanced && (b == 0 || chance(20)))
      new_scanout();
    if (opt.enhanced && chance(10)) {
      egpu.hack_texture_adj = chance(70);
      egpu.hack_disable_main = chance(10);
    }
    if (chance(10)) {
      egpu.allow_dithering = chance(70);
      egpu.force_dithering = chance(30);
    }
    if (chance(5)) {
      egpu.render_mode &= ~(RENDER_INTERLACE_ENABLED|RENDER_INTERLACE_ODD);
      egpu.render_mode |= rndr(4);
    }
    if (opt.no_dither)
      egpu.allow_dithering = egpu.force_dithering = 0;
    if (opt.no_hack)
      egpu.hack_texture_adj = 0;
    if (opt.no_ilace)
      egpu.render_mode &= ~(RENDER_INTERLACE_ENABLED|RENDER_INTERLACE_ODD);

    out = list;
    {
      static u32 *ends[64];
      int n = rndr(64), k = 0;
      for (i = n; i > 0; i--) {
        gen_cmd();
        ends[k++] = out;
      }
      list_end = out;
      if (opt.stop_batch == b && opt.stop_ncmd >= 0 && opt.stop_ncmd < n)
        list_end = opt.stop_ncmd ? ends[opt.stop_ncmd - 1] : list;
    }
    if (opt.enhanced)
      gpu_parse_enhanced(&egpu, list, (list_end - list) * 4, ex_regs,
        &dummy0, &dummy1, &dummy2);
    else
      gpu_parse(&egpu, list, (list_end - list) * 4, ex_regs,
        &dummy0, &dummy1, &dummy2);
    if (opt.enhanced && egpu.vram_out_ptr != egpu.vram_ptr) {
      // gpu_parse_enhanced() can return with enhancement still active
      // when a polyline runs off the end of the list
      enhancement_disable_(&egpu);
    }
    flush_render_block_buffer(&egpu);

    if (opt.stop_batch == b) {
      for (i = 0; i < list_end - list; i++)
        fprintf(stderr, "%08x%c", list[i], (i & 7) == 7 ? '\n' : ' ');
      fprintf(stderr, "\n");
      break;
    }
    printf("%5d %08x", b, crc(vram, 1024 * 512 * 2));
    if (opt.enhanced)
      printf(" %08x", crc(egpu.enhancement_buf_ptr, 1024 * 1024 * 2 * 4));
    printf("\n");
  }
  if (opt.vram_out)
    dump(opt.vram_out, vram, 1024 * 512 * 2);
  if (opt.enhanced && opt.enh_out)
    dump(opt.enh_out, egpu.enhancement_buf_ptr, 1024 * 1024 * 2 * 4);
  return 0;
}
