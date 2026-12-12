# usage: memplace_patch.py <psxmem.c>  (in-place)
# SPM=addr / SPH=addr env: map psx RAM / scratchpad at a given host address instead
# of 0x80000000 / 0x1f800000, e.g. SPM=0x13000000 SPH=0x13400000 to mimic the 3DS
# (non-zero ram_offset -> ROREG, non-identity scratchpad) on a Linux ARM board
import sys
p=sys.argv[1]; s=open(p).read()
def rep(a,b):
    global s
    assert s.count(a)==1, a
    s=s.replace(a,b)
rep("	ptr = psxMap(0x80000000, 0x00210000, 1, MAP_TAG_RAM);",
    "	ptr = getenv(\"SPM\") ? psxMap(strtoul(getenv(\"SPM\"), NULL, 0), 0x00210000, 1, MAP_TAG_RAM) : psxMap(0x80000000, 0x00210000, 1, MAP_TAG_RAM);\n\tfprintf(stderr, \"psxM %p\\n\", ptr);")
rep("	ptr = psxMap(0x1f800000, 0x10000, 0, MAP_TAG_OTHER);",
    "	ptr = psxMap(getenv(\"SPH\") ? strtoul(getenv(\"SPH\"), NULL, 0) : 0x1f800000, 0x10000, 0, MAP_TAG_OTHER);\n\tfprintf(stderr, \"psxH %p\\n\", ptr);")
open(p,'w').write(s)
