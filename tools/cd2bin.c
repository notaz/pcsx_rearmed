/*
 * cd2bin - convert any CD image the emulator can open back to .cue/.bin
 *
 * Uses libpcsxcore/cdriso.c directly (it's #included to get at the
 * track table and format specific readers), so every format the emulator
 * supports is supported here: .cue/.bin, .toc, .ccd/.img, .mds/.mdf,
 * .pbp (incl. multidisc), .cbn/.cso (ciso), .chd, plain .iso/.bin
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 */

#ifdef _MSC_VER
#define _CRT_SECURE_NO_WARNINGS
#define _CRT_NONSTDC_NO_WARNINGS
#endif

/* before cdriso.c, which needs it for fstat() but includes it only !_WIN32 */
#include <sys/types.h>
#include <sys/stat.h>
#ifdef _MSC_VER
#define S_ISDIR(m) (((m) & S_IFMT) == S_IFDIR)
#define off_t __int64 /* msvc's is 32bit */
#define stat _stat64
#define fstat _fstat64
#define fseeko _fseeki64
#define ftello _ftelli64
#define strncasecmp _strnicmp
#endif

#include "../libpcsxcore/cdriso.c"

#include <stdarg.h>

/* stubs for what cdriso.c needs from the rest of the emulator */
PcsxConfig Config;
static int verbose;

void SysPrintf(const char *fmt, ...)
{
	va_list ap;
	if (!verbose)
		return;
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
}

int CDR__getStatus(struct CdrStat *stat) { return 0; }
int LoadSBI(const char *fname, int sector_count) { return -1; }
void UnloadSBI(void) {}

/* ------------------------------------------------------------------ */

struct out_track {
	const char *mode;     /* cue track type */
	unsigned int sector_size;
	unsigned int gap;     /* pregap sectors written before INDEX 01 */
	int gap_readable;     /* pregap data is stored in the source image */
};

static struct out_track ot[MAXTRACKS];

static void msf_str(char *dst, unsigned int s)
{
	unsigned char msf[3];
	sec2msf(s, msf);
	sprintf(dst, "%02d:%02d:%02d", msf[0], msf[1], msf[2]);
}

static FILE *track_handle(int track)
{
	FILE *handle = cdHandle;
	if (multifile) {
		int file;
		for (file = track; file > 1; file--) {
			if (ti[file].handle != NULL) {
				handle = ti[file].handle;
				break;
			}
		}
	}
	return handle;
}

/* read a raw sector relative to the track's INDEX 01, may be negative
 * (pregap) if the image stores it */
static int read_rel(int track, int rel, unsigned char *buf)
{
	int ret;

	ret = cdimg_read_func(track_handle(track), ti[track].start_offset, buf, rel);
	if (ret != CD_FRAMESIZE_RAW)
		return -1;
	if (ti[track].type == CDRT_CDDA && cddaBigEndian) {
		unsigned char tmp;
		int i;
		for (i = 0; i < CD_FRAMESIZE_RAW; i += 2) {
			tmp = buf[i];
			buf[i] = buf[i + 1];
			buf[i + 1] = tmp;
		}
	}
	return 0;
}

/* is the pregap of a track actually stored in the image data? */
static int pregap_readable(int track, unsigned int gap)
{
	if (gap == 0)
		return 0;
#ifdef HAVE_CHD
	if (chd_img) {
		char meta[256], pgtype[32] = "";
		uint32_t t, f, p;
		char type[64], subtype[32];
		if (chd_get_metadata(chd_img->chd, CDROM_TRACK_METADATA2_TAG,
		      track - 1, meta, sizeof(meta), NULL, NULL, NULL) != CHDERR_NONE)
			return 0;
		if (sscanf(meta, "TRACK:%u TYPE:%63s SUBTYPE:%31s FRAMES:%u PREGAP:%u PGTYPE:%31s",
		      &t, type, subtype, &f, &p, pgtype) != 6)
			return 0;
		return pgtype[0] == 'V' && p >= gap;
	}
#endif
	if (cdimg_read_func == cdread_normal)
		return ti[track].start_offset >= gap * CD_FRAMESIZE_RAW;
	if (cdimg_read_func == cdread_sub_mixed)
		return ti[track].start_offset >= gap * (CD_FRAMESIZE_RAW + SUB_FRAMESIZE);
	/* pbp/cbin: gaps are part of the previous track's length already */
	return 0;
}

