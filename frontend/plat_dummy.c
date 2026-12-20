/*
 * (C) notaz, 2010
 *
 * This work is licensed under the terms of the GNU GPLv2 or later.
 * See the COPYING file in the top-level directory.
 */

// generic platform without any video/input, like -novid

#include <stdio.h>

#include "libpicofe/input.h"
#include "libpicofe/menu.h"
#include "plugin_lib.h"
#include "main.h"
#include "plat.h"

static void dummy_clear(void)
{
}

static void dummy_blit(int doffs, const void *src, int w, int h,
	int sstride, int bgr24)
{
}

static void dummy_hud_print(int x, int y, const char *str, int bpp)
{
}

void plat_video_menu_enter(int is_rom_loaded)
{
}

void plat_video_menu_begin(void)
{
}

void plat_video_menu_end(void)
{
}

void plat_video_menu_leave(void)
{
}

void plat_gvideo_open(int is_pal)
{
}

void *plat_gvideo_set_mode(int *w, int *h, int *bpp)
{
	return NULL;
}

void *plat_gvideo_flip(void)
{
	return NULL;
}

void plat_gvideo_close(void)
{
}

void plat_init(void)
{
	fprintf(stderr, "Warning: dummy frontend - no input, video or audio\n");
	g_novideo = 1;
	g_menuscreen_w = 640;
	g_menuscreen_h = 480;
	g_menuscreen_pp = g_menuscreen_w;
	pl_plat_clear = dummy_clear;
	pl_plat_blit = dummy_blit;
	pl_plat_hud_print = dummy_hud_print;
	in_probe();
	pl_rearmed_cbs.only_16bpp = 1;
}

void plat_finish(void)
{
}

void *plat_prepare_screenshot(int *w, int *h, int *bpp)
{
	return NULL;
}

void plat_trigger_vibrate(int pad, int low, int high)
{
}

void plat_minimize(void)
{
}
