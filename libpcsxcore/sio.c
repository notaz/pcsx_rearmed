/***************************************************************************
 *   Copyright (C) 2007 Ryan Schultz, PCSX-df Team, PCSX team              *
 *                                                                         *
 *   This program is free software; you can redistribute it and/or modify  *
 *   it under the terms of the GNU General Public License as published by  *
 *   the Free Software Foundation; either version 2 of the License, or     *
 *   (at your option) any later version.                                   *
 *                                                                         *
 *   This program is distributed in the hope that it will be useful,       *
 *   but WITHOUT ANY WARRANTY; without even the implied warranty of        *
 *   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the         *
 *   GNU General Public License for more details.                          *
 *                                                                         *
 *   You should have received a copy of the GNU General Public License     *
 *   along with this program; if not, write to the                         *
 *   Free Software Foundation, Inc.,                                       *
 *   51 Franklin Street, Fifth Floor, Boston, MA 02111-1307 USA.           *
 ***************************************************************************/

/*
* SIO functions.
*/

#include <stdio.h>
#include <assert.h>
#include "misc.h"
#include "psxcounters.h"
#include "psxevents.h"
#include "sio.h"
#include <sys/stat.h>

#ifdef USE_LIBRETRO_VFS
#include <streams/file_stream_transforms.h>
#include <file/file_path.h>
#endif

/**
 * Retrieves memory card size on the disk, through libretro's VFS, or stat().
 *
 * @returns A 64-bit size, or -1 on error.
 */
static int64_t McdFileSize(const char *path) {
#ifdef USE_LIBRETRO_VFS
	return path_get_size(path);
#else
	struct stat buf;
	if (stat(path, &buf) != -1)
		return buf.st_size;
	return -1;
#endif
}

// Status Flags
#define TX_RDY		0x0001
#define RX_RDY		0x0002
#define TX_EMPTY	0x0004
#define PARITY_ERR	0x0008
#define RX_OVERRUN	0x0010
#define FRAMING_ERR	0x0020
#define SYNC_DETECT	0x0040
#define DSR			0x0080
#define CTS			0x0100
#define IRQ			0x0200

// Control Flags
#define CTRL_TXEN     0x0001
#define CTRL_SEL      0x0002
#define CTRL_RXEN     0x0004 // "force"
#define CTRL_ACK      0x0010
#define CTRL_RESET    0x0040
#define CTRL_RX_IRQ   0x0800
#define CTRL_ACK_IRQ  0x1000
#define CTRL_SLOT2    0x2000

#define StatReg psxHu16ref(0x1044)
#define ModeReg psxHu16ref(0x1048)
#define CtrlReg psxHu16ref(0x104a)
#define BaudReg psxHu16ref(0x104e)

// *** FOR WORKS ON PADS AND MEMORY CARDS *****

static unsigned char buf[256];
static const unsigned char cardh[4] = { 0xff, 0x08, 0x5a, 0x5d };

static unsigned int bufcount;
static unsigned int parp;
static unsigned int mcdst, rdwr;
static unsigned char adrH, adrL;
static unsigned int padst;

char Mcd1Data[MCD_SIZE], Mcd2Data[MCD_SIZE];

unsigned char McdDisable[2];
unsigned char McdFlag[2];

// clk cycle byte
// 4us * 8bits = (PSXCLK / 1000000) * 32; (linuzappz)
// TODO: add SioModePrescaler and BaudReg
#define SIO_CYCLES		535

