# usage: dbg_patch.py <src new_dynarec.c> <dst> [asm]
import sys
s=open(sys.argv[1]).read()
def rep(a,b):
    global s
    assert s.count(a)==1, a
    s=s.replace(a,b)
rep("""  block_last_compiled = block;
  stat_inc(stat_blocks);""","""  block_last_compiled = block;
  { static int bl = -1; if (bl < 0) bl = getenv("BLKLOG") != NULL;
    if (bl) fprintf(stderr, "blk %08x %u %x %u\\n", block->start, block->len, block->reg_sv_flags, block->tc_len); }
  stat_inc(stat_blocks);""")
a="""  int r = new_recompile_block(vaddr);
  if (likely(r == 0))
    return ndrc_get_addr_ht(vaddr, ht);
"""
rep(a,"""  {
    static int forced = -1;
    static u_int faddr;
    if (forced < 0) { const char *e = getenv("FORCE"); forced = !e; if (e) faddr = strtoul(e, NULL, 0); }
    if (!forced && vaddr - faddr + 0x400 < 0xa00) {
      forced = 1;
      fprintf(stderr, "forcing %08x for %08x\\n", faddr, vaddr);
      new_recompile_block(faddr);
      return get_addr(ht, vaddr, compile_mode);
    }
  }
"""+a)
rep('    SysPrintf("vsync @%08x\\n", t);','    fprintf(stderr, "vsync @%08x b %08x\\n", t, b);')
if len(sys.argv) > 3:
    rep("//#define DISASM\n//#define ASSEM_PRINT\n","#define DISASM\n#define ASSEM_PRINT\n")
    rep("//#define REGMAP_PRINT","#define REGMAP_PRINT")
open(sys.argv[2],'w').write(s)
