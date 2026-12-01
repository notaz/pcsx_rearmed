#if !defined(NEON_BUILD) || defined(SIMD_BUILD)

#ifndef zip_4x32b

#define vector_cast(vec_to, source) source

#define zip_4x32b(dest, source_a, source_b) {                                  \
  u32 _i; for(_i = 0; _i < 4; _i++) {                                          \
    (dest).e[_i * 2 + 0] = (source_a).e[_i];                                   \
    (dest).e[_i * 2 + 1] = (source_b).e[_i];                                   \
  }                                                                            \
}

#endif

void setup_sprite_16bpp_4x(psx_gpu_struct *psx_gpu, s32 x, s32 y, s32 u,
 s32 v, s32 width, s32 height, u32 color)
{
  u32 left_offset = u & 0x7;
  u32 width_rounded = width + left_offset + 7;

  u16 *fb_ptr = psx_gpu->vram_out_ptr + (y * 1024) + (s32)(x - left_offset * 2);
  u32 right_width = width_rounded & 0x7;
  u32 block_width = width_rounded / 8;
  u32 fb_ptr_pitch = (2048 + 16) - (block_width * 16);

  u32 left_mask_bits = ~(0xFFFF << (left_offset * 2));
  u32 right_mask_bits = 0xFFFC << (right_width * 2);

  u32 texture_offset_base = u + (v * 1024);
  u32 texture_mask =
   psx_gpu->texture_mask_width | (psx_gpu->texture_mask_height * 1024);

  u32 blocks_remaining;
  u32 num_blocks = psx_gpu->num_blocks;
  block_struct *block = psx_gpu->blocks + num_blocks;

  u16 *texture_page_ptr = psx_gpu->texture_page_ptr;
  u16 *texture_block_ptr;

  texture_offset_base &= ~0x7;

  sprites_16bpp++;

  if(block_width == 1)
  {
    u32 mask_bits = left_mask_bits | right_mask_bits;
    u32 mask_bits_a = mask_bits & 0xFF;
    u32 mask_bits_b = mask_bits >> 8;
    
    vec_8x16u texels;
    vec_8x16u texels_wide;

    while(height)
    {
      num_blocks += 4;
      sprite_blocks += 4;

      if(num_blocks > MAX_BLOCKS)
      {
        flush_render_block_buffer(psx_gpu);
        num_blocks = 4;
        block = psx_gpu->blocks;
      }
      
      texture_block_ptr =
       texture_page_ptr + (texture_offset_base & texture_mask);

      //load_128b(texels, texture_block_ptr);
      texels = *(vec_8x16u *)texture_block_ptr;
      
      zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.low, texels.low);
      block->texels = texels_wide;
      block->draw_mask_bits = mask_bits_a;
      block->fb_ptr = fb_ptr;          
      block++;
      
      block->texels = texels_wide;
      block->draw_mask_bits = mask_bits_a;
      block->fb_ptr = fb_ptr + 1024;          
      block++;
      
      zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.high, texels.high);
      block->texels = texels_wide;
      block->draw_mask_bits = mask_bits_b;
      block->fb_ptr = fb_ptr + 8;
      block++;
      
      block->texels = texels_wide;
      block->draw_mask_bits = mask_bits_b;
      block->fb_ptr = fb_ptr + 8 + 1024;          
      block++;      

      texture_offset_base += 1024;
      fb_ptr += 2048;

      height--;
      psx_gpu->num_blocks = num_blocks;
    }
  }
  else
  {
    u32 texture_offset;
    
    u32 left_mask_bits_a = left_mask_bits & 0xFF;
    u32 left_mask_bits_b = left_mask_bits >> 8;
    u32 right_mask_bits_a = right_mask_bits & 0xFF;
    u32 right_mask_bits_b = right_mask_bits >> 8;
    
    vec_8x16u texels;
    vec_8x16u texels_wide;    

    while(height)
    {
      blocks_remaining = block_width - 2;
      num_blocks += block_width * 4;
      sprite_blocks += block_width * 4;

      if(num_blocks > MAX_BLOCKS)
      {
        flush_render_block_buffer(psx_gpu);
        num_blocks = block_width * 4;
        block = psx_gpu->blocks;
      }

      texture_offset = texture_offset_base;
      texture_offset_base += 1024;

      texture_block_ptr = texture_page_ptr + (texture_offset & texture_mask);
      
      //load_128b(texels, texture_block_ptr);
      texels = *(vec_8x16u *)texture_block_ptr;

      zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.low, texels.low);
      block->texels = texels_wide;
      block->draw_mask_bits = left_mask_bits_a;
      block->fb_ptr = fb_ptr;
      block++;
      
      block->texels = texels_wide;
      block->draw_mask_bits = left_mask_bits_a;
      block->fb_ptr = fb_ptr + 1024;
      block++;      

      zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.high, texels.high);
      block->texels = texels_wide;
      block->draw_mask_bits = left_mask_bits_b;
      block->fb_ptr = fb_ptr + 8;
      block++;  
      
      block->texels = texels_wide;
      block->draw_mask_bits = left_mask_bits_b;
      block->fb_ptr = fb_ptr + 8 + 1024;
      block++;  
      
      texture_offset += 8;
      fb_ptr += 16;

      while(blocks_remaining)
      {
        texture_block_ptr = texture_page_ptr + (texture_offset & texture_mask);
        //load_128b(texels, texture_block_ptr);
        texels = *(vec_8x16u *)texture_block_ptr;

        zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.low, texels.low);
        block->texels = texels_wide;
        block->draw_mask_bits = 0;
        block->fb_ptr = fb_ptr;
        block++;
        
        block->texels = texels_wide;
        block->draw_mask_bits = 0;
        block->fb_ptr = fb_ptr + 1024;
        block++;      

        zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.high, texels.high);
        block->texels = texels_wide;
        block->draw_mask_bits = 0;
        block->fb_ptr = fb_ptr + 8;
        block++;
        
        block->texels = texels_wide;
        block->draw_mask_bits = 0;
        block->fb_ptr = fb_ptr + 8 + 1024;
        block++;
        
        texture_offset += 8;
        fb_ptr += 16;

        blocks_remaining--;
      }

      texture_block_ptr = texture_page_ptr + (texture_offset & texture_mask);
      //load_128b(texels, texture_block_ptr);
      texels = *(vec_8x16u *)texture_block_ptr;
      
      zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.low, texels.low);
      block->texels = texels_wide;
      block->draw_mask_bits = right_mask_bits_a;
      block->fb_ptr = fb_ptr;
      block++;
      
      block->texels = texels_wide;
      block->draw_mask_bits = right_mask_bits_a;
      block->fb_ptr = fb_ptr + 1024;
      block++;      

      zip_4x32b(vector_cast(vec_4x32u, texels_wide), texels.high, texels.high);
      block->texels = texels_wide;
      block->draw_mask_bits = right_mask_bits_b;
      block->fb_ptr = fb_ptr + 8;
      block++;

      block->texels = texels_wide;
      block->draw_mask_bits = right_mask_bits_b;
      block->fb_ptr = fb_ptr + 8 + 1024;      
      block++;

      fb_ptr += fb_ptr_pitch;

      height--;
      psx_gpu->num_blocks = num_blocks;
    }
  }
}

