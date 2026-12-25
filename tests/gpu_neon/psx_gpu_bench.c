/*
 * gpu_neon rendering benchmark, standalone.
 * Times gpu_parse() (or gpu_parse_enhanced()) + the final flush over a
 * test dump list. Like in the real plugin, vram transfers are handled
 * outside of the parser, roughly like gpulib does them (plain copies, no
 * mask bit handling, no enhancement buffer sync), followed by
 * update_texture_cache_region(). vram restore and texture cache
 * invalidation are outside of the timed part.
 *
 * usage: psx_gpu_bench <state_pre> <list> <vram_post> [min_sec] [vram_out]
 * env: WARM=<sec>  warmup time (default 0.2)
 *      ENH=1       2x2 enhancement with gpu_parse_enhanced(), both
 *                  512x512 scanouts covering all vram (worst case)
 *      WARMTC=1    keep the texture cache warm: invalidate only 64x64 vram
 *                  tiles that the vram restore changes (default: everything)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/mman.h>
#include "compiler_features.h"

#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#define PCSX

#ifndef min
#define min(a, b) ((a) < (b) ? (a) : (b))
#endif
#ifndef max
#define max(a, b) ((a) > (b) ? (a) : (b))
#endif

static void sync_enhancement_buffers(int x, int y, int w, int h) {}

#pragma GCC diagnostic ignored "-Wunused-function"

#include "../../plugins/gpulib/gpu.h"
#include "psx_gpu.c"
#include "psx_gpu_parse.c"

typedef struct
{
  u16 vram[1024 * 512];
  u32 gpu_register[15];
  u32 status;
} gpu_dump_struct;

static gpu_dump_struct state_pre;
static u16 vram_post[1024 * 512];
static psx_gpu_struct psx_gpu_ __attribute__((aligned(256)));
static int enhanced, warm_tc;

static double now_us(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1e6 + ts.tv_nsec / 1e3;
}

static int cmpd(const void *a, const void *b)
{
  double x = *(const double *)a, y = *(const double *)b;
  return x < y ? -1 : x > y;
}

static void xfer_rect(psx_gpu_struct *psx_gpu, const u16 *src, int spitch,
 u32 x, u32 y, u32 w, u32 h)
{
  u32 i;
  flush_render_block_buffer(psx_gpu);
  if (x + w > 1024) w = 1024 - x;
  if (y + h > 512) h = 512 - y;
  for (i = 0; i < h; i++)
    memmove(psx_gpu->vram_ptr + (y + i) * 1024 + x, src + i * spitch, w * 2);
  if (w && h)
    update_texture_cache_region(psx_gpu, x, y, x + w - 1, y + h - 1);
}

static void restore_vram(psx_gpu_struct *psx_gpu)
{
  static int first = 1;
  int tx, ty, y;

  if (!warm_tc || first) {
    memcpy(psx_gpu->vram_ptr, state_pre.vram, sizeof(state_pre.vram));
    invalidate_texture_cache_region(psx_gpu, 0, 0, 1023, 511);
    first = 0;
    return;
  }
  for (ty = 0; ty < 512; ty += 64) {
    for (tx = 0; tx < 1024; tx += 64) {
      for (y = ty; y < ty + 64; y++)
        if (memcmp(psx_gpu->vram_ptr + y * 1024 + tx,
                   state_pre.vram + y * 1024 + tx, 64 * 2))
          break;
      if (y < ty + 64)
        invalidate_texture_cache_region(psx_gpu, tx, ty, tx + 63, ty + 63);
    }
  }
  memcpy(psx_gpu->vram_ptr, state_pre.vram, sizeof(state_pre.vram));
}

static double run_once(psx_gpu_struct *psx_gpu, u32 *list, int words)
{
  s32 d0 = 0, d1 = 0;
  u32 d2 = 0, ex_regs[8] = { 0, };
  u32 pos = 0;
  double t;

  restore_vram(psx_gpu);
  t = now_us();
  while (pos < words) {
    if (enhanced)
      pos += gpu_parse_enhanced(psx_gpu, list + pos, (words - pos) * 4,
               ex_regs, &d0, &d1, &d2);
    else
      pos += gpu_parse(psx_gpu, list + pos, (words - pos) * 4,
               ex_regs, &d0, &d1, &d2);
    if (pos >= words)
      break;
    {
      u32 cmd = list[pos] >> 24;
      s16 *l16 = (s16 *)&list[pos];
      if (cmd >= 0x80 && cmd <= 0x9f) {
        u32 sx = l16[2] & 0x3FF, sy = l16[3] & 0x1FF;
        xfer_rect(psx_gpu, psx_gpu->vram_ptr + sy * 1024 + sx, 1024,
          l16[4] & 0x3FF, l16[5] & 0x1FF,
          ((l16[6] - 1) & 0x3FF) + 1, ((l16[7] - 1) & 0x1FF) + 1);
        pos += 4;
      }
      else if (cmd >= 0xa0 && cmd <= 0xbf) {
        u32 w = l16[4] & 0x3FF, h = l16[5] & 0x1FF;
        xfer_rect(psx_gpu, (u16 *)&l16[6], w, l16[2] & 0x3FF, l16[3] & 0x1FF, w, h);
        pos += 3 + (w * h + 1) / 2;
      }
      else if (cmd >= 0xc0 && cmd <= 0xdf)
        pos += 3;
      else if (cmd == 0x1f)
        pos++;
      else
        break; // incomplete cmd at the end
    }
  }
  flush_render_block_buffer(psx_gpu);
  return now_us() - t;
}

int main(int argc, char *argv[])
{
  psx_gpu_struct *psx_gpu = &psx_gpu_;
  double min_time = 1.0, warm = 0.2, *times;
  int i, n, max_n = 100000, size, words, mismatches = 0;
  u32 *list;
  u16 *vram;
  size_t r;
  FILE *f;

  if (argc < 4) {
    printf("usage:\n%s <state_pre> <list> <vram_post> [min_sec] [vram_out]\n", argv[0]);
    return 1;
  }
  if (argc > 4)
    min_time = atof(argv[4]);
  if (getenv("WARM"))
    warm = atof(getenv("WARM"));
  enhanced = getenv("ENH") && atoi(getenv("ENH"));
  warm_tc = getenv("WARMTC") && atoi(getenv("WARMTC"));

  f = fopen(argv[1], "rb");
  if (!f) { perror(argv[1]); return 1; }
  r = fread(&state_pre, 1, sizeof(state_pre), f);
  fclose(f);
  f = fopen(argv[3], "rb");
  if (!f) { perror(argv[3]); return 1; }
  r = fread(vram_post, 1, sizeof(vram_post), f);
  fclose(f);
  if (r < sizeof(vram_post))
    return 1;
  f = fopen(argv[2], "rb");
  if (!f) { perror(argv[2]); return 1; }
  fseek(f, 0, SEEK_END);
  size = ftell(f);
  fseek(f, 0, SEEK_SET);
  words = size / 4;
  list = malloc(size);
  r = fread(list, 1, size, f);
  fclose(f);

  vram = mmap(NULL, 1024 * 1024 * 2, PROT_READ | PROT_WRITE,
     MAP_ANONYMOUS | MAP_PRIVATE, -1, 0);
  if (vram == MAP_FAILED) {
    perror("mmap");
    return 1;
  }
  initialize_psx_gpu(psx_gpu, vram + 64);
  if (enhanced) {
    psx_gpu->enhancement_buf_ptr = mmap(NULL, 1024 * 1024 * 2 * 4 + 4096 * 2,
       PROT_READ | PROT_WRITE, MAP_ANONYMOUS | MAP_PRIVATE, -1, 0);
    if (psx_gpu->enhancement_buf_ptr == MAP_FAILED) {
      perror("mmap");
      return 1;
    }
    psx_gpu->enhancement_buf_ptr += 4096 / 2;
    psx_gpu->enhancement_shift_x = psx_gpu->enhancement_shift_y = 1;
    psx_gpu->enhancement_scanouts[0].x = 0;
    psx_gpu->enhancement_scanouts[0].y = 0;
    psx_gpu->enhancement_scanouts[0].w = 512;
    psx_gpu->enhancement_scanouts[0].h = 512;
    psx_gpu->enhancement_scanouts[1].x = 512;
    psx_gpu->enhancement_scanouts[1].y = 0;
    psx_gpu->enhancement_scanouts[1].w = 512;
    psx_gpu->enhancement_scanouts[1].h = 512;
  }

  // warmup (also brings up cpufreq) + check of the native vram output
  {
    double t0 = now_us();
    do
      run_once(psx_gpu, list, words);
    while (now_us() - t0 < warm * 1e6);
  }
  run_once(psx_gpu, list, words);
  for (i = 0; i < 1024 * 512; i++)
    mismatches += psx_gpu->vram_ptr[i] != vram_post[i];
  if (argc > 5) {
    f = fopen(argv[5], "wb");
    if (!f) { perror(argv[5]); return 1; }
    fwrite(psx_gpu->vram_ptr, 2, 1024 * 512, f);
    fclose(f);
  }

  times = malloc(max_n * sizeof(*times));
  {
    double total = 0;
    for (n = 0; n < max_n && (n < 5 || total < min_time * 1e6); n++)
      total += times[n] = run_once(psx_gpu, list, words);
  }
  qsort(times, n, sizeof(*times), cmpd);
  {
    double iqm = 0;
    int k;
    for (k = n / 4; k < n - n / 4; k++)
      iqm += times[k];
    iqm /= n - n / 4 * 2;
    printf("%-40s min %10.1f med %10.1f us n %6d mism %d iqm %10.1f\n",
      argv[1], times[0], times[n / 2], n, mismatches, iqm);
  }
  return 0;
}
