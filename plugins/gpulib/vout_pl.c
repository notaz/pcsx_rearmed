/*
 * video output handling using plugin_lib
 * (C) Gražvydas "notaz" Ignotas, 2011
 *
 * This work is licensed under the terms of any of these licenses
 * (at your option):
 *  - GNU GPL, version 2 or later.
 *  - GNU LGPL, version 2.1 or later.
 * See the COPYING file in the top-level directory.
 */

#include <string.h>
#include "gpu.h"
#include "../../frontend/plugin_lib.h"

static const struct rearmed_cbs *cbs;

int vout_init(void)
{
  return 0;
}

int vout_finish(void)
{
  return 0;
}

static void check_mode_change(struct psx_gpu *gpu, int force)
{
  int w = gpu->screen.hres;
  int h = gpu->screen.vres;
  int w_out, h_out, bpp = 16;

  if (gpu->state.screen_centering_type == C_BORDERLESS)
    h = gpu->screen.h;
  w_out = w, h_out = h;
#ifdef RAW_FB_DISPLAY
  w = w_out = (gpu->status & PSX_GPU_STATUS_RGB24) ? 2048/3 : 1024;
  h = h_out = 512;
#endif
  if (gpu->get_enhancement_bufer != NULL && gpu->state.enhancement_enable) {
    // the enhancement buffers are 1024x1024
    int sx = gpu_enhancement_shift_x(gpu);
    int sy = gpu_enhancement_shift_y(gpu);
    gpu->state.enhancement_active =
      (!sx || w <= 512) && !(gpu->status & PSX_GPU_STATUS_RGB24) &&
      (!sy || (h <= 256 &&
       gpu->screen.src_y < (512 - 256/2) && gpu->state.src_y_old < (512 - 256/2)));
    gpu->state.src_y_old = gpu->screen.src_y;
    if (gpu->state.enhancement_active) {
      w_out <<= sx;
      h_out <<= sy;
    }
  }
  if (gpu->status & PSX_GPU_STATUS_RGB24) {
    // some asm relies on this alignment
    w_out = (w_out + 7) & ~7;
    bpp = 24;
  }

  // width|rgb24 change?
  if (force || (gpu->status ^ gpu->state.status_vo_old) & ((7<<16)|(1<<21))
      || w_out != gpu->state.w_out_old || h_out != gpu->state.h_out_old)
  {
    gpu->state.status_vo_old = gpu->status;
    gpu->state.w_out_old = w_out;
    gpu->state.h_out_old = h_out;

    if (w_out != 0 && h_out != 0)
      cbs->pl_vout_set_mode(w_out, h_out, w, h, bpp);
  }
}

int vout_update(struct psx_gpu *gpu, int src_x, int src_y)
{
  int bpp = (gpu->status & PSX_GPU_STATUS_RGB24) ? 24 : 16;
  uint8_t *vram = (uint8_t *)gpu->vram;
  int x = gpu->screen.x;
  int y = gpu->screen.y;
  int w = gpu->screen.w;
  int h = gpu->screen.h;
  int vram_h = 512;
  int src_x2 = 0;
  int offset;

#ifdef RAW_FB_DISPLAY
  w = (gpu->status & PSX_GPU_STATUS_RGB24) ? 2048/3 : 1024;
  h = 512, x = src_x = y = src_y = 0;
#endif
  if (x < 0) { w += x; src_x2 = -x; x = 0; }
  if (y < 0) { h += y; src_y -=  y; y = 0; }

  if (w <= 0 || h <= 0)
    return 0;

  check_mode_change(gpu, 0);
  if (gpu->state.enhancement_active) {
    if (!gpu->state.enhancement_was_active)
      return 0; // buffer not ready yet
    vram = gpu->get_enhancement_bufer(&src_x, &src_y, &w, &h, &vram_h);
    if (vram == NULL)
      return 0;
    x <<= gpu_enhancement_shift_x(gpu);
    y <<= gpu_enhancement_shift_y(gpu);
    src_x2 <<= gpu_enhancement_shift_x(gpu);
  }

  // gpu_unai skips drawing odd lines
  if (h > 256 && gpu->state.downscale_enable && (src_y & 1))
    src_y++;

  offset = (src_y * 1024 + src_x) * 2;
  offset += src_x2 * bpp / 8;

  cbs->pl_vout_flip(vram, offset, !!(gpu->status & PSX_GPU_STATUS_RGB24),
      x, y, w, h, gpu->state.dims_changed);
  gpu->state.dims_changed = 0;
  return 1;
}

void vout_blank(struct psx_gpu *gpu)
{
  int w = gpu->screen.hres;
  int h = gpu->screen.vres;

  check_mode_change(gpu, 0);
  if (gpu->state.enhancement_active) {
    w <<= gpu_enhancement_shift_x(gpu);
    h <<= gpu_enhancement_shift_y(gpu);
  }
  cbs->pl_vout_flip(NULL, 0, !!(gpu->status & PSX_GPU_STATUS_RGB24), 0, 0, w, h, 0);
}

long GPUopen(unsigned long *disp, char *cap, char *cfg)
{
  gpu.frameskip.active = 0;
  gpu.frameskip.frame_ready = 1;

  cbs->pl_vout_open();
  check_mode_change(&gpu, 1);
  vout_update(&gpu, gpu.screen.src_x, gpu.screen.src_y);
  return 0;
}

long GPUclose(void)
{
  cbs->pl_vout_close();
  return 0;
}

void vout_set_config(const struct rearmed_cbs *cbs_)
{
  cbs = cbs_;
}

// vim:shiftwidth=2:expandtab
