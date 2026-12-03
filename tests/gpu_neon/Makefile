CC = $(CROSS_COMPILE)gcc
CFLAGS += -DTEXTURE_CACHE_4BPP -DTEXTURE_CACHE_8BPP -DGPU_NEON
CFLAGS += -Wall -ggdb
CFLAGS += -fno-strict-aliasing

ifdef SDL
CFLAGS += -DHAVE_SDL `sdl-config --cflags`
LDLIBS += `sdl-config --libs`
endif

PSX_GPU = ../../plugins/gpu_neon/psx_gpu
CFLAGS += -I$(PSX_GPU) -I../../include

ARCH ?= $(firstword $(subst -, ,$(shell $(CC) -dumpmachine)))

ifdef NEON
ifeq ($(ARCH),aarch64)
CFLAGS += -DNEON_BUILD
OBJ += psx_gpu_arm64_neon.o
else
CFLAGS += -mcpu=cortex-a8 -mfpu=neon -DNEON_BUILD
OBJ += psx_gpu_arm_neon.o
endif
ASFLAGS = $(CFLAGS)
else
CFLAGS += -DNEON_BUILD -DSIMD_BUILD
OBJ += psx_gpu_simd.o
endif
ifndef DEBUG
CFLAGS += -O2 -DNDEBUG
endif

vpath %.c $(PSX_GPU) ../../plugins/gpulib
vpath %.S $(PSX_GPU)
OBJ += psx_gpu_main.o prim.o

all: psx_gpu psx_gpu_rand psx_gpu_bench

psx_gpu: $(OBJ)
	$(CC) -o $@ $(CFLAGS) $^ $(LDFLAGS) $(LDLIBS)

# random command list test, see psx_rand_check.sh
psx_gpu_rand: psx_gpu_rand.o $(filter-out psx_gpu_main.o,$(OBJ))
	$(CC) -o $@ $(CFLAGS) $^ $(LDFLAGS)

# rendering benchmark, see psx_gpu_bench.sh
psx_gpu_bench: psx_gpu_bench.o $(filter-out psx_gpu_main.o,$(OBJ))
	$(CC) -o $@ $(CFLAGS) $^ $(LDFLAGS)

clean:
	$(RM) psx_gpu psx_gpu_rand psx_gpu_bench *.o