void sioWrite8(unsigned char value) {
	u16 ctrl = SWAPu16(CtrlReg);
	int port = (ctrl >> 13) & 1, more_data = 0;
#if 0
	s32 framec = psxRegs.cycle - rcnts[3].cycleStart;
	printf("%d:%03d sio write8    %04x %02x st=%d,%d\n", frame_counter,
		(s32)(framec / (PSXCLK / 60 / 263.0f)), ctrl, value, padst, mcdst);
#endif
	switch (padst) {
		case 1:
			if ((value & 0x40) == 0x40) {
				padst = 2; parp = 1;
				switch (ctrl & 0x2002) {
					case 0x0002:
						buf[parp] = PAD1_poll(value, &more_data);
						break;
					case 0x2002:
						buf[parp] = PAD2_poll(value, &more_data);
						break;
				}

				if (more_data) {
					bufcount = parp + 1;
					set_event(PSXINT_SIO, SIO_CYCLES);
				}
			}
			else padst = 0;
			return;
		case 2:
			if (parp < 255)
				parp++;
			switch (ctrl & 0x2002) {
				case 0x0002: buf[parp] = PAD1_poll(value, &more_data); break;
				case 0x2002: buf[parp] = PAD2_poll(value, &more_data); break;
			}

			if (more_data)
				bufcount = parp + 1;
			if (((ctrl & CTRL_ACK_IRQ) && more_data) ||
			     (ctrl & CTRL_RX_IRQ)) {
				set_event(PSXINT_SIO, SIO_CYCLES);
			}
			return;
	}

	switch (mcdst) {
		case 1:
			set_event(PSXINT_SIO, SIO_CYCLES);
			if (rdwr) { parp++; return; }
			parp = 1;
			switch (value) {
				case 0x52: rdwr = 1; break;
				case 0x57: rdwr = 2; break;
				default: mcdst = 0;
			}
			return;
		case 2: // address H
			set_event(PSXINT_SIO, SIO_CYCLES);
			adrH = value;
			*buf = 0;
			parp = 0;
			bufcount = 1;
			mcdst = 3;
			return;
		case 3: // address L
			set_event(PSXINT_SIO, SIO_CYCLES);
			adrL = value;
			*buf = adrH;
			parp = 0;
			bufcount = 1;
			mcdst = 4;
			return;
		case 4:
			set_event(PSXINT_SIO, SIO_CYCLES);
			parp = 0;
			switch (rdwr) {
				case 1: // read
					buf[0] = 0x5c;
					buf[1] = 0x5d;
					buf[2] = adrH;
					buf[3] = adrL;
					switch (ctrl & 0x2002) {
						case 0x0002:
							memcpy(&buf[4], Mcd1Data + (adrL | (adrH << 8)) * 128, 128);
							break;
						case 0x2002:
							memcpy(&buf[4], Mcd2Data + (adrL | (adrH << 8)) * 128, 128);
							break;
					}
					{
					char xor = 0;
					int i;
					for (i = 2; i < 128 + 4; i++)
						xor ^= buf[i];
					buf[132] = xor;
					}
					buf[133] = 0x47;
					bufcount = 133;
					break;
				case 2: // write
					buf[0] = adrL;
					buf[1] = value;
					buf[129] = 0x5c;
					buf[130] = 0x5d;
					buf[131] = 0x47;
					bufcount = 131;
					break;
			}
			mcdst = 5;
			return;
		case 5:
			parp++;
			if (//(rdwr == 1 && parp == 132) ||
			    (rdwr == 2 && parp == 129)) {
				// clear the "new card" flag
				McdFlag[port] &= ~8;
			}
			if (rdwr == 2) {
				if (parp < 128) buf[parp + 1] = value;
			}
			set_event(PSXINT_SIO, SIO_CYCLES);
			return;
	}

	switch (value) {
		case 0x01: // start pad
			StatReg |= SWAPu16(RX_RDY);		// Transfer is Ready

			switch (ctrl & 0x2002) {
				case 0x0002: buf[0] = PAD1_startPoll(); break;
				case 0x2002: buf[0] = PAD2_startPoll(); break;
			}
			bufcount = 1;
			parp = 0;
			padst = 1;
			set_event(PSXINT_SIO, SIO_CYCLES);
			return;
		case 0x81: // start memcard
			if (McdDisable[port])
				goto no_device;
			memcpy(buf, cardh, 4);
			buf[1] = McdFlag[port];
			StatReg |= SWAPu16(RX_RDY);
			parp = 0;
			bufcount = 3;
			mcdst = 1;
			rdwr = 0;
			set_event(PSXINT_SIO, SIO_CYCLES);
			return;
		default:
		no_device:
			StatReg |= SWAPu16(RX_RDY);
			buf[0] = 0xff;
			parp = 0;
			bufcount = 0;
			return;
	}
}

void sioWriteMode16(unsigned short value) {
	ModeReg = SWAPu16(value & 0x013f);
}

void sioWriteCtrl16(unsigned short value) {
#if 0
	s32 framec = psxRegs.cycle - rcnts[3].cycleStart;
	printf("%d:%03d sio ctrl      %04x->%04x\n", frame_counter,
		(s32)(framec / (PSXCLK / 60 / 263.0f)), CtrlReg, value);
#endif
	if (value & CTRL_ACK) StatReg &= SWAPu16(~IRQ);
	if ((value & CTRL_RESET) || !(value & CTRL_SEL)) {
		padst = 0; mcdst = 0; parp = 0;
		StatReg = SWAPu16(TX_RDY | TX_EMPTY);
		psxRegs.interrupt &= ~(1 << PSXINT_SIO);
	}
	CtrlReg = SWAPu16(value & 0x3f2f);
}

