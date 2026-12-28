/* Sizes and offsets of foreign types as the installed headers define them. */
#include <stddef.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <hb-ft.h>
#include <fontconfig/fontconfig.h>
#include <png.h>
#include <wayland-client.h>
#include <wayland-cursor.h>

const size_t bt_layout_expected[] = {
	sizeof(FT_Bitmap), offsetof(FT_Bitmap, pitch), offsetof(FT_Bitmap, buffer), offsetof(FT_Bitmap, pixel_mode),
	sizeof(FT_Size_Metrics), offsetof(FT_Size_Metrics, ascender), offsetof(FT_Size_Metrics, height),
	offsetof(FT_SizeRec, metrics),
	offsetof(FT_GlyphSlotRec, advance), offsetof(FT_GlyphSlotRec, bitmap),
	offsetof(FT_GlyphSlotRec, bitmap_left), offsetof(FT_GlyphSlotRec, bitmap_top),
	offsetof(FT_FaceRec, face_flags), offsetof(FT_FaceRec, units_per_EM), offsetof(FT_FaceRec, glyph),
	offsetof(FT_FaceRec, size), offsetof(FT_FaceRec, num_fixed_sizes), offsetof(FT_FaceRec, available_sizes),
	sizeof(FT_Bitmap_Size), offsetof(FT_Bitmap_Size, y_ppem), offsetof(FT_GlyphSlotRec, format),
	sizeof(hb_glyph_info_t), offsetof(hb_glyph_info_t, cluster),
	sizeof(hb_glyph_position_t), offsetof(hb_glyph_position_t, x_offset), offsetof(hb_glyph_position_t, y_offset),
	sizeof(hb_feature_t), offsetof(hb_feature_t, value), offsetof(hb_feature_t, end),
	sizeof(struct wl_interface), offsetof(struct wl_interface, version), offsetof(struct wl_interface, events),
	sizeof(struct wl_array), offsetof(struct wl_array, data),
	sizeof(struct wl_cursor_image), offsetof(struct wl_cursor_image, hotspot_x),
	sizeof(struct wl_cursor), offsetof(struct wl_cursor, images),
	sizeof(struct wl_surface_listener), offsetof(struct wl_surface_listener, preferred_buffer_scale),
	sizeof(struct wl_pointer_listener), offsetof(struct wl_pointer_listener, axis_discrete),
	sizeof(struct wl_keyboard_listener), offsetof(struct wl_keyboard_listener, repeat_info),
	sizeof(png_image), offsetof(png_image, version), offsetof(png_image, format), offsetof(png_image, message),
};
const size_t bt_layout_expected_count = sizeof(bt_layout_expected) / sizeof(bt_layout_expected[0]);

const long bt_layout_flags[] = {
	FT_LOAD_NO_BITMAP, FT_LOAD_COLOR, FT_FACE_FLAG_SCALABLE, FT_FACE_FLAG_COLOR, FT_PIXEL_MODE_GRAY, FT_PIXEL_MODE_BGRA,
	FT_GLYPH_FORMAT_BITMAP, FC_WEIGHT_REGULAR, FC_WEIGHT_BOLD, FC_SLANT_ROMAN, FC_SLANT_ITALIC,
	WL_MARSHAL_FLAG_DESTROY, WL_SHM_FORMAT_XRGB8888,
	WL_SURFACE_SET_BUFFER_SCALE, WL_SURFACE_DAMAGE_BUFFER, WL_SEAT_RELEASE, WL_POINTER_SET_CURSOR,
	PNG_IMAGE_VERSION, PNG_FORMAT_BGRA,
};
