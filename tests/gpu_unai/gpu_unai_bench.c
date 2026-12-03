/*
 * gpu_unai rendering benchmark, standalone (no gpulib gpu.c).
 * Times renderer_do_cmd_list() over a gpu_neon test dump list; vram
 * transfers are handled here roughly like gpulib does (plain copies,
 * no mask bit handling). vram restore and renderer state reset are
 * outside of the timed part.
 * Accuracy is not checked against the reference (gpu_unai doesn't aim
 * for it), a hash of the final vram is printed instead.
 *
 * usage: gpu_unai_bench <state_pre> <list> <vram_post> [min_sec] [vram_out]
 * env: WARM=<sec> warmup time, DITHER=0/1/2, FASTLIGHT=1,
 *      OLD=1 old renderer (needs a build with make OLD=1)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#ifdef __3DS__
#include <3ds.h>
#endif
#include "gpu.h"
#include "plugin_lib.h"

struct psx_gpu gpu;
const unsigned char cmd_lengths[256] =
{
	0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	3, 3, 3, 3, 6, 6, 6, 6, 4, 4, 4, 4, 8, 8, 8, 8, // 20
	5, 5, 5, 5, 8, 8, 8, 8, 7, 7, 7, 7, 11, 11, 11, 11,
	2, 2, 2, 2, 0, 0, 0, 0, 3, 3, 3, 3, 3, 3, 3, 3, // 40
	3, 3, 3, 3, 0, 0, 0, 0, 4, 4, 4, 4, 4, 4, 4, 4,
	2, 2, 2, 2, 3, 3, 3, 3, 1, 1, 1, 1, 2, 2, 2, 2, // 60
	1, 1, 1, 1, 2, 2, 2, 2, 1, 1, 1, 1, 2, 2, 2, 2,
	3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 80
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // a0
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // c0
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // e0
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
};

typedef struct { uint16_t vram[1024 * 512]; uint32_t gpu_register[15]; uint32_t status; } gpu_dump_struct;
static gpu_dump_struct state_pre;
static uint16_t vram_post[1024 * 512];
static uint16_t vram_buf[1024 * 512 + 4096] __attribute__((aligned(4096)));
static struct rearmed_cbs cbs;
static int list_rest; // words left unprocessed at the end (incomplete cmd)

static double now_us(void)
{
#ifdef __3DS__
  return svcGetSystemTick() * (1e6 / SYSCLOCK_ARM11);
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1e6 + ts.tv_nsec / 1e3;
#endif
}
static int cmpd(const void *a, const void *b)
{
  double x = *(const double *)a, y = *(const double *)b;
  return x < y ? -1 : x > y;
}

static void xfer_rect(const uint16_t *src, int spitch, uint32_t x, uint32_t y, uint32_t w, uint32_t h)
{
  uint32_t i;
  if (x + w > 1024) w = 1024 - x;
  if (y + h > 512) h = 512 - y;
  for (i = 0; i < h; i++)
    memmove(gpu.vram + (y + i) * 1024 + x, src + i * spitch, w * 2);
}

static double run_once(uint32_t *list, int words)
{
  uint32_t ex_regs[8];
  int i, pos = 0, d0 = 0, d1 = 0, cmd = 0;
  double t;
  for (i = 0; i < 8; i++)
    ex_regs[i] = (0xe0 + i) << 24;
  renderer_sync_ecmds(ex_regs);  // reset renderer state like gpulib's reset
  memcpy(gpu.vram, state_pre.vram, sizeof(state_pre.vram));
  t = now_us();
  while (pos < words) {
    uint32_t c = LE32TOH(list[pos]) >> 24;
    int16_t *l16 = (int16_t *)&list[pos];
#define l16(i) ((int16_t)LE16TOH(l16[i]))
    if (c >= 0x80 && c <= 0x9f) {
      if (pos + 4 > words) break;
      uint32_t sx = l16(2) & 0x3FF, sy = l16(3) & 0x1FF;
      xfer_rect(gpu.vram + sy * 1024 + sx, 1024, l16(4) & 0x3FF, l16(5) & 0x1FF,
        ((l16(6) - 1) & 0x3FF) + 1, ((l16(7) - 1) & 0x1FF) + 1);
      pos += 4;
    } else if (c >= 0xa0 && c <= 0xbf) {
      if (pos + 3 > words) break;
      uint32_t w = ((l16(4) - 1) & 0x3FF) + 1, h = ((l16(5) - 1) & 0x1FF) + 1;
      uint32_t n = (w * h + 1) / 2;
      if (pos + 3 + n > (uint32_t)words) break;
      xfer_rect((uint16_t *)&l16[6], w, l16(2) & 0x3FF, l16(3) & 0x1FF, w, h);
#undef l16
      pos += 3 + n;
    } else if (c >= 0xc0 && c <= 0xdf)
      pos += 3;
    else if (c == 0x1f || (c < 0x20 && c != 2))
      pos++;
    else {
      pos += renderer_do_cmd_list(list + pos, words - pos, ex_regs, &d0, &d1, &cmd);
      if (cmd == -1)
        break; // incomplete
    }
  }
  renderer_flush_queues();
  t = now_us() - t;
  list_rest = words - pos;
  return t;
}

static uint32_t fnv(const uint16_t *p, int n)
{
  uint32_t h = 2166136261u; int i;
  for (i = 0; i < n; i++) h = (h ^ LE16TOH(p[i])) * 16777619u; // vram is LE
  return h;
}

static void bench_setup(void)
{
  gpu.vram = vram_buf + 2048;
  renderer_init();
  // frontend defaults (emu_set_default_config)
  cbs.dithering = getenv("DITHER") ? atoi(getenv("DITHER")) : 1;
  cbs.gpu_unai.lighting = 1;
  cbs.gpu_unai.fast_lighting = getenv("FASTLIGHT") ? 1 : 0;
  cbs.gpu_unai.blending = 1;
  cbs.gpu_unai.old_renderer = getenv("OLD") ? atoi(getenv("OLD")) : 0;
  renderer_set_config(&cbs);
}

// state_pre (and vram_post if check_post) must be loaded
static void __attribute__((unused)) bench(const char *name, uint32_t *list, int words, double min_time,
  double warm, int check_post)
{
  static double times[20000];
  int i, n, max_n = sizeof(times) / sizeof(times[0]), mismatches = -1;
  // warmup (also brings up cpufreq) + output check on the last warmup pass
  { double t0 = now_us(); do run_once(list, words); while (now_us() - t0 < warm * 1e6); }
  run_once(list, words);
  if (check_post)
    for (mismatches = i = 0; i < 1024 * 512; i++)
      mismatches += gpu.vram[i] != vram_post[i];
  if (list_rest)
    fprintf(stderr, "%s: %d words left unprocessed\n", name, list_rest);

  { double total = 0;
    for (n = 0; n < max_n && (n < 5 || total < min_time * 1e6); n++)
      total += times[n] = run_once(list, words); }
  qsort(times, n, sizeof(*times), cmpd);
  { double iqm = 0; int k;
    for (k = n / 4; k < n - n / 4; k++) iqm += times[k];
    iqm /= n - n / 4 * 2;
  printf("%-40s min %10.1f med %10.1f us n %6d mism %d iqm %10.1f hash %08x\n", name,
    times[0], times[n / 2], n, mismatches, iqm, (unsigned)fnv(gpu.vram, 1024 * 512)); }
}

#ifndef __3DS__
int main(int argc, char *argv[])
{
  double min_time = 1.0, warm = 0.2;
  int size, words;
  uint32_t *list; FILE *f; size_t r;
  if (argc < 4) { printf("usage: %s <pre> <list> <post> [min_sec] [vram_out]\n", argv[0]); return 1; }
  if (argc > 4) min_time = atof(argv[4]);
  if (getenv("WARM")) warm = atof(getenv("WARM"));
  f = fopen(argv[1], "rb"); if (!f) return 1; r = fread(&state_pre, 1, sizeof(state_pre), f); fclose(f);
  f = fopen(argv[3], "rb"); if (!f) return 1; r = fread(vram_post, 1, sizeof(vram_post), f); fclose(f);
  if (r < sizeof(vram_post)) return 1;
  f = fopen(argv[2], "rb"); if (!f) return 1;
  fseek(f, 0, SEEK_END); size = ftell(f); fseek(f, 0, SEEK_SET);
  words = size / 4;
  list = malloc(size);
  r = fread(list, 1, size, f); fclose(f);

  bench_setup();
  bench(argv[1], list, words, min_time, warm, 1);
  if (argc > 5) {
    // the output of the last timed pass, same as the warmup pass
    f = fopen(argv[5], "wb"); fwrite(gpu.vram, 2, 1024 * 512, f); fclose(f);
  }
  return 0;
}
#endif
