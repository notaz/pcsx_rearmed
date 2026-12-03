# gpu_unai_bench for the 3DS (devkitARM + libctru), flags as in
# Makefile.libretro platform=ctr. The dumps are packed into romfs.
#  make [RUNNER=/path/to/3dsrunner/runner] [DUMPS=../../gpu_neon/gpu_dumps_all]
# NODUMPS=1 leaves the dumps out, copy romfs/ (make romfs/dumps.txt) to
# sdmc:/gpu_unai_bench/ for that (also used if present otherwise)
# RUNNER links in 3dsrunner (remote upload/run + output over wifi), then:
#  $(RUNNER)/3dsrun gpu_unai_bench.3dsx [min_sec] [rounds] [nospeedup] [only=<dump>]
ifeq ($(strip $(DEVKITARM)),)
$(error "set DEVKITARM")
endif
DEVKITPRO ?= $(DEVKITARM)/..
CTRULIB ?= $(DEVKITPRO)/libctru
PREFIX = $(DEVKITARM)/bin/arm-none-eabi-
TOOLS = $(DEVKITPRO)/tools/bin
CC = $(PREFIX)gcc
CXX = $(PREFIX)g++

ROOT = ../../..
UNAI = $(ROOT)/plugins/gpu_unai
GPULIB = $(ROOT)/plugins/gpulib
DUMPS ?= ../../gpu_neon/gpu_dumps_all

ARCH = -march=armv6k -mtune=mpcore -mfloat-abi=hard -marm -mfpu=vfp -mtp=soft
CFLAGS = $(ARCH) -mword-relocations -fomit-frame-pointer -O3 -Wall -g \
	-DARM11 -D_3DS -D__3DS__ -DGPU_UNAI_USE_FLOATMATH -DNDEBUG \
	-DREARMED -DUSE_GPULIB=1 -DGPU_UNAI_NO_OLD \
	-I$(GPULIB) -I$(ROOT)/include -I$(ROOT)/frontend -I$(CTRULIB)/include
CXXFLAGS = $(CFLAGS) -fno-exceptions -fno-rtti
ASFLAGS = $(CFLAGS)
LDFLAGS = -specs=3dsx.specs $(ARCH) -L$(CTRULIB)/lib
LIBS = -lctru -lm

OBJ = gpu_unai_bench_3ds.o gpulib_if.o prim.o gpu_arm.o \
	memcpymove-v6l.o memset-v6l.o
ifdef RUNNER
OBJ += runner.o
include $(RUNNER)/runner.mk
endif

vpath %.cpp $(UNAI)
vpath %.S $(UNAI) $(ROOT)/deps/arm-mem
vpath %.c $(GPULIB) $(RUNNER)

all: gpu_unai_bench.3dsx

gpulib_if.o: $(wildcard $(UNAI)/*.h)
gpu_unai_bench_3ds.o: ../gpu_unai_bench.c

gpu_unai_bench.elf: $(OBJ)
	$(CXX) -o $@ $(LDFLAGS) $^ $(LIBS)

gpu_unai_bench.smdh:
	$(TOOLS)/smdhtool --create "gpu_unai_bench" "pcsx_rearmed gpu_unai benchmark" "pcsx_rearmed" \
		$(CTRULIB)/default_icon.png $@

# romfs/<dump>/{pre,list} + dumps.txt, only the files the benchmark needs
romfs/dumps.txt:
	rm -rf romfs; mkdir romfs
	for p in $(DUMPS)/gpu_dumps_*; do \
	  [ -f $$p/dump3.dump -a -f $$p/list.dump ] || continue; \
	  n=$${p##*/gpu_dumps_}; pre=$$p/dump3.dump; \
	  [ -f $$p/dump1.dump ] && pre=$$p/dump1.dump; \
	  mkdir romfs/$$n; cp $$pre romfs/$$n/pre; cp $$p/list.dump romfs/$$n/list; \
	  echo $$n >> $@; \
	done

ifdef NODUMPS
gpu_unai_bench.3dsx: gpu_unai_bench.elf gpu_unai_bench.smdh
	$(TOOLS)/3dsxtool $< $@ --smdh=gpu_unai_bench.smdh
	./check3dsx.py $@ || { rm -f $@; false; }
else
gpu_unai_bench.3dsx: gpu_unai_bench.elf gpu_unai_bench.smdh romfs/dumps.txt
	$(TOOLS)/3dsxtool $< $@ --smdh=gpu_unai_bench.smdh --romfs=romfs
	./check3dsx.py $@ || { rm -f $@; false; }
endif

clean:
	$(RM) -r *.o *.elf *.3dsx *.smdh romfs

.PHONY: all clean