#endif

static void setup_sprite_untextured_4x(psx_gpu_struct *psx_gpu, s32 x, s32 y,
 s32 u, s32 v, s32 width, s32 height, u32 color)
{
  width *= 2;
  height *= 2;
  if (width > 1024)
    width = 1024;
  setup_sprite_untextured(psx_gpu, x, y, u, v, width, height, color);
}

// same as setup_sprite_16bpp_split(), but each 8 texels take 4 blocks here
#define SPRITE_16BPP_4X_MAX_WIDTH (8 * (MAX_BLOCKS_PER_ROW / 4 - 2))

static void setup_sprite_16bpp_4x_split(psx_gpu_struct *psx_gpu, s32 x, s32 y,
 s32 u, s32 v, s32 width, s32 height, u32 color)
{
  const s32 w = SPRITE_16BPP_4X_MAX_WIDTH;
  while (width > w)
  {
    setup_sprite_16bpp_4x(psx_gpu, x, y, u, v, w, height, color);
    x += w * 2;
    u = (u + w) & 0xff;
    width -= w;
  }
  setup_sprite_16bpp_4x(psx_gpu, x, y, u, v, width, height, color);
}

// Textured sprites for enhancement modes that scale only one axis, which the
// 4x setup functions can't handle. Reads texels directly from vram (same as
// the texture caches would have) and produces final 16bpp texels for the
// 16bpp sprite handlers. x, y are output coordinates, u, v, width, height are
// in source texels.
static void setup_sprite_textured_scaled(psx_gpu_struct *psx_gpu, s32 x, s32 y,
 u32 u, u32 v, s32 width, s32 height)
{
  u32 sx = psx_gpu->enhancement_shift_x;
  u32 sy = psx_gpu->enhancement_shift_y;
  u32 texture_mode = (psx_gpu->render_state_base >> 8) & 0x3;
  u32 page = psx_gpu->current_texture_page;
  u32 page_x = (page & 0xF) * 64;
  const u16 *page_ptr = psx_gpu->vram_ptr + (page >> 4) * 256 * 1024;
  const u16 *clut = psx_gpu->clut_ptr;
  u32 mask_w = psx_gpu->texture_mask_width;
  u32 mask_h = psx_gpu->texture_mask_height;
  u32 win_x = psx_gpu->texture_window_x;
  u32 win_y = psx_gpu->texture_window_y;
  s32 out_w = width << sx, out_h = height << sy;
  s32 block_x0 = x & ~7, block_x1 = (x + out_w + 7) & ~7;
  u32 num_blocks = psx_gpu->num_blocks;
  block_struct *block = psx_gpu->blocks + num_blocks;
  u16 texels[1024 + 8];
  s32 oy, i, bx;

  for(oy = 0; oy < out_h; oy++)
  {
    // texels of the source row, only refetched when it changes
    if((oy & ((1 << sy) - 1)) == 0)
    {
      const u16 *row = page_ptr +
       (win_y + ((v + (oy >> sy)) & mask_h)) * 1024;
      for(i = 0; i < width; i++)
      {
        u32 tu = win_x + ((u + i) & mask_w);
        u32 t;
        switch(texture_mode)
        {
          case TEXTURE_MODE_4BPP:
            t = row[page_x + (tu >> 2)];
            t = clut[(t >> ((tu & 3) * 4)) & 0xF];
            break;
          case TEXTURE_MODE_8BPP:
            t = row[(page_x + (tu >> 1)) & 1023];
            t = clut[(t >> ((tu & 1) * 8)) & 0xFF];
            break;
          default:
            t = row[page_x + tu];
            break;
        }
        texels[i] = t;
      }
    }

    for(bx = block_x0; bx < block_x1; bx += 8)
    {
      u32 draw_mask_bits = 0;

      if(num_blocks >= MAX_BLOCKS)
      {
        psx_gpu->num_blocks = num_blocks;
        flush_render_block_buffer(psx_gpu);
        num_blocks = 0;
        block = psx_gpu->blocks;
      }

      for(i = 0; i < 8; i++)
      {
        s32 px = bx + i - x;
        if((u32)px < (u32)out_w)
          block->texels.e[i] = texels[px >> sx];
        else
        {
          block->texels.e[i] = 0;
          draw_mask_bits |= 1 << i;
        }
      }
      block->draw_mask_bits = draw_mask_bits;
      block->fb_ptr = psx_gpu->vram_out_ptr + (y + oy) * 1024 + bx;
      block++;
      num_blocks++;
    }
  }
  psx_gpu->num_blocks = num_blocks;
}

