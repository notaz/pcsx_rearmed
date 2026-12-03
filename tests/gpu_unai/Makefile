# for arm32, pass the cpu flags in CFLAGS, for example
#  make CROSS_COMPILE=arm-linux-gnueabihf- CFLAGS="-mcpu=cortex-a8 -mfpu=neon -marm"
#  make CROSS_COMPILE=arm-unknown-linux-uclibcgnueabi- CFLAGS="-mcpu=arm926ej-s -marm"
CC = $(CROSS_COMPILE)gcc
CXX = $(CROSS_COMPILE)g++

UNAI = ../../plugins/gpu_unai
GPULIB = ../../plugins/gpulib
override CFLAGS += -I$(GPULIB) -I../../include -I../../frontend
override CFLAGS += -DREARMED -DUSE_GPULIB=1
# OLD=1 also builds the old renderer (select it with env OLD=1 at runtime)
ifndef OLD
override CFLAGS += -DGPU_UNAI_NO_OLD
endif
override CFLAGS += -Wall -ggdb
ifndef DEBUG
override CFLAGS += -O2 -DNDEBUG
endif
override CXXFLAGS += $(CFLAGS) -fno-exceptions -fno-rtti
override ASFLAGS += $(CFLAGS)
LDFLAGS += -static

ARCH ?= $(firstword $(subst -, ,$(shell $(CC) -dumpmachine)))

OBJ = gpu_unai_bench.o gpulib_if.o prim.o
ifdef OLD
OBJ += if.o
endif
ifeq ($(ARCH),arm)
OBJ += gpu_arm.o
endif

vpath %.cpp $(UNAI) $(UNAI)/old
vpath %.S $(UNAI)
vpath %.c $(GPULIB)

all: gpu_unai_bench

# same as the main Makefile
ifndef DEBUG
gpulib_if.o if.o: override CXXFLAGS += -O3
endif
gpulib_if.o: $(wildcard $(UNAI)/*.h)
if.o: $(wildcard $(UNAI)/old/*.h)

gpu_unai_bench: $(OBJ)
	$(CXX) -o $@ $(CFLAGS) $^ $(LDFLAGS)

clean:
	$(RM) gpu_unai_bench *.o