static int read_sector(int track, int rel, unsigned char *buf)
{
	unsigned char msf[3];

	if (cdimg_read_func == cdread_2048) {
		if (cdread_2048(cdHandle, 0, buf, rel + ti[1].start - 2 * 75) < 12*2 + 2048)
			return -1;
		memmove(buf, buf + 12*2, 2048);
		return 0;
	}
	if (rel < 0) {
		if (!ot[track].gap_readable)
			return -1;
		return read_rel(track, rel, buf);
	}
	sec2msf(ti[track].start + rel, msf);
	if (track == 1 && ti[1].type == CDRT_DATA)
		return ISOreadTrack(msf, buf);
	if (ti[track].type == CDRT_CDDA)
		return ISOreadCDDA(msf, buf);
	return read_rel(track, rel, buf);
}

static const char *track_mode(int track)
{
	unsigned char buf[CD_FRAMESIZE_RAW];

	if (cdimg_read_func == cdread_2048)
		return "MODE1/2048";
	if (ti[track].type == CDRT_CDDA)
		return "AUDIO";
	if (read_sector(track, 0, buf) == 0 && buf[15] == 1)
		return "MODE1/2352";
	return "MODE2/2352";
}

static FILE *open_out(const char *name)
{
	FILE *f = fopen(name, "rb");
	if (f != NULL) {
		fclose(f);
		fprintf(stderr, "%s already exists, not overwriting\n", name);
		return NULL;
	}
	f = fopen(name, "wb");
	if (f == NULL) {
		fprintf(stderr, "fopen %s: ", name);
		perror(NULL);
	}
	return f;
}

static int is_sep(char c)
{
#ifdef _WIN32
	if (c == '\\' || c == ':')
		return 1;
#endif
	return c == '/';
}

static const char *base_name(const char *path)
{
	const char *p = path + strlen(path);
	while (p > path && !is_sep(p[-1]))
		p--;
	return p;
}

static void usage(const char *argv0)
{
	fprintf(stderr, "usage:\n%s [options] <cd_img> [out_basename | out_dir]\n"
		"options:\n"
		"  -s    split: one .bin per track (redump style)\n"
		"  -d N  select disc N (1-based) of a multidisc .pbp\n"
		"  -v    verbose (show cdriso messages)\n", argv0);
	exit(1);
}

