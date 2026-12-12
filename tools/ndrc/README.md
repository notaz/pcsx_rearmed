new_dynarec analysis tools
==========================

Debug patches and scripts for studying the code new_dynarec generates:
per-instruction profiles, host code of blocks, memory access prediction.
The `*_patch.py` scripts rewrite sources of a scratch copy of the tree;
they assert on the exact text they replace, so they may need updating as
the code changes. The stub instrumentation emits ARM32 code.

Source patches (apply to a copy, then build as usual)
-----------------------------------------------------

- `dbg_patch.py <new_dynarec.c> <out> [asm]` - base debug patch:
  `BLKLOG=1` logs compiled blocks (start, len, flags, host size) to stderr,
  `FORCE=addr` forces compiling a block from `addr` (for looking at a
  block that normally starts elsewhere), vsync hack log. With a 3rd arg
  DISASM/ASSEM_PRINT/REGMAP_PRINT are enabled too.
- `pmap_patch.py <new_dynarec.c>` (on top of dbg_patch) - with
  `PCSXR_PERF_MAP=1` the perf map gets a symbol per MIPS instruction
  (`ndrc_i_<block>_<pc>`), block prologue (`ndrc_p_<block>`) and stub area
  (`ndrc_s_<block>`); host code of every compiled block is appended to
  `/tmp/ndrc_code.bin` (for hostdis.py).
- `stubrec_patch.py <new_dynarec.c>` (on top of the two above, ARM32) -
  `STUBREC=file`: every memory stub counts the region (ram/mirrors,
  scratchpad, io, bios, other) of the addresses it gets, along with the
  memory type the dynarec predicted for that site. Dumped on exit/SIGTERM.
- `stuball_patch.py <new_dynarec.c>` (on top of stubrec) - `STUBALL=1`
  routes every non-const access through its stub, so STUBREC counts all
  accesses, not just mispredictions.
- `memplace_patch.py <psxmem.c>` - `SPM=addr`/`SPH=addr` place psx RAM /
  scratchpad at other host addresses, e.g. `SPM=0x13000000 SPH=0x13400000`
  for the 3DS layout (non-zero ram_offset, no identity mapped scratchpad)
  on a Linux board.

Scripts
-------

- `hostdis.py <code.bin> <perf.map> <block_hex> [from_pc to_pc]` - host
  disassembly of a block with MIPS pc labels (`-- s` marks the stubs).
- `blkprof.py <savestate> <syms> <block_hex> [len]` - MIPS listing of a
  block (from the savestate's RAM) with perf sample counts per
  instruction; `<syms>` is `perf report --sort sym -n --stdio` output.
- `stubmap.py <code.bin> <perf.map> <block_hex>` - perf samples in a
  block's stub area (`count ip` lines on stdin, e.g. from
  `perf script -F ip,sym`) attributed to the MIPS instruction that
  branches to the stub.
- `srec_sum.py <dir>` - summary of STUBREC dumps (`<state>.rec`, with
  `<state>.out` containing vsps lines): mispredictions per frame by kind
  and by speculation strength (none/weak/strong). Without STUBALL only.
- `sa_sum.py <dir>` - same for STUBALL+STUBREC dumps: all accesses per
  frame by region, scratchpad ones split into correctly/mis-predicted.
- `vsps_cmp.py <prefix> <a> <b>` - compare benchmark runs
  `<prefix>_<a|b>_<state>_<1..3>.out` by median vsps.
- `mipsdis.py` - R3000A disassembler and savestate RAM reader (module).

Typical use
-----------

    cp -r <tree> /tmp/b && cd /tmp/b
    N=libpcsxcore/new_dynarec/new_dynarec.c
    python3 tools/ndrc/dbg_patch.py $N /tmp/nd.c && cp /tmp/nd.c $N
    python3 tools/ndrc/pmap_patch.py $N
    make
    PCSXR_PERF_MAP=1 perf record -e cycles:u ./pcsx -cfg bench.cfg -loadf state
    perf report --sort sym -n --stdio > state.syms
    cp /tmp/perf-<pid>.map state.map; cp /tmp/ndrc_code.bin state.code
    tools/ndrc/blkprof.py state state.syms 80021234
    tools/ndrc/hostdis.py state.code state.map 80021234

The frame limiter should be off for benchmarks (see the frontend config).