unsigned char sioRead8() {
	u16 ctrl = SWAPu16(CtrlReg);
	u8 ret = 0;

	if (StatReg & SWAPu16(RX_RDY)) {
//		StatReg &= SWAPu16(~RX_OVERRUN);
		ret = buf[parp];
		if (parp == bufcount) {
			StatReg &= SWAPu16(~RX_RDY);	// Receive is not Ready now
			if (mcdst == 5) {
				mcdst = 0;
				if (rdwr == 2) {
					switch (ctrl & 0x2002) {
						case 0x0002:
							memcpy(Mcd1Data + (adrL | (adrH << 8)) * 128, &buf[1], 128);
							SaveMcd(1, (adrL | (adrH << 8)) * 128, 128);
							break;
						case 0x2002:
							memcpy(Mcd2Data + (adrL | (adrH << 8)) * 128, &buf[1], 128);
							SaveMcd(2, (adrL | (adrH << 8)) * 128, 128);
							break;
					}
				}
			}
			if (padst == 2) padst = 0;
			if (mcdst == 1) {
				mcdst = 2;
				StatReg |= SWAPu16(RX_RDY);
			}
		}
	}

#if 0
	s32 framec = psxRegs.cycle - rcnts[3].cycleStart;
	printf("%d:%03d sio read8  %2d %04x %02x\n", frame_counter,
		(s32)((float)framec / (PSXCLK / 60 / 263.0f)), parp, ctrl, ret);
#endif
	return ret;
}

#if 0
unsigned short sioReadStat16() {
	s32 framec = psxRegs.cycle - rcnts[3].cycleStart;
	printf("%d:%03d sio rd stat   %04x\n", frame_counter,
		(s32)(framec / (PSXCLK / 60 / 263.0f)), StatReg);
	return SWAPu16(StatReg);
}
#endif

void sioInterrupt() {
#ifdef PAD_LOG
	PAD_LOG("Sio Interrupt (CP0.Status = %x)\n", psxRegs.CP0.n.Status);
#endif
//	SysPrintf("Sio Interrupt\n");
	if (!(StatReg & SWAPu16(IRQ))) {
		StatReg |= SWAPu16(IRQ);
		psxHu32ref(0x1070) |= SWAPu32(0x80);
	}
}

void LoadMcd(int mcd, const char *str) {
	FILE *f;
	char *data = NULL;

	McdFlush(1);

	if (mcd == 1)
		data = Mcd1Data;
	else if (mcd == 2)
		data = Mcd2Data;
	else {
		assert(0);
		return;
	}

	McdFlag[mcd - 1] |= 8; // mark as new
	McdDisable[mcd - 1] = 0;

	if (str == NULL || strcmp(str, "none") == 0) {
		McdDisable[mcd - 1] = 1;
		return;
	}
	if (*str == 0)
		return;

	f = fopen(str, "rb");
	if (f == NULL) {
		SysPrintf(_("The memory card %s doesn't exist - creating it\n"), str);
		CreateMcd(str);
		f = fopen(str, "rb");
		if (f != NULL) {
			int64_t sz = McdFileSize(str);
			if (sz == MCD_SIZE + 64)
				fseek(f, 64, SEEK_SET);
			else if (sz == MCD_SIZE + 3904)
				fseek(f, 3904, SEEK_SET);
			if (fread(data, 1, MCD_SIZE, f) != MCD_SIZE) {
#ifndef NDEBUG
				SysPrintf(_("File IO error in <%s:%s>.\n"), __FILE__, __func__);
#endif
				memset(data, 0x00, MCD_SIZE);
			}
			fclose(f);
		}
		else
			SysMessage(_("Memory card %s failed to load!\n"), str);
	}
	else {
		int64_t sz = McdFileSize(str);
		SysPrintf(_("Loading memory card %s\n"), str);
		if (sz == MCD_SIZE + 64)
			fseek(f, 64, SEEK_SET);
		else if (sz == MCD_SIZE + 3904)
			fseek(f, 3904, SEEK_SET);
		if (fread(data, 1, MCD_SIZE, f) != MCD_SIZE) {
#ifndef NDEBUG
			SysPrintf(_("File IO error in <%s:%s>.\n"), __FILE__, __func__);
#endif
			memset(data, 0x00, MCD_SIZE);
		}
		fclose(f);
	}
}