int main(int argc, char *argv[])
{
	unsigned char buf[CD_FRAMESIZE_RAW];
	char *out_base, *out_name, msf1[16], msf2[16];
	const char *in_name;
	FILE *fcue = NULL, *fbin = NULL;
	unsigned int file_pos = 0, total = 0, errors = 0;
	int split = 0, disc = 1;
	size_t len;
	int i, t, s;

	for (i = 1; i < argc && argv[i][0] == '-' && argv[i][1]; i++) {
		if (!strcmp(argv[i], "-s"))
			split = 1;
		else if (!strcmp(argv[i], "-v"))
			verbose = 1;
		else if (!strcmp(argv[i], "-d") && i + 1 < argc)
			disc = atoi(argv[++i]);
		else
			usage(argv[0]);
	}
	if (i >= argc || i + 2 < argc || disc < 1)
		usage(argv[0]);
	in_name = argv[i];

	// default: input name without the extension, in the input's dir
	out_base = strdup(in_name);
	if (out_base != NULL) {
		char *p = strrchr(out_base, '.');
		if (p != NULL && p > base_name(out_base))
			*p = 0;
	}
	if (out_base != NULL && i + 1 < argc) {
		const char *out_arg = argv[i + 1];
		struct stat st;
		if (stat(out_arg, &st) == 0 && S_ISDIR(st.st_mode)) {
			// a dir: keep the basename, write there
			const char *b = base_name(out_base);
			size_t l = strlen(out_arg);
			char *p = malloc(l + strlen(b) + 2);
			if (p != NULL)
				sprintf(p, "%s%s%s", out_arg,
					l && !is_sep(out_arg[l - 1]) ? "/" : "", b);
			free(out_base);
			out_base = p;
		}
		else if (*out_arg == 0 || is_sep(out_arg[strlen(out_arg) - 1])) {
			fprintf(stderr, "%s: not a directory\n", out_arg);
			return 1;
		}
		else {
			free(out_base);
			out_base = strdup(out_arg);
		}
	}
	len = out_base ? strlen(out_base) + 32 : 0;
	out_name = malloc(len + 1);
	if (out_base == NULL || out_name == NULL) {
		fprintf(stderr, "OOM\n");
		return 1;
	}

	cdrIsoMultidiskSelect = disc - 1;
	if (ISOinit() != 0 || ISOopen(in_name) != 0 || numtracks < 1) {
		fprintf(stderr, "failed to open %s\n", in_name);
		return 1;
	}
	if ((unsigned int)disc > cdrIsoMultidiskCount
	    || cdrIsoMultidiskSelect != (unsigned int)disc - 1) {
		fprintf(stderr, "no disc %d in %s\n", disc, in_name);
		return 1;
	}
	if (cdrIsoMultidiskCount > 1)
		printf("disc %u/%u\n", cdrIsoMultidiskSelect + 1, cdrIsoMultidiskCount);
	if (cdimg_read_func == cdread_2048 && numtracks != 1) {
		fprintf(stderr, "multitrack 2048 byte/sector images not supported\n");
		return 1;
	}

	// figure out the layout
	for (t = 1; t <= numtracks; t++) {
		unsigned int prev_end = t == 1 ? 2 * 75
			: ti[t - 1].start + ti[t - 1].length;
		if (ti[t].start < prev_end) {
			fprintf(stderr, "track %d overlaps the previous one "
				"(start %u, previous end %u)\n", t, ti[t].start, prev_end);
			return 1;
		}
		ot[t].gap = ti[t].start - prev_end;
		ot[t].gap_readable = pregap_readable(t, ot[t].gap);
		ot[t].sector_size = cdimg_read_func == cdread_2048 ? 2048 : CD_FRAMESIZE_RAW;
		ot[t].mode = track_mode(t);
	}
	// some images (pbp) claim a lead-out past the end of the stored data
	t = numtracks;
	while (ti[t].length > 0 && read_sector(t, ti[t].length - 1, buf) != 0)
		ti[t].length--;

	snprintf(out_name, len, "%s.cue", out_base);
	fcue = open_out(out_name);
	if (fcue == NULL)
		return 1;

	for (t = 1; t <= numtracks; t++) {
		unsigned int count = ot[t].gap + ti[t].length;

		if (split || t == 1) {
			if (fbin != NULL)
				fclose(fbin);
			if (split)
				snprintf(out_name, len, numtracks < 10 ? "%s (Track %d).bin"
					: "%s (Track %02d).bin", out_base, t);
			else
				snprintf(out_name, len, "%s.bin", out_base);
			fbin = open_out(out_name);
			if (fbin == NULL)
				return 1;
			fprintf(fcue, "FILE \"%s\" BINARY\r\n", base_name(out_name));
			file_pos = 0;
		}
		fprintf(fcue, "  TRACK %02d %s\r\n", t, ot[t].mode);
		msf_str(msf1, file_pos);
		msf_str(msf2, file_pos + ot[t].gap);
		if (ot[t].gap)
			fprintf(fcue, "    INDEX 00 %s\r\n", msf1);
		fprintf(fcue, "    INDEX 01 %s\r\n", msf2);

		printf("track %2d %-10s gap %3u%s length %6u\n", t, ot[t].mode,
			ot[t].gap, ot[t].gap ? (ot[t].gap_readable ? "      " : " (0s) ")
			: "      ", ti[t].length);

		for (s = -(int)ot[t].gap; s < (int)ti[t].length; s++) {
			if (read_sector(t, s, buf) != 0) {
				if (s >= 0 && errors++ < 10)
					fprintf(stderr, "track %d: read error at sector %d\n", t, s);
				memset(buf, 0, sizeof(buf));
			}
			if (fwrite(buf, 1, ot[t].sector_size, fbin) != ot[t].sector_size) {
				fprintf(stderr, "write to %s failed: ", out_name);
				perror(NULL);
				return 1;
			}
		}
		file_pos += count;
		total += count;
	}

	if (fclose(fbin) != 0 || fclose(fcue) != 0) {
		perror("fclose");
		return 1;
	}
	ISOclose();

	msf_str(msf1, total);
	printf("wrote %u sectors (%s)", total, msf1);
	if (errors)
		printf(", %u read errors (zero-filled)", errors);
	printf("\n");
	return errors ? 1 : 0;
}
