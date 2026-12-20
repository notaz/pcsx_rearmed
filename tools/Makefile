CFLAGS += -Wall -O2

TARGETS = mkm2cd psxcimg cd2bin
all: $(TARGETS)

# cd2bin builds libpcsxcore/cdriso.c (#included) + libchdr
LCHDR = ../deps/libchdr
# deps/ may hold several versions of a lib, take the newest
lchdr_dep = $(shell ls -d $(LCHDR)/deps/$(1)-* 2>/dev/null | sort -V | tail -n 1)
LCHDR_LZMA = $(call lchdr_dep,lzma)
LCHDR_ZSTD = $(call lchdr_dep,zstd)
LCHDR_SRCS = $(wildcard $(LCHDR)/src/libchdr_*.c) \
	$(LCHDR_LZMA)/src/LzmaDec.c \
	$(LCHDR_ZSTD)/zstddeclib.c
cd2bin: CFLAGS += -I../include -I../libpcsxcore -I$(LCHDR)/include \
	-I$(LCHDR_LZMA)/include -I$(LCHDR_ZSTD) \
	-DHAVE_CHD -DCHDR_SYSTEM_ZLIB -DWANT_SUBCODE=1 \
	-DWANT_RAW_DATA_SECTOR=1 -DVERIFY_BLOCK_CRC=1 -Wno-unused-function
cd2bin: LDLIBS += -lz
cd2bin: cd2bin.c ../libpcsxcore/cdriso.c $(LCHDR_SRCS)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ cd2bin.c $(LCHDR_SRCS) $(LDLIBS)
psxcimg: LDLIBS += -lz

clean:
	$(RM) $(TARGETS)

.PHONY: all clean