// textured sprites for the height-only enhancement mode: 1x setup for every
// output row, each source row twice
static void setup_sprite_textured_1x2(psx_gpu_struct *psx_gpu,
 setup_sprite_function_type *setup, s32 x, s32 y, u32 u, u32 v, s32 width,
 s32 height, u32 color)
{
  s32 r;
  for(r = 0; r < height; r++)
  {
    u32 vr = (v + r) & 0xFF;
    setup(psx_gpu, x, y + r * 2, u, vr, width, 1, color);
    setup(psx_gpu, x, y + r * 2 + 1, u, vr, width, 1, color);
  }
}

#define setup_sprite_blocks_switch_textured_4x(texture_mode)                   \
  setup_sprite_sel_##texture_mode##_4x                                         \

#define setup_sprite_sel_4bpp_4x  setup_sprite_4bpp_4x
#define setup_sprite_sel_8bpp_4x  setup_sprite_8bpp_4x
#define setup_sprite_sel_16bpp_4x setup_sprite_16bpp_4x_split

#define setup_sprite_blocks_switch_untextured_4x(texture_mode)                 \
  setup_sprite_untextured_4x                                                   \

#define setup_sprite_blocks_switch_4x(texturing, texture_mode)                 \
  setup_sprite_blocks_switch_##texturing##_4x(texture_mode)                    \

  
