/*
 * 3DS version of gpu_unai_bench. The dumps (the romfs/ dir made by the
 * Makefile) are read from sdmc:/gpu_unai_bench/ if it has a dumps.txt,
 * else from the app's romfs.
 *
 * args: [min_sec] [rounds] [nospeedup] [only=<dump>]
 * prints "<dump> ... iqm <us> hash <vram_hash>" like gpu_unai_bench,
 * each round goes over all dumps.
 * On New 3DS the 804MHz mode + L2 cache are enabled unless "nospeedup"
 * is given (as RetroArch does).
 */
#include "../gpu_unai_bench.c"

static const char *base = "sdmc:/gpu_unai_bench";

static void *load(const char *dir, const char *fn, size_t *size)
{
  char path[256];
  void *p = NULL;
  long s;
  FILE *f;
  snprintf(path, sizeof(path), "%s/%s/%s", base, dir, fn);
  f = fopen(path, "rb");
  if (!f)
    return NULL;
  fseek(f, 0, SEEK_END); s = ftell(f); fseek(f, 0, SEEK_SET);
  if (s > 0 && (p = malloc(s)) && fread(p, 1, s, f) != (size_t)s) {
    free(p); p = NULL;
  }
  fclose(f);
  *size = s;
  return p;
}

int main(int argc, char *argv[])
{
  double min_time = 1.0, warm = 0.2;
  int i, round, rounds = 1, speedup = 1;
  const char *only = NULL;
  bool is_new = false;
  char line[128];
  FILE *dl;

  gfxInitDefault();
  consoleInit(GFX_TOP, NULL);
  for (i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "nospeedup")) speedup = 0;
    else if (!strncmp(argv[i], "only=", 5)) only = argv[i] + 5;
    else if (i == 1) min_time = atof(argv[i]);
    else if (i == 2) rounds = atoi(argv[i]);
  }
  APT_CheckNew3DS(&is_new);
  if (is_new)
    osSetSpeedupEnable(speedup);
  printf("# %s 3DS, speedup %s, min %.2fs, %d rounds\n", is_new ? "New" : "Old",
    is_new && speedup ? "on" : "off", min_time, rounds);
  romfsInit(); // fails if there is no romfs
  snprintf(line, sizeof(line), "%s/dumps.txt", base);
  if (!(dl = fopen(line, "r")))
    base = "romfs:";
  else
    fclose(dl);
  printf("# dumps from %s\n", base);
  bench_setup();
  for (round = 0; round < rounds; round++) {
    printf("# round %d\n", round);
    snprintf(line, sizeof(line), "%s/dumps.txt", base);
    if (!(dl = fopen(line, "r"))) {
      printf("no dumps.txt\n");
      break;
    }
    while (fgets(line, sizeof(line), dl) && aptMainLoop()) {
      size_t size_pre = 0, size_list = 0;
      void *pre, *list;
      line[strcspn(line, "\r\n")] = 0;
      if (!line[0] || (only && strcmp(line, only)))
        continue;
      pre = load(line, "pre", &size_pre);
      list = load(line, "list", &size_list);
      if (!pre || !list || size_pre < sizeof(state_pre.vram)) {
        printf("%s: load failed\n", line);
        free(pre); free(list);
        continue;
      }
      memcpy(&state_pre, pre, size_pre < sizeof(state_pre) ? size_pre : sizeof(state_pre));
      free(pre);
      bench(line, list, size_list / 4, min_time, warm, 0);
      free(list);
    }
    fclose(dl);
  }
  romfsExit();
  gfxExit();
  return 0;
}
