#ifdef USE_MINIZ
#include "miniz.h"
#if !defined(HAVE_LIBRETRO) && !defined(gzopen)
// miniz has no gz* functions, use uncompressed files instead
// (zlib's gzopen() can read those too)
#include <stdio.h>
typedef FILE *gzFile;
#define gzopen(name, mode)	fopen(name, mode)
#define gzread(f, buf, len)	(int)fread(buf, 1, len, f)
#define gzwrite(f, buf, len)	(int)fwrite(buf, 1, len, f)
#define gzseek(f, offs, whence)	(fseek(f, offs, whence) == 0 ? ftell(f) : -1L)
#define gzclose(f)		fclose(f)
#endif
#else
#include <zlib.h>
#endif