#define render_sprite_blocks_switch_block_modulation_4x(texture_mode,          \
 blend_mode, mask_evaluate, shading, dithering, texturing, blending,           \
 modulation)                                                                   \
{                                                                              \
  setup_sprite_blocks_switch_4x(texturing, texture_mode),                      \
  texture_sprite_blocks_switch_##texturing(texture_mode),                      \
  shade_blocks_switch(unshaded, texturing, modulation, undithered, blending,   \
   mask_evaluate),                                                             \
  blend_blocks_switch(texturing, blending, blend_mode, mask_evaluate)          \
}                                                                              \

#define render_sprite_blocks_switch_block_blending_4x(texture_mode,            \
 blend_mode, mask_evaluate, shading, dithering, texturing, blending)           \
  render_sprite_blocks_switch_block_modulation_4x(texture_mode, blend_mode,    \
   mask_evaluate, shading, dithering, texturing, blending, modulated),         \
  render_sprite_blocks_switch_block_modulation_4x(texture_mode, blend_mode,    \
   mask_evaluate, shading, dithering, texturing, blending, unmodulated)        \

#define render_sprite_blocks_switch_block_texturing_4x(texture_mode,           \
 blend_mode, mask_evaluate, shading, dithering, texturing)                     \
  render_sprite_blocks_switch_block_blending_4x(texture_mode, blend_mode,      \
   mask_evaluate, shading, dithering, texturing, unblended),                   \
  render_sprite_blocks_switch_block_blending_4x(texture_mode, blend_mode,      \
   mask_evaluate, shading, dithering, texturing, blended)                      \

#define render_sprite_blocks_switch_block_dithering_4x(texture_mode,           \
 blend_mode, mask_evaluate, shading, dithering)                                \
  render_sprite_blocks_switch_block_texturing_4x(texture_mode, blend_mode,     \
   mask_evaluate, shading, dithering, untextured),                             \
  render_sprite_blocks_switch_block_texturing_4x(texture_mode, blend_mode,     \
   mask_evaluate, shading, dithering, textured)                                \

#define render_sprite_blocks_switch_block_shading_4x(texture_mode, blend_mode, \
 mask_evaluate, shading)                                                       \
  render_sprite_blocks_switch_block_dithering_4x(texture_mode, blend_mode,     \
   mask_evaluate, shading, undithered),                                        \
  render_sprite_blocks_switch_block_dithering_4x(texture_mode, blend_mode,     \
   mask_evaluate, shading, dithered)                                           \

#define render_sprite_blocks_switch_block_mask_evaluate_4x(texture_mode,       \
 blend_mode, mask_evaluate)                                                    \
  render_sprite_blocks_switch_block_shading_4x(texture_mode, blend_mode,       \
   mask_evaluate, unshaded),                                                   \
  render_sprite_blocks_switch_block_shading_4x(texture_mode, blend_mode,       \
   mask_evaluate, shaded)                                                      \

#define render_sprite_blocks_switch_block_blend_mode_4x(texture_mode,          \
 blend_mode)                                                                   \
  render_sprite_blocks_switch_block_mask_evaluate_4x(texture_mode, blend_mode, \
   off),                                                                       \
  render_sprite_blocks_switch_block_mask_evaluate_4x(texture_mode, blend_mode, \
   on)                                                                         \

#define render_sprite_blocks_switch_block_texture_mode_4x(texture_mode)        \
  render_sprite_blocks_switch_block_blend_mode_4x(texture_mode, average),      \
  render_sprite_blocks_switch_block_blend_mode_4x(texture_mode, add),          \
  render_sprite_blocks_switch_block_blend_mode_4x(texture_mode, subtract),     \
  render_sprite_blocks_switch_block_blend_mode_4x(texture_mode, add_fourth)    \

#define render_sprite_blocks_switch_block_4x()                                 \
  render_sprite_blocks_switch_block_texture_mode_4x(4bpp),                     \
  render_sprite_blocks_switch_block_texture_mode_4x(8bpp),                     \
  render_sprite_blocks_switch_block_texture_mode_4x(16bpp),                    \
  render_sprite_blocks_switch_block_texture_mode_4x(16bpp)                     \


render_block_handler_struct render_sprite_block_handlers_4x[] =
{
  render_sprite_blocks_switch_block_4x()
};

