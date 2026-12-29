<*
 Clipped drawing operations on a framebuffer. Coordinates may lie anywhere, including far
 outside the target; only the visible part reaches the kernels, which do no checks themselves.

 Colors are 0xRRGGBB, or 0xAARRGGBB where an operation blends.
*>
module bt::gfx;
import std::math;

struct Rect
{
	int x;
	int y;
	int width;
	int height;
}

struct Canvas
{
	Framebuffer* target;
	KernelSet kernels;
}

const uint OPAQUE @private = 0xFF000000;

<* What two rectangles have in common. An empty result has zero width and height. *>
fn Rect Rect.overlap(self, Rect other)
{
	// 64-bit arithmetic: x + width may exceed the int range.
	long left = math::max((long)self.x, (long)other.x);
	long top = math::max((long)self.y, (long)other.y);
	long right = math::min((long)self.x + (long)self.width, (long)other.x + (long)other.width);
	long bottom = math::min((long)self.y + (long)self.height, (long)other.y + (long)other.height);
	if (right <= left || bottom <= top) return {};
	return { (int)left, (int)top, (int)(right - left), (int)(bottom - top) };
}

<* Intersects a rectangle with (0, 0, width, height). *>
fn Rect clip(Rect rect, int width, int height) => rect.overlap({ 0, 0, width, height });

fn bool Rect.equals(self, Rect other) @operator(==)
{
	return self.x == other.x && self.y == other.y && self.width == other.width && self.height == other.height;
}

fn void Canvas.clear(&self, uint rgb)
{
	self.fill_rect({ 0, 0, self.target.width, self.target.height }, rgb);
}

fn void Canvas.fill_rect(&self, Rect rect, uint rgb)
{
	self.run_kernel(self.kernels.fill_rect, rect, rgb | OPAQUE);
}

<* Blends a constant 0xAARRGGBB color, not premultiplied, over the target. *>
fn void Canvas.blend_rect(&self, Rect rect, uint argb)
{
	self.run_kernel(self.kernels.blend_rect, rect, argb);
}

fn void Canvas.horizontal_line(&self, int x, int y, int length, uint rgb, int thickness = 1)
{
	self.fill_rect({ x, y, length, thickness }, rgb);
}

fn void Canvas.vertical_line(&self, int x, int y, int length, uint rgb, int thickness = 1)
{
	self.fill_rect({ x, y, thickness, length }, rgb);
}

<* Draws a border just inside the rectangle. *>
fn void Canvas.outline(&self, Rect rect, uint rgb, int thickness = 1)
{
	self.horizontal_line(rect.x, rect.y, rect.width, rgb, thickness);
	self.horizontal_line(rect.x, rect.y + rect.height - thickness, rect.width, rgb, thickness);
	self.vertical_line(rect.x, rect.y, rect.height, rgb, thickness);
	self.vertical_line(rect.x + rect.width - thickness, rect.y, rect.height, rgb, thickness);
}

fn void Canvas.run_kernel(&self, RectKernel kernel, Rect rect, uint color)
{
	Rect visible = clip(rect, self.target.width, self.target.height);
	if (!visible.width) return;
	kernel(&self.target.row(visible.y)[visible.x], (usz)visible.width, (usz)visible.height, (usz)self.target.stride, color);
}

<*
 Blends `rgb` through an 8-bit coverage mask, one byte per pixel, rows packed without padding.

 @param [in] coverage
 @require width >= 0, height >= 0
 @require coverage.len >= (sz)width * (sz)height : "the mask is smaller than its dimensions"
*>
fn void Canvas.draw_mask(&self, int x, int y, char[] coverage, int width, int height, uint rgb)
{
	Rect visible = clip({ x, y, width, height }, self.target.width, self.target.height);
	if (!visible.width) return;
	sz offset = (sz)(visible.y - y) * (sz)width + (sz)(visible.x - x);
	self.kernels.blend_mask(&self.target.row(visible.y)[visible.x], (usz)visible.width, (usz)visible.height, (usz)self.target.stride, rgb,
	                        &coverage[offset], (usz)width);
}

<*
 Blends an image with premultiplied alpha, 0xAARRGGBB, rows packed without padding.

 @param [in] image
 @require width >= 0, height >= 0
 @require image.len >= (sz)width * (sz)height : "the image is smaller than its dimensions"
*>
fn void Canvas.draw_image(&self, int x, int y, uint[] image, int width, int height, char opacity = 255)
{
	Rect visible = clip({ x, y, width, height }, self.target.width, self.target.height);
	for (int row = 0; row < visible.height; row++)
	{
		// As pointers: a check of every index would keep the loops from being vectorized.
		uint* pixels = self.target.row(visible.y + row)[visible.x : visible.width].ptr;
		sz offset = (sz)(visible.y - y + row) * (sz)width + (sz)(visible.x - x);
		uint[] source = image[offset : visible.width];
		// Two loops without branches, which the compiler vectorizes.
		if (opacity == 255)
		{
			foreach (i, over : source) pixels[i] = blend_over(over, pixels[i]);
			continue;
		}
		foreach (i, over : source)
		{
			uint faded = div255((over >> 24) * opacity) << 24 | div255((over >> 16 & 0xFF) * opacity) << 16
				| div255((over >> 8 & 0xFF) * opacity) << 8 | div255((over & 0xFF) * opacity);
			pixels[i] = blend_over(faded, pixels[i]);
		}
	}
}

<*
 Draws a part of a picture as it is.
 @param opaque : "All its pixels are, so they only need to be copied"
*>
fn void Canvas.draw_picture(&self, int x, int y, Picture picture, bool opaque)
{
	Rect visible = clip({ x, y, picture.width, picture.height }, self.target.width, self.target.height);
	for (int row = 0; row < visible.height; row++)
	{
		uint* to = self.target.row(visible.y + row)[visible.x : visible.width].ptr;
		uint[] from = (picture.pixels + (sz)(visible.y - y + row) * picture.stride + (sz)(visible.x - x))[:visible.width];
		if (opaque)
		{
			to[:from.len] = from[..];
			continue;
		}
		foreach (i, over : from) to[i] = blend_over(over, to[i]);
	}
}

<*
 Composites one pixel with premultiplied alpha over an opaque one. Red and blue are computed together
 in the two halves of a number, each as with div255(). Sums above 255 become 255.
*>
macro uint blend_over(uint over, uint pixel) @private
{
	const uint HALVES = 0x00FF00FF;
	uint inverse = 255 - (over >> 24);
	uint red_blue = (pixel & HALVES) * inverse + 0x00800080;
	red_blue = (red_blue + (red_blue >> 8 & HALVES)) >> 8 & HALVES;
	red_blue += over & HALVES;
	uint excess = red_blue >> 8 & 0x00010001;
	red_blue = (red_blue | ((excess << 8) - excess)) & HALVES;
	uint green = div255((pixel >> 8 & 0xFF) * inverse) + (over >> 8 & 0xFF);
	return OPAQUE | red_blue | math::min(green, 255u) << 8;
}