void LoadMcds(const char *mcd1, const char *mcd2) {
	LoadMcd(1, mcd1);
	LoadMcd(2, mcd2);
}

// Memcard writes are deferred for platforms with slow i/o: write the file
// when a data block's last frame gets written, or else once the game stops
// writing for a while (for partial updates, directory-only changes).
#define MCD_FLUSH_DELAY 30 // frames
#define MCD_BLOCK_SIZE (MCD_SIZE / 16)

static struct {
	char path[sizeof(Config.Mcd1)];
	unsigned int frame;  // of the last write
	unsigned short dirty; // bitmask of 8K blocks
} mcd_pending[2];

static void mcd_write(int i)
{
	char *data = i ? Mcd2Data : Mcd1Data;
	const char *mcd = mcd_pending[i].path;
	unsigned int dirty = mcd_pending[i].dirty;
	int64_t sz, ofs = 0;
	int b, e;
	FILE *f;

	mcd_pending[i].dirty = 0;
	f = fopen(mcd, "r+b");
	if (f == NULL) {
		ConvertMcd(mcd, data);
		return;
	}
	sz = McdFileSize(mcd);
	if (sz == MCD_SIZE + 64)
		ofs = 64;
	else if (sz == MCD_SIZE + 3904)
		ofs = 3904;
	for (b = 0; b < 16; b = e) {
		if (!(dirty & (1u << b))) {
			e = b + 1;
			continue;
		}
		for (e = b + 1; e < 16 && (dirty & (1u << e)); e++)
			;
		fseek(f, ofs + b * MCD_BLOCK_SIZE, SEEK_SET);
		fwrite(data + b * MCD_BLOCK_SIZE, 1, (e - b) * MCD_BLOCK_SIZE, f);
	}
	fclose(f);
}

// force: write now, else only if the game stopped writing for a while
void McdFlush(int force) {
	int i;
	for (i = 0; i < 2; i++) {
		if (!mcd_pending[i].dirty)
			continue;
		if (force || (unsigned int)(frame_counter - mcd_pending[i].frame) >= MCD_FLUSH_DELAY)
			mcd_write(i);
	}
}

// mcd: card number, 1 or 2
void SaveMcd(int mcd, uint32_t adr, int size) {
	const char *path = mcd == 1 ? Config.Mcd1 : Config.Mcd2;
	int i = mcd - 1;
	int b;

	if ((unsigned int)i >= 2) {
		assert(0);
		return;
	}
	if (*path == 0 || strcmp(path, "none") == 0)
		return;
	if (size <= 0 || adr + size > MCD_SIZE)
		return;

	if (mcd_pending[i].dirty && strcmp(mcd_pending[i].path, path) != 0)
		mcd_write(i);
	if (!mcd_pending[i].dirty)
		snprintf(mcd_pending[i].path, sizeof(mcd_pending[i].path), "%s", path);
	for (b = adr / MCD_BLOCK_SIZE; b <= (adr + size - 1) / MCD_BLOCK_SIZE; b++)
		mcd_pending[i].dirty |= 1u << b;
	mcd_pending[i].frame = frame_counter;

	if (adr + size > MCD_BLOCK_SIZE && (adr + size) % MCD_BLOCK_SIZE == 0)
		mcd_write(i);
}

