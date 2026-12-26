module bt::tests::canvas @private;
import bt::gfx;

const int WIDTH = 13;
const int HEIGHT = 7;
<* One pixel of padding per row, so writes past the row end are visible. *>
const int STRIDE_PIXELS = 14;
const uint PADDING = 0xDEADBEEF;

struct Fixture
{
	uint[STRIDE_PIXELS * HEIGHT] memory;
	Framebuffer target;
	Canvas canvas;
}

fn void Fixture.init(&self)
{
	self.memory[..] = PADDING;
	self.target = gfx::wrap(((char*)&self.memory)[:self.memory.len * 4], WIDTH, HEIGHT, STRIDE_PIXELS * 4)!!;
	self.canvas = { &self.target, gfx::kernels_for(C3, 0)!! };
	self.canvas.clear(0);
}

<* Checks that exactly the pixels inside `rect` have the given color and padding is intact. *>
fn void Fixture.expect_only(&self, gfx::Rect rect, uint color)
{
	for (int y = 0; y < HEIGHT; y++)
	{
		for (int x = 0; x < WIDTH; x++)
		{
			bool inside = x >= rect.x && x < rect.x + rect.width && y >= rect.y && y < rect.y + rect.height;
			assert(self.target.get(x, y) == (inside ? color : 0xFF000000), "pixel %d,%d is %x", x, y, self.target.get(x, y));
		}
		assert(self.memory[y * STRIDE_PIXELS + WIDTH] == PADDING, "padding of row %d was written", y);
	}
}

<* Clips against an 8 x 8 target. *>
fn void expect_clip(gfx::Rect input, gfx::Rect expected)
{
	gfx::Rect r = gfx::clip(input, 8, 8);
	assert(r.x == expected.x && r.y == expected.y && r.width == expected.width && r.height == expected.height,
	       "got %d,%d %dx%d", r.x, r.y, r.width, r.height);
}

module bt::tests::canvas @test;
import std::core::test;
import bt::gfx;

fn void clip_handles_every_side_and_overflow()
{
	expect_clip({ -5, -5, 10, 10 }, { 0, 0, 5, 5 });
	expect_clip({ 5, 6, 10, 10 }, { 5, 6, 3, 2 });
	expect_clip({ 8, 0, 1, 1 }, {});
	expect_clip({ 0, 0, 0, 5 }, {});
	expect_clip({ 2, 2, -1, 5 }, {});
	expect_clip({ int::max, 0, int::max, 1 }, {});
	expect_clip({ int::min, int::min, int::max, int::max }, {});
	expect_clip({ -1, -1, int::max, int::max }, { 0, 0, 8, 8 });
}

fn void fill_stays_inside()
{
	Fixture f;
	f.init();
	f.canvas.fill_rect({ 3, 2, 4, 3 }, 0x112233);
	f.expect_only({ 3, 2, 4, 3 }, 0xFF112233);

	f.init();
	f.canvas.fill_rect({ -2, 5, 100, 100 }, 0xABCDEF);
	f.expect_only({ 0, 5, WIDTH, 2 }, 0xFFABCDEF);

	f.init();
	f.canvas.fill_rect({ 100, 100, 5, 5 }, 0xFFFFFF);
	f.canvas.fill_rect({ 1, 1, -4, 3 }, 0xFFFFFF);
	f.expect_only({}, 0);
}

fn void lines_and_outline()
{
	Fixture f;
	f.init();
	f.canvas.horizontal_line(2, 6, 50, 0x010203);
	f.expect_only({ 2, 6, WIDTH - 2, 1 }, 0xFF010203);
	f.init();
	f.canvas.vertical_line(12, -3, 5, 0x010203);
	f.expect_only({ 12, 0, 1, 2 }, 0xFF010203);

	f.init();
	f.canvas.outline({ 0, 0, WIDTH, HEIGHT }, 0xFFFFFF);
	test::eq(f.target.get(0, 0), 0xFFFFFFFFU);
	test::eq(f.target.get(WIDTH - 1, HEIGHT - 1), 0xFFFFFFFFU);
	test::eq(f.target.get(1, 1), 0xFF000000U);
	test::eq(f.target.get(WIDTH - 2, HEIGHT - 2), 0xFF000000U);
}

fn void blend_known_values()
{
	Fixture f;
	f.init();
	f.canvas.clear(0x00FF80);
	f.canvas.blend_rect({ 0, 0, 1, 1 }, 0x00FFFFFF);
	f.canvas.blend_rect({ 1, 0, 1, 1 }, 0xFF123456);
	f.canvas.blend_rect({ 2, 0, 1, 1 }, 0x80FF0000);
	test::eq(f.target.get(0, 0), 0xFF00FF80U); // transparent
	test::eq(f.target.get(1, 0), 0xFF123456U); // opaque
	test::eq(f.target.get(2, 0), 0xFF807F40U); // 128/255 red over green
}

<* The rounding used by all kernels equals exact division for every possible product. *>
fn void div255_is_exact()
{
	for (uint x = 0; x <= 255 * 255; x++) assert(gfx::div255(x) == (x * 2 + 255) / 510, "wrong for %d", x);
}

fn void mask_is_clipped_and_weighted()
{
	Fixture f;
	char[6] mask = { 255, 0, 128, 255, 255, 255 }; // 3 x 2
	f.init();
	f.canvas.draw_mask(-1, 0, &mask, 3, 2, 0xFFFFFF);
	test::eq(f.target.get(0, 0), 0xFF000000U);
	test::eq(f.target.get(1, 0), 0xFF808080U);
	test::eq(f.target.get(0, 1), 0xFFFFFFFFU);
	test::eq(f.target.get(2, 1), 0xFF000000U);

	f.init();
	f.canvas.draw_mask(WIDTH - 1, HEIGHT - 1, &mask, 3, 2, 0xFFFFFF);
	f.expect_only({ WIDTH - 1, HEIGHT - 1, 1, 1 }, 0xFFFFFFFF);
	f.init();
	f.canvas.draw_mask(int::max, int::min, &mask, 3, 2, 0xFFFFFF);
	f.canvas.draw_mask(0, 0, {}, 0, 0, 0xFFFFFF);
	f.expect_only({}, 0);
}

<* All values of alpha and of the pixel below with many of the image, also ones above alpha, which only broken fonts have. *>
fn void images_are_blended_exactly()
{
	uint[256] below;
	foreach (i, &pixel : below) *pixel = 0xFF000000 | (uint)i << 16 | (uint)(255 - i) << 8 | (uint)(i ^ 0x55);
	uint[256] pixels;
	uint[256] image;
	Framebuffer target = { &pixels, 256, 1, 1024 };
	Canvas canvas = { &target, gfx::kernels_for(C3, 0)!! };
	for (uint alpha = 0; alpha < 256; alpha++) for (uint value = 0; value < 256; value += 15)
	{
		pixels = below;
		image[..] = alpha << 24 | value << 16 | value << 8 | value;
		canvas.draw_image(0, 0, &image, 256, 1);
		foreach (i, pixel : pixels)
		{
			uint expected = 0xFF000000;
			for (uint shift = 0; shift < 24; shift += 8)
			{
				uint channel = value + ((below[i] >> shift & 0xFF) * (255 - alpha) + 127) / 255;
				expected |= (channel > 255 ? 255 : channel) << shift;
			}
			assert(pixel == expected, "alpha %d, value %d over %08x: %08x, expected %08x", alpha, value, below[i], pixel, expected);
		}
	}
}
