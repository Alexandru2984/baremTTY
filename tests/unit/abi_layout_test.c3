<* Compares hand-written and generated foreign declarations with the C headers. *>
module bt::tests::layout @test;
import std::core::test;
import bt::wl, bt::text::ft @public, bt::text::hb @public, bt::text::fc @public, bt::image @public;

extern const sz[1] EXPECTED @cname("bt_layout_expected");
extern const usz EXPECTED_COUNT @cname("bt_layout_expected_count");
extern const CLong[1] FLAGS @cname("bt_layout_flags");

fn void struct_layouts_match_the_headers()
{
	sz[*] actual = {
		FtBitmap::size, $reflect(FtBitmap.pitch).offset, $reflect(FtBitmap.buffer).offset, $reflect(FtBitmap.pixel_mode).offset,
		FtSizeMetrics::size, $reflect(FtSizeMetrics.ascender).offset, $reflect(FtSizeMetrics.height).offset,
		$reflect(FtSize.metrics).offset,
		$reflect(FtGlyphSlot.advance).offset, $reflect(FtGlyphSlot.bitmap).offset,
		$reflect(FtGlyphSlot.bitmap_left).offset, $reflect(FtGlyphSlot.bitmap_top).offset,
		$reflect(FtFace.face_flags).offset, $reflect(FtFace.units_per_em).offset, $reflect(FtFace.glyph).offset,
		$reflect(FtFace.size).offset, $reflect(FtFace.num_fixed_sizes).offset, $reflect(FtFace.available_sizes).offset,
		FtBitmapSize::size, $reflect(FtBitmapSize.y_ppem).offset, $reflect(FtGlyphSlot.format).offset,
		HbGlyphInfo::size, $reflect(HbGlyphInfo.cluster).offset,
		HbGlyphPosition::size, $reflect(HbGlyphPosition.x_offset).offset, $reflect(HbGlyphPosition.y_offset).offset,
		HbFeature::size, $reflect(HbFeature.value).offset, $reflect(HbFeature.end).offset,
		WlInterface::size, $reflect(WlInterface.version).offset, $reflect(WlInterface.events).offset,
		WlArray::size, $reflect(WlArray.data).offset,
		WlCursorImage::size, $reflect(WlCursorImage.hotspot_x).offset,
		WlCursor::size, $reflect(WlCursor.images).offset,
		WlSurfaceListener::size, $reflect(WlSurfaceListener.preferred_buffer_scale).offset,
		WlPointerListener::size, $reflect(WlPointerListener.axis_discrete).offset,
		WlKeyboardListener::size, $reflect(WlKeyboardListener.repeat_info).offset,
		PngImage::size, $reflect(PngImage.version).offset, $reflect(PngImage.format).offset, $reflect(PngImage.message).offset,
	};
	test::eq((usz)actual.len, EXPECTED_COUNT);
	sz* expected = &EXPECTED;
	foreach (i, value : actual) assert(value == expected[i], "entry %d: %d in C3, %d in C", i, value, expected[i]);
}

fn void constants_match_the_headers()
{
	CLong[*] actual = {
		ft::LOAD_NO_BITMAP, ft::LOAD_COLOR, ft::FACE_FLAG_SCALABLE, ft::FACE_FLAG_COLOR, ft::PIXEL_MODE_GRAY, ft::PIXEL_MODE_BGRA,
		ft::GLYPH_FORMAT_BITMAP, fc::WEIGHT_REGULAR, fc::WEIGHT_BOLD, fc::SLANT_ROMAN, fc::SLANT_ITALIC,
		wl::WL_MARSHAL_FLAG_DESTROY, wl::WL_SHM_FORMAT_XRGB8888,
		wl::WL_SURFACE_SET_BUFFER_SCALE, wl::WL_SURFACE_DAMAGE_BUFFER, wl::WL_SEAT_RELEASE, wl::WL_POINTER_SET_CURSOR,
		image::PNG_IMAGE_VERSION, image::PNG_FORMAT_BGRA,
	};
	CLong* expected = &FLAGS;
	foreach (i, value : actual) assert(value == expected[i], "entry %d: %d in C3, %d in C", i, value, expected[i]);
}