void CreateMcd(const char *mcd) {
	FILE *f;
	int64_t sz;
	int s = MCD_SIZE;
	int i = 0, j;

	f = fopen(mcd, "wb");
	if (f == NULL) {
		SysPrintf("CreateMcd: couldn't open %s\n", mcd);
		return;
	}

	sz = McdFileSize(mcd);
	if (sz != -1) {
		if ((sz == MCD_SIZE + 3904) || strstr(mcd, ".gme")) {
			s = s + 3904;
			fputc('1', f);
			s--;
			fputc('2', f);
			s--;
			fputc('3', f);
			s--;
			fputc('-', f);
			s--;
			fputc('4', f);
			s--;
			fputc('5', f);
			s--;
			fputc('6', f);
			s--;
			fputc('-', f);
			s--;
			fputc('S', f);
			s--;
			fputc('T', f);
			s--;
			fputc('D', f);
			s--;
			for (i = 0; i < 7; i++) {
				fputc(0, f);
				s--;
			}
			fputc(1, f);
			s--;
			fputc(0, f);
			s--;
			fputc(1, f);
			s--;
			fputc('M', f);
			s--;
			fputc('Q', f);
			s--;
			for (i = 0; i < 14; i++) {
				fputc(0xa0, f);
				s--;
			}
			fputc(0, f);
			s--;
			fputc(0xff, f);
			while (s-- > (MCD_SIZE + 1))
				fputc(0, f);
		} else if ((sz == MCD_SIZE + 64) || strstr(mcd, ".mem") || strstr(mcd, ".vgs")) {
			s = s + 64;
			fputc('V', f);
			s--;
			fputc('g', f);
			s--;
			fputc('s', f);
			s--;
			fputc('M', f);
			s--;
			for (i = 0; i < 3; i++) {
				fputc(1, f);
				s--;
				fputc(0, f);
				s--;
				fputc(0, f);
				s--;
				fputc(0, f);
				s--;
			}
			fputc(0, f);
			s--;
			fputc(2, f);
			while (s-- > (MCD_SIZE + 1))
				fputc(0, f);
		}
	}
	fputc('M', f);
	s--;
	fputc('C', f);
	s--;
	while (s-- > (MCD_SIZE - 127))
		fputc(0, f);
	fputc(0xe, f);
	s--;

	for (i = 0; i < 15; i++) { // 15 blocks
		fputc(0xa0, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0xff, f);
		s--;
		fputc(0xff, f);
		s--;
		for (j = 0; j < 117; j++) {
			fputc(0x00, f);
			s--;
		}
		fputc(0xa0, f);
		s--;
	}

	for (i = 0; i < 20; i++) {
		fputc(0xff, f);
		s--;
		fputc(0xff, f);
		s--;
		fputc(0xff, f);
		s--;
		fputc(0xff, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0x00, f);
		s--;
		fputc(0xff, f);
		s--;
		fputc(0xff, f);
		s--;
		for (j = 0; j < 118; j++) {
			fputc(0x00, f);
			s--;
		}
	}

	while ((s--) >= 0)
		fputc(0, f);

	fclose(f);
}

void ConvertMcd(const char *mcd, char *data) {
	FILE *f;
	int i = 0;
	int s = MCD_SIZE;

	if (strstr(mcd, ".gme")) {
		f = fopen(mcd, "wb");
		if (f != NULL) {
			fwrite(data - 3904, 1, MCD_SIZE + 3904, f);
			fclose(f);
		}
		f = fopen(mcd, "r+");
		if (f == NULL) return;
		s = s + 3904;
		fputc('1', f); s--;
		fputc('2', f); s--;
		fputc('3', f); s--;
		fputc('-', f); s--;
		fputc('4', f); s--;
		fputc('5', f); s--;
		fputc('6', f); s--;
		fputc('-', f); s--;
		fputc('S', f); s--;
		fputc('T', f); s--;
		fputc('D', f); s--;
		for (i = 0; i < 7; i++) {
			fputc(0, f); s--;
		}
		fputc(1, f); s--;
		fputc(0, f); s--;
		fputc(1, f); s--;
		fputc('M', f); s--;
		fputc('Q', f); s--;
		for(i=0;i<14;i++) {
			fputc(0xa0, f); s--;
		}
		fputc(0, f); s--;
		fputc(0xff, f);
		while (s-- > (MCD_SIZE+1)) fputc(0, f);
		fclose(f);
	} else if(strstr(mcd, ".mem") || strstr(mcd,".vgs")) {
		f = fopen(mcd, "wb");
		if (f != NULL) {
			fwrite(data-64, 1, MCD_SIZE+64, f);
			fclose(f);
		}
		f = fopen(mcd, "r+");
		if (f == NULL) return;
		s = s + 64;
		fputc('V', f); s--;
		fputc('g', f); s--;
		fputc('s', f); s--;
		fputc('M', f); s--;
		for(i=0;i<3;i++) {
			fputc(1, f); s--;
			fputc(0, f); s--;
			fputc(0, f); s--;
			fputc(0, f); s--;
		}
		fputc(0, f); s--;
		fputc(2, f);
		while (s-- > (MCD_SIZE+1)) fputc(0, f);
		fclose(f);
	} else {
		f = fopen(mcd, "wb");
		if (f != NULL) {
			fwrite(data, 1, MCD_SIZE, f);
			fclose(f);
		}
	}
}

