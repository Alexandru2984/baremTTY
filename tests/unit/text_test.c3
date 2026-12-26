module bt::tests::text @test;
import std::core::test;
import bt::gfx, bt::text;

fn void decoding_recovers_from_malformed_utf8()
{
	String input = "a\u2014\xFF\xE2\x82";
	uint[5] expected = { 'a', 0x2014, 0xFFFD, 0xFFFD, 0xFFFD };
	foreach (codepoint : expected) test::eq(text::next_codepoint(&input), codepoint);
	test::eq(input.len, 0L);
}

fn void missing_font_file_is_an_error()
{
	Font font;
	defer font.free();
	test::@error(font.load({ "/nonexistent/font.ttf", 0 }, 16), text::FONT_LOAD_FAILED);
}

fn void files_that_are_no_fonts_are_rejected()
{
	Font font;
	defer font.free();
	test::@error(font.load({ "/proc/self/exe", 0 }, 16), text::FONT_LOAD_FAILED);
}

fn void text_is_drawn_on_a_cell_grid()
{
	Font font;
	defer font.free();
	font.load(text::find_monospace(tmem)!!, 16)!!;
	assert(font.advance > 4 && font.advance < 16 && font.line_height >= 16);

	const int WIDTH = 200;
	const int HEIGHT = 40;
	uint[] pixels = mem::new_array(uint, WIDTH * HEIGHT);
	defer mem::free(pixels);
	Framebuffer target = gfx::wrap(((char*)pixels.ptr)[:pixels.len * 4], WIDTH, HEIGHT, WIDTH * 4)!!;
	Canvas canvas = { &target, gfx::kernels_for(C3, 0)!! };
	canvas.clear(0);
	test::eq(text::draw(&canvas, &font, 10, 4, "iM\u2014", 0xFFFFFF), 10 + 3 * font.advance);

	sz lit;
	foreach (pixel : pixels) if (pixel != 0xFF000000) lit++;
	assert(lit > 20, "only %d pixels were drawn", lit);

	// Partly and completely outside of the target.
	text::draw(&canvas, &font, -5, -5, "clipped", 0xFFFFFF);
	text::draw(&canvas, &font, WIDTH - 3, HEIGHT - 3, "clipped", 0xFFFFFF);
	text::draw(&canvas, &font, 5000, -5000, "clipped", 0xFFFFFF);
}

fn void resizing_replaces_cached_glyphs()
{
	Font font;
	defer font.free();
	font.load(text::find_monospace(tmem)!!, 16)!!;
	int small = font.glyph('M')!!.height;
	font.set_pixel_size(32)!!;
	assert(font.glyph('M')!!.height > small);
}

<* More distinct glyphs than the cache holds: old ones are dropped, memory stays bounded. *>
fn void glyph_cache_is_bounded()
{
	Font font;
	defer font.free();
	font.load(text::find_monospace(tmem)!!, 12)!!;
	for (uint codepoint = 0x20; codepoint < 0x20 + 2500; codepoint++)
	{
		(void)font.glyph(codepoint);
		assert(font.glyphs.len() <= 1024);
	}
}

fn void cells_are_split_at_code_points()
{
	String text = "aż€b";
	test::eq(text::count_cells(text), 4L);
	test::eq(text::take_cells(&text, 0), "");
	test::eq(text::take_cells(&text, 3), "aż€");
	test::eq(text::take_cells(&text, 3), "b");
	test::eq(text::take_cells(&text, 3), "");
	test::eq(text::count_cells(text), 0L);
}
