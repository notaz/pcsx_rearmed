#include <stdio.h>
#include <stddef.h>

#include "common.h"

#define WRITE_OFFSET(f, member) \
	fprintf(f, "#define %-50s0x%zx\n", \
		"psx_gpu_" #member "_offset", \
		offsetof(psx_gpu_struct, member));

#define WRITE_BLOCK_OFFSET(f, member) \
	fprintf(f, "#define %-50s0x%zx\n", \
		"block_" #member "_offset", \
		offsetof(block_struct, member));

int main()
{
	const char *fname, *guard;
	FILE *f;

	if (sizeof(f) == 4) {
		fname = "psx_gpu_offsets.h";
		guard = "__P_PSX_GPU_OFFSETS_H__";
	}
	else if (sizeof(f) == 8) {
		fname = "psx_gpu_offsets_arm64.h";
		guard = "__P_PSX_GPU_OFFSETS_ARM64_H__";
	}
	else {
		fprintf(stderr, "bad pointer size\n");
		return 1;
	}

	f = fopen(fname, "w");
	if (f == NULL) {
		perror("fopen");
		return 1;
	}
	fprintf(f, "#ifndef %s\n", guard);
	fprintf(f, "#define %s\n\n", guard);

	//WRITE_OFFSET(f, test_mask);
	WRITE_OFFSET(f, uvrg);
	WRITE_OFFSET(f, uvrg_dx);
	WRITE_OFFSET(f, uvrg_dy);
	WRITE_OFFSET(f, u_block_span);
	WRITE_OFFSET(f, v_block_span);
	WRITE_OFFSET(f, r_block_span);
	WRITE_OFFSET(f, g_block_span);
	WRITE_OFFSET(f, b_block_span);
	WRITE_OFFSET(f, b);
	WRITE_OFFSET(f, b_dy);
	WRITE_OFFSET(f, triangle_area);
	//WRITE_OFFSET(f, texture_window_settings);
	WRITE_OFFSET(f, current_texture_mask);
	//WRITE_OFFSET(f, viewport_mask);
	WRITE_OFFSET(f, dirty_textures_4bpp_mask);
	WRITE_OFFSET(f, dirty_textures_8bpp_mask);
	WRITE_OFFSET(f, dirty_textures_8bpp_alternate_mask);
	WRITE_OFFSET(f, triangle_color);
	WRITE_OFFSET(f, dither_table);
	//WRITE_OFFSET(f, render_block_handler);
	WRITE_OFFSET(f, texture_page_ptr);
	WRITE_OFFSET(f, texture_page_base);
	WRITE_OFFSET(f, clut_ptr);
	WRITE_OFFSET(f, vram_ptr);
	WRITE_OFFSET(f, vram_out_ptr);
	WRITE_OFFSET(f, uvrgb_phase);
	//WRITE_OFFSET(f, render_state_base);
	//WRITE_OFFSET(f, render_state);
	WRITE_OFFSET(f, num_spans);
	WRITE_OFFSET(f, num_blocks);
	WRITE_OFFSET(f, viewport_start_x);
	WRITE_OFFSET(f, viewport_start_y);
	WRITE_OFFSET(f, viewport_end_x);
	WRITE_OFFSET(f, viewport_end_y);
	WRITE_OFFSET(f, mask_msb);
	WRITE_OFFSET(f, triangle_winding);
	//WRITE_OFFSET(f, display_area_draw_enable);
	WRITE_OFFSET(f, current_texture_page);
	//WRITE_OFFSET(f, last_8bpp_texture_page);
	WRITE_OFFSET(f, texture_mask_width);
	WRITE_OFFSET(f, texture_mask_height);
	//WRITE_OFFSET(f, texture_window_x);
	//WRITE_OFFSET(f, texture_window_y);
	//WRITE_OFFSET(f, primitive_type);
	//WRITE_OFFSET(f, render_mode);
	//WRITE_OFFSET(f, offset_x);
	//WRITE_OFFSET(f, offset_y);
	//WRITE_OFFSET(f, clut_settings);
	//WRITE_OFFSET(f, texture_settings);
	WRITE_OFFSET(f, reciprocal_table_ptr);
	WRITE_OFFSET(f, enhancement_shift_x);
	WRITE_OFFSET(f, enhancement_shift_y);
	WRITE_OFFSET(f, saved_tmp);
	//WRITE_OFFSET(f, saved_q4_q7);
	WRITE_OFFSET(f, blocks);
	WRITE_OFFSET(f, span_uvrg_offset);
	WRITE_OFFSET(f, span_edge_data);
	WRITE_OFFSET(f, span_b_offset);
	//WRITE_OFFSET(f, texture_4bpp_cache);
	//WRITE_OFFSET(f, texture_8bpp_even_cache);
	//WRITE_OFFSET(f, texture_8bpp_odd_cache);

	fputs("\n", f);
	WRITE_BLOCK_OFFSET(f, uv);
	WRITE_BLOCK_OFFSET(f, r);
	WRITE_BLOCK_OFFSET(f, g);
	WRITE_BLOCK_OFFSET(f, b);
	WRITE_BLOCK_OFFSET(f, draw_mask_bits);
	WRITE_BLOCK_OFFSET(f, fb_ptr);
	WRITE_BLOCK_OFFSET(f, dither_offsets);
	fprintf(f, "#define %-50s0x%zx\n", "block_struct_size", sizeof(block_struct));

	fprintf(f, "\n#endif /* %s */\n", guard);
	fclose(f);

	return 0;
}
