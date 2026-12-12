# usage: pmap_patch.py <file>  (in-place, on top of dbg_patch.py output)
# perf map gets one symbol per mips insn + stubs; code bytes go to /tmp/ndrc_code.bin
import sys
p=sys.argv[1]
s=open(p).read()
def rep(a,b):
    global s
    assert s.count(a)==1, a
    s=s.replace(a,b)
rep("""  // Stubs
  for(i = 0; i < stubcount; i++)""","""  ndrc_dbg_stubs_start = out;
  // Stubs
  for(i = 0; i < stubcount; i++)""")
rep("""static noinline void perf_dump_write_(""","""static void *ndrc_dbg_stubs_start;
static noinline void perf_dump_write_(""")
rep("""  if (perf_use_map) {
    fprintf(perf_dump, "%zx %zx %s\\n", (size_t)start, end - start, sym);""","""  if (perf_use_map) {
    static FILE *cf;
    u_char *p = (u_char *)start, *n;
    int j;
    for (i = 0; i < st->slen; i++) {
      if (!st->instr_addr[i]) continue;
      p = st->instr_addr[i];
      n = ndrc_dbg_stubs_start;
      for (j = i + 1; j < st->slen; j++)
        if (st->instr_addr[j] && (u_char *)st->instr_addr[j] > p) { n = st->instr_addr[j]; break; }
      if (n > p)
        fprintf(perf_dump, "%zx %zx ndrc_i_%08x_%08x\\n", (size_t)p, (size_t)(n - p), st->start, st->start + i*4);
    }
    if ((u_char *)start < (u_char *)st->instr_addr[0])
      fprintf(perf_dump, "%zx %zx ndrc_p_%08x\\n", (size_t)start, (size_t)((u_char *)st->instr_addr[0] - start), st->start);
    if ((u_char *)end > (u_char *)ndrc_dbg_stubs_start)
      fprintf(perf_dump, "%zx %zx ndrc_s_%08x\\n", (size_t)ndrc_dbg_stubs_start, (size_t)(end - (u_char *)ndrc_dbg_stubs_start), st->start);
    if (!cf) cf = fopen("/tmp/ndrc_code.bin", "wb");
    if (cf) {
      u_int h[3] = { st->start, (u_int)(size_t)start, (u_int)(end - start) };
      fwrite(h, 1, sizeof(h), cf);
      fwrite(start, 1, end - start, cf);
      fflush(cf);
    }""")
open(p,'w').write(s)
