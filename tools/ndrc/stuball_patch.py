# STUBALL: route every non-const memory access through its stub (for stub_rec region counting)
import sys
p=sys.argv[1]; s=open(p).read()
a="""      *offset_reg = get_ro_reg(i_regs, 0);
  }

  return jaddr;
}"""
assert s.count(a)==1
s=s.replace(a,"""      *offset_reg = get_ro_reg(i_regs, 0);
  }
  { static int sa = -1; if (sa < 0) sa = getenv("STUBALL") != NULL;
    if (sa && jaddr) { set_jump_target(jaddr, out); jaddr = out; emit_jmp(0); } }

  return jaddr;
}""")
open(p,'w').write(s)
