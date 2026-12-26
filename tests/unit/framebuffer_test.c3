module bt::tests::framebuffer @test;
import std::core::test;
import bt::gfx;

fn void layout_is_aligned_and_bounded()
{
	Layout one = gfx::layout_for(1, 1)!!;
	test::eq(one.stride, 64);
	test::eq(one.size, 64);

	Layout full_hd = gfx::layout_for(1920, 1080)!!;
	test::eq(full_hd.stride, 7680);
	test::eq(full_hd.size, 7680 * 1080);

	Layout largest = gfx::layout_for(gfx::MAX_DIMENSION, gfx::MAX_DIMENSION)!!;
	test::eq(largest.size, gfx::MAX_DIMENSION * gfx::MAX_DIMENSION * 4);
}

fn void layout_rejects_bad_dimensions()
{
	test::@error(gfx::layout_for(0, 10), gfx::INVALID_DIMENSIONS);
	test::@error(gfx::layout_for(10, 0), gfx::INVALID_DIMENSIONS);
	test::@error(gfx::layout_for(-1, 10), gfx::INVALID_DIMENSIONS);
	test::@error(gfx::layout_for(int::max, 1), gfx::INVALID_DIMENSIONS);
	test::@error(gfx::layout_for(int::max, int::max), gfx::INVALID_DIMENSIONS);
}

fn void wrap_validates_memory()
{
	uint[32] memory;
	char[] bytes = ((char*)&memory)[:128];
	// 4 rows of 7 pixels, 8 pixels apart: the padding of the last row is not required.
	test::eq(gfx::wrap(bytes[:124], 7, 4, 32)!!.height, 4);
	test::@error(gfx::wrap(bytes[:123], 7, 4, 32), gfx::BUFFER_TOO_SMALL);
	test::@error(gfx::wrap(bytes, 9, 4, 32), gfx::INVALID_DIMENSIONS);
	test::@error(gfx::wrap(bytes, 7, 4, 30), gfx::INVALID_DIMENSIONS);
	test::@error(gfx::wrap(bytes[1..], 7, 2, 32), gfx::INVALID_DIMENSIONS);
	test::@error(gfx::wrap(bytes, 0, 4, 32), gfx::INVALID_DIMENSIONS);
}

fn void pixels_use_little_endian_xrgb()
{
	uint[2] memory;
	Framebuffer fb = gfx::wrap(((char*)&memory)[:8], 2, 1, 8)!!;
	fb.row(0)[1] = 0xFF112233;
	char* bytes = (char*)&memory;
	test::eq(bytes[4], (char)0x33);
	test::eq(bytes[5], (char)0x22);
	test::eq(bytes[6], (char)0x11);
	test::eq(bytes[7], (char)0xFF);
	test::eq(fb.get(1, 0), 0xFF112233U);
}
