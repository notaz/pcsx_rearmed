# usage: stubrec_patch.py <file>  (in-place, on top of dbg_patch.py + pmap_patch.py; ARM32 only)
# every mem stub entry calls stub_rec(addr, id): counts actual region per stub, dumped to $STUBREC
import sys
p=sys.argv[1]
s=open(p).read()
def rep(a,b):
    global s
    assert s.count(a)==1, a
    s=s.replace(a,b)
rep("""static void do_readstub(struct compile_state *st, int n)
{""","""#include <signal.h>
struct stubrec { u_int blk, pc, mtype, cnt[8]; };
static struct stubrec *srec; static int srec_n, srec_max = 1<<20;
static void srec_dump(void)
{
  const char *f = getenv("STUBREC"); FILE *o; int k;
  if (!f || !(o = fopen(f, "w"))) return;
  for (k = 0; k < srec_n; k++) {
    struct stubrec *r = &srec[k];
    if (r->cnt[0]|r->cnt[1]|r->cnt[2]|r->cnt[3]|r->cnt[4]|r->cnt[5]|r->cnt[6]|r->cnt[7])
      fprintf(o, "%08x %08x %d %u %u %u %u %u %u %u %u\\n", r->blk, r->pc, r->mtype,
        r->cnt[0], r->cnt[1], r->cnt[2], r->cnt[3], r->cnt[4], r->cnt[5], r->cnt[6], r->cnt[7]);
  }
  fclose(o);
}
static void (*srec_prev)(int);
static void srec_sig(int sig) { srec_dump(); if (srec_prev && srec_prev != SIG_DFL && srec_prev != SIG_IGN) srec_prev(sig); _exit(0); }
static void stub_rec(u_int addr, u_int id)
{
  u_int a = addr & 0x1fffffff, r;
  if (a < 0x800000) r = a >= 0x200000 ? 7 : (addr >> 29) == 4 ? 0 : (addr >> 29) == 5 ? 6 : 5; // ram: 80/a0/00/hi-mirror
  else if ((a >> 10) == (0x1f800000 >> 10)) r = 1; // scratchpad
  else if (a >= 0x1f801000 && a < 0x1f803000) r = 2; // io
  else if (a >= 0x1fc00000 && a < 0x1fc80000) r = 3; // bios
  else r = 4;
  srec[id].cnt[r]++;
}
static void stub_rec_emit(struct compile_state *st, int i, int rs, int type)
{
  int id;
  if (!getenv("STUBREC") || rs < 0) return;
  if (!srec) {
    srec = calloc(srec_max, sizeof(*srec));
    srec_prev = signal(SIGTERM, srec_sig); atexit(srec_dump);
  }
  if (srec_n >= srec_max) return;
  id = srec_n++;
  srec[id].blk = st->start; srec[id].pc = st->start + i*4;
  srec[id].mtype = type == STORELR_STUB ? 32 : dbg_mtype[i];
  output_w32(0xe92d500f | (1<<4) | (1<<5)); // push {r0-r5,r12,lr}
  if (rs != 0) emit_mov(rs, 0);
  emit_movimm(id, 1);
  emit_call(stub_rec);
  output_w32(0xe8bd500f | (1<<4) | (1<<5)); // pop
}

static void do_readstub(struct compile_state *st, int n)
{""")
rep("""  assem_debug("do_readstub %x\\n", st->start + i*4);
  set_jump_target(stubs[n].addr, out);
""","""  assem_debug("do_readstub %x\\n", st->start + i*4);
  set_jump_target(stubs[n].addr, out);
  stub_rec_emit(st, i, rs, stubs[n].type);
""")
rep("""  assem_debug("do_writestub %x\\n", st->start + i*4);
  set_jump_target(stubs[n].addr, out);
""","""  assem_debug("do_writestub %x\\n", st->start + i*4);
  set_jump_target(stubs[n].addr, out);
  stub_rec_emit(st, i, rs, stubs[n].type);
""")
rep("""  assem_debug("do_unalignedwritestub %x\\n",st->start + i*4);
  set_jump_target(stubs[n].addr, out);
""","""  assem_debug("do_unalignedwritestub %x\\n",st->start + i*4);
  set_jump_target(stubs[n].addr, out);
  stub_rec_emit(st, i, addr, STORELR_STUB);
""")
rep("""static void *emit_fastpath_cmp_jump(""","""static signed char dbg_mtype[MAXBLOCK]; // 0-4 MTYPE, +8 strong, +16 weak, -1 none
static void *emit_fastpath_cmp_jump(""")
rep("""  if(((smrv_strong|smrv_weak)>>mr)&1) {
    type=get_ptr_mem_type(st, ndrc_smrv_regs[mr]);""","""  if(((smrv_strong|smrv_weak)>>mr)&1) {
    type=get_ptr_mem_type(st, ndrc_smrv_regs[mr]);
    dbg_mtype[i] = type + (((smrv_strong>>mr)&1) ? 8 : 16);""")
rep("""    // use the mirror we are running on
    type=get_ptr_mem_type(st, st->start);""","""    // use the mirror we are running on
    type=get_ptr_mem_type(st, st->start);
    dbg_mtype[i] = type;""")
open(p,'w').write(s)
s=open(p).read()
a="  stubcount = 0;\n"
assert s.count(a)==1
s=s.replace(a, a+"  memset(dbg_mtype, -1, sizeof(dbg_mtype));\n")
open(p,'w').write(s)
