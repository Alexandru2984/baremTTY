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

<* Intersects a rectangle with (0, 0, width, height). An empty result has zero width and height. *>
fn Rect clip(Rect rect, int width, int height)
{
	// 64-bit arithmetic: x + width may exceed the int range.
	long left = math::max((long)rect.x, 0L);
	long top = math::max((long)rect.y, 0L);
	long right = math::min((long)rect.x + (long)rect.width, (long)width);
	long bottom = math::min((long)rect.y + (long)rect.height, (long)height);
	if (right <= left || bottom <= top) return {};
	return { (int)left, (int)top, (int)(right - left), (int)(bottom - top) };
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
	uint red = rgb >> 16 & 0xFF;
	uint green = rgb >> 8 & 0xFF;
	uint blue = rgb & 0xFF;
	for (int row = 0; row < visible.height; row++)
	{
		uint[] pixels = self.target.row(visible.y + row)[visible.x : visible.width];
		sz offset = (sz)(visible.y - y + row) * (sz)width + (sz)(visible.x - x);
		char[] mask = coverage[offset : visible.width];
		foreach (i, alpha : mask)
		{
			if (!alpha) continue;
			uint inverse = 255 - (uint)alpha;
			uint pixel = pixels[i];
			pixels[i] = OPAQUE
				| div255(red * alpha + (pixel >> 16 & 0xFF) * inverse) << 16
				| div255(green * alpha + (pixel >> 8 & 0xFF) * inverse) << 8
				| div255(blue * alpha + (pixel & 0xFF) * inverse);
		}
	}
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
		uint[] pixels = self.target.row(visible.y + row)[visible.x : visible.width];
		sz offset = (sz)(visible.y - y + row) * (sz)width + (sz)(visible.x - x);
		foreach (i, over : image[offset : visible.width])
		{
			if (!over) continue;
			uint inverse = 255 - div255((over >> 24) * opacity);
			uint pixel = pixels[i];
			uint result = OPAQUE;
			for (uint shift = 0; shift < 24; shift += 8)
			{
				uint channel = div255((over >> shift & 0xFF) * opacity) + div255((pixel >> shift & 0xFF) * inverse);
				result |= math::min(channel, 255u) << shift;
			}
			pixels[i] = result;
		}
	}
}