void GetMcdBlockInfo(int mcd, int block, McdBlock *Info) {
	unsigned char *data = NULL, *ptr;
	char *str, *sstr;
	unsigned short clut[16];
	unsigned short c;
	int i, s, x, skip;

	memset(Info, 0, sizeof(McdBlock));

	if (mcd != 1 && mcd != 2)
		return;

	if (McdDisable[mcd - 1])
		return;

	if (mcd == 1) data = (unsigned char *)Mcd1Data;
	if (mcd == 2) data = (unsigned char *)Mcd2Data;

	ptr = data + block * 8192 + 2;

	Info->IconCount = *ptr & 0x3;

	ptr += 2;

	x = 0;

	str = Info->Title;
	sstr = Info->sTitle;

	s = skip = 0;
	for (i = 0; i < 48; i++) {
		c = *(ptr) << 8;
		c |= *(ptr + 1);
		if (!c) break;

		// Convert ASCII characters to half-width
		if (c >= 0x8281 && c <= 0x829A)
			c = (c - 0x8281) + 'a';
		else if (c >= 0x824F && c <= 0x827A)
			c = (c - 0x824F) + '0';
		else if (c == 0x8140) c = ' ';
		else if (c == 0x8143) c = ',';
		else if (c == 0x8144) c = '.';
		else if (c == 0x8146) c = ':';
		else if (c == 0x8147) c = ';';
		else if (c == 0x8148) c = '?';
		else if (c == 0x8149) c = '!';
		else if (c == 0x815E) c = '/';
		else if (c == 0x8168) c = '"';
		else if (c == 0x8169) c = '(';
		else if (c == 0x816A) c = ')';
		else if (c == 0x816D) c = '[';
		else if (c == 0x816E) c = ']';
		else if (c == 0x817C) c = '-';
		else {
			if (!skip++)
				str[s++] = ' ';
			sstr[x++] = *ptr++; sstr[x++] = *ptr++;
			continue;
		}

		skip = 0;
		str[s++] = sstr[x++] = c;
		ptr += 2;
	}

	trim(str);
	trim(sstr);

	ptr = data + block * 8192 + 0x60; // icon palette data
	memcpy(clut, ptr, 16*2);

	for (i = 0; i < Info->IconCount; i++) {
		short *icon = &Info->Icon[i * 16 * 16];

		ptr = data + block * 8192 + 128 + 128 * i; // icon data

		for (x = 0; x < 16 * 16; ) {
			icon[x++] = clut[*ptr & 0xf];
			icon[x++] = clut[*ptr >> 4];
			ptr++;
		}
	}

	ptr = data + block * 128;

	Info->Flags = *ptr;

	ptr += 0xa;
	strncpy(Info->ID, (char *)ptr, 12);
	ptr += 12;
	strncpy(Info->Name, (char *)ptr, 16);
}

void sioReset() {
	StatReg = SWAPu16(TX_RDY | TX_EMPTY);
	McdFlag[0] = McdFlag[1] = 8;
}

int sioFreeze(void *f, int Mode) {
	u16 StatReg_ = SWAPu16(StatReg);
	u16 ModeReg_ = SWAPu16(ModeReg);
	u16 CtrlReg_ = SWAPu16(CtrlReg);
	u16 BaudReg_ = SWAPu16(BaudReg);
	gzfreeze(buf, sizeof(buf));
	gzfreeze(&StatReg_, sizeof(StatReg_)); // compat
	gzfreeze(&ModeReg_, sizeof(ModeReg_));
	gzfreeze(&CtrlReg_, sizeof(CtrlReg_));
	gzfreeze(&BaudReg_, sizeof(BaudReg_));
	gzfreeze(&bufcount, sizeof(bufcount));
	gzfreeze(&parp, sizeof(parp));
	gzfreeze(&mcdst, sizeof(mcdst));
	gzfreeze(&rdwr, sizeof(rdwr));
	gzfreeze(&adrH, sizeof(adrH));
	gzfreeze(&adrL, sizeof(adrL));
	gzfreeze(&padst, sizeof(padst));
	if (Mode == 0) {
		StatReg = SWAPu16(StatReg_);
		ModeReg = SWAPu16(ModeReg_);
		CtrlReg = SWAPu16(CtrlReg_);
		BaudReg = SWAPu16(BaudReg_);
		// card likely changed since the state save,
		// let the game know
		McdFlag[0] |= 8;
		McdFlag[1] |= 8;
	}

	return 0;
}
