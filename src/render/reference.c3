<*
 Portable reference implementations of the pixel kernels. They define the exact results the
 assembly versions have to reproduce and are the fallback on every CPU.

 Shared contract of all kernels, see also the KernelSet type:
  - `pixels` points to the first pixel, aligned to 4 bytes;
  - rows are `stride` bytes apart, stride is a multiple of 4 and at least width * 4;
  - exactly `width` pixels in each of `height` rows are written, padding is never touched;
  - a zero width or height is a no-op, and `pixels` is not dereferenced then.
*>
module bt::gfx;

<* Stores `color` unmodified into every pixel. *>
fn void reference_fill_rect(uint* pixels, usz width, usz height, usz stride, uint color)
{
	for (usz y = 0; y < height; y++)
	{
		uint* row = (uint*)((char*)pixels + y * stride);
		for (usz x = 0; x < width; x++) row[x] = color;
	}
}

<*
 Composites a constant color over opaque pixels ("source over"). `argb` is not premultiplied:
 0xAARRGGBB. For every channel

    result = div255(source * alpha + destination * (255 - alpha))

 where div255 rounds to the nearest integer. The X byte of the result is 0xFF.
*>
fn void reference_blend_rect(uint* pixels, usz width, usz height, usz stride, uint argb)
{
	uint alpha = argb >> 24;
	uint inverse = 255 - alpha;
	uint red = (argb >> 16 & 0xFF) * alpha;
	uint green = (argb >> 8 & 0xFF) * alpha;
	uint blue = (argb & 0xFF) * alpha;
	for (usz y = 0; y < height; y++)
	{
		uint* row = (uint*)((char*)pixels + y * stride);
		for (usz x = 0; x < width; x++)
		{
			uint pixel = row[x];
			row[x] = 0xFF000000
				| div255(red + (pixel >> 16 & 0xFF) * inverse) << 16
				| div255(green + (pixel >> 8 & 0xFF) * inverse) << 8
				| div255(blue + (pixel & 0xFF) * inverse);
		}
	}
}

<*
 Composites a color through a mask with one byte per pixel, whose rows are `mask_stride` bytes apart:
 the color is as opaque as the mask says. Only the low 24 bits of `rgb` count. The arithmetic is that
 of reference_blend_rect() with an alpha of its own for every pixel, and again the X byte becomes 0xFF.
 Exactly `width` bytes in each row of the mask are read.
*>
fn void reference_blend_mask(uint* pixels, usz width, usz height, usz stride, uint rgb, char* mask, usz mask_stride)
{
	uint red = rgb >> 16 & 0xFF;
	uint green = rgb >> 8 & 0xFF;
	uint blue = rgb & 0xFF;
	for (usz y = 0; y < height; y++)
	{
		uint* row = (uint*)((char*)pixels + y * stride);
		char* coverage = mask + y * mask_stride;
		// No branch for pixels that stay as they are: at the edges of letters it is unpredictable.
		for (usz x = 0; x < width; x++)
		{
			uint alpha = coverage[x];
			uint inverse = 255 - alpha;
			uint pixel = row[x];
			row[x] = 0xFF000000
				| div255(red * alpha + (pixel >> 16 & 0xFF) * inverse) << 16
				| div255(green * alpha + (pixel >> 8 & 0xFF) * inverse) << 8
				| div255(blue * alpha + (pixel & 0xFF) * inverse);
		}
	}
}

<*
 round(x / 255) without a division, exact for all products of two bytes.
 @require x <= 255 * 255
*>
macro uint div255(uint x)
{
	uint biased = x + 128;
	return (biased + (biased >> 8)) >> 8;
}