void render_sprite_4x(psx_gpu_struct *psx_gpu, s32 x, s32 y, u32 u, u32 v,
 s32 width, s32 height, u32 flags, u32 color)
{
  s32 x_right = x + width - 1;
  s32 y_bottom = y + height - 1;
  s16 end_x;

#ifdef PROFILE
  sprites++;
#endif

  if(x < psx_gpu->viewport_start_x)
  {
    u32 clip = psx_gpu->viewport_start_x - x;
    x += clip;
    u += clip;
    width -= clip;
  }

  if(y < psx_gpu->viewport_start_y)
  {
    s32 clip = psx_gpu->viewport_start_y - y;
    y += clip;
    v += clip;
    height -= clip;
  }

  end_x = psx_gpu->viewport_end_x;
  if (psx_gpu->enhancement_shift_x &&
      end_x - psx_gpu->viewport_start_x + 1 > 512)
    end_x = psx_gpu->viewport_start_x + 511;

  if(x_right > end_x)
    width -= x_right - end_x;

  if(y_bottom > psx_gpu->viewport_end_y)
    height -= y_bottom - psx_gpu->viewport_end_y;

  if((width <= 0) || (height <= 0))
    return;

  if (!psx_gpu->enhancement_current_buf_ptr)
    return;
  psx_gpu->vram_out_ptr = psx_gpu->enhancement_current_buf_ptr;

  x <<= psx_gpu->enhancement_shift_x;
  y <<= psx_gpu->enhancement_shift_y;

#ifdef PROFILE
  span_pixels += width * height;
  spans += height;
#endif

  u32 render_state = flags &
   (RENDER_FLAGS_MODULATE_TEXELS | RENDER_FLAGS_BLEND |
   RENDER_FLAGS_TEXTURE_MAP);
  render_state |=
   (psx_gpu->render_state_base & ~RENDER_STATE_DITHER);

  if((psx_gpu->render_state != render_state) ||
   (psx_gpu->primitive_type != PRIMITIVE_TYPE_SPRITE))
  {
    psx_gpu->render_state = render_state;
    flush_render_block_buffer(psx_gpu);
#ifdef PROFILE
    state_changes++;
#endif
  }

  psx_gpu->primitive_type = PRIMITIVE_TYPE_SPRITE;

  color &= 0xFFFFFF;

  if(psx_gpu->triangle_color != color)
  {
    flush_render_block_buffer(psx_gpu);
    psx_gpu->triangle_color = color;
  }

  if(color == 0x808080)
    render_state |= RENDER_FLAGS_MODULATE_TEXELS;

  render_block_handler_struct *render_block_handler =
   &(render_sprite_block_handlers_4x[render_state]);
  psx_gpu->render_block_handler = render_block_handler;

  if (psx_gpu->enhancement_shift_x && psx_gpu->enhancement_shift_y)
  {
    ((setup_sprite_function_type *)render_block_handler->setup_blocks)
     (psx_gpu, x, y, u, v, width, height, color);
  }
  else if (!(render_state & RENDER_FLAGS_TEXTURE_MAP))
  {
    setup_sprite_untextured(psx_gpu, x, y, u, v,
     width << psx_gpu->enhancement_shift_x,
     height << psx_gpu->enhancement_shift_y, color);
  }
  else if (psx_gpu->enhancement_shift_y)
  {
    setup_sprite_textured_1x2(psx_gpu, (setup_sprite_function_type *)
     render_sprite_block_handlers[render_state].setup_blocks,
     x, y, u, v, width, height, color);
  }
  else
  {
    // the 4bpp and 16bpp handlers are the same, 8bpp needs a switch to
    // 16bpp (no clut lookup) and can't share a flush with other blocks
    u32 is_8bpp = ((render_state >> 8) & 0x3) == TEXTURE_MODE_8BPP;
    if (is_8bpp)
    {
      flush_render_block_buffer(psx_gpu);
      psx_gpu->render_block_handler = &(render_sprite_block_handlers_4x[
       (render_state & ~0x300) | (TEXTURE_MODE_16BPP << 8)]);
    }
    setup_sprite_textured_scaled(psx_gpu, x, y, u, v, width, height);
    if (is_8bpp)
    {
      flush_render_block_buffer(psx_gpu);
      psx_gpu->render_block_handler = render_block_handler;
    }
  }
}

