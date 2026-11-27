CC = $(CROSS_COMPILE)gcc
CFLAGS += -DTEXTURE_CACHE_4BPP -DTEXTURE_CACHE_8BPP -DGPU_NEON
CFLAGS += -Wall -ggdb
CFLAGS += -fno-strict-aliasing

CFLAGS += `sdl-config --cflags`
LDLIBS += `sdl-config --libs`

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

all: psx_gpu

psx_gpu: $(OBJ)
	$(CC) -o $@ $(CFLAGS) $^ $(LDFLAGS) $(LDLIBS)

clean:
	$(RM) psx_gpu *.o
