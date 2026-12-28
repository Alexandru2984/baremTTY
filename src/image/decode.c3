<*
 Turns the pictures that programs send into pixels. Everything here is untrusted: sizes are checked
 before memory is allocated, and libpng and zlib, which FreeType needs anyway, do the decoding.
*>
module bt::image;
import std::math;

<* In pixels, for each side. The same as in kitty. *>
const int MAX_SIDE = 10_000;

excuse INVALID_IMAGE, IMAGE_TOO_LARGE, INCOMPLETE_IMAGE;

struct Bitmap
{
	<* 0xAARRGGBB with premultiplied alpha, without gaps between the rows. *>
	uint[] pixels;
	int width;
	int height;
	<* Nothing shines through. *>
	bool opaque;
}

fn void Bitmap.free(&self)
{
	if (self.pixels.len) mem::free(self.pixels.ptr);
	*self = {};
}

fn sz Bitmap.bytes(&self) => self.pixels.len * 4;

<*
 The number of pixels.
 @return? INVALID_IMAGE : "A side has no length"
 @return? IMAGE_TOO_LARGE
*>
fn sz? area(uint width, uint height)
{
	if (!width || !height) return INVALID_IMAGE~;
	if (width > MAX_SIDE || height > MAX_SIDE) return IMAGE_TOO_LARGE~;
	return (sz)width * (sz)height;
}

<*
 Reads pixels with 3 bytes (red, green, blue) or 4 bytes (and alpha, not premultiplied).
 @require channels == 3 || channels == 4
 @return? INCOMPLETE_IMAGE : "There are not enough bytes. More than enough do no harm"
*>
fn Bitmap? from_bytes(char[] data, uint width, uint height, int channels)
{
	sz count = area(width, height)!;
	if (data.len < count * channels) return INCOMPLETE_IMAGE~;
	uint[] pixels = mem::alloc_array(uint, count);
	Bitmap bitmap = { .pixels = pixels, .width = (int)width, .height = (int)height, .opaque = true };
	char* from = data.ptr;
	if (channels == 3)
	{
		for (sz i = 0; i < count; i++, from += 3) pixels[i] = 0xFF000000 | (uint)from[0] << 16 | (uint)from[1] << 8 | from[2];
		return bitmap;
	}
	for (sz i = 0; i < count; i++, from += 4) pixels[i] = (uint)from[3] << 24 | (uint)from[0] << 16 | (uint)from[1] << 8 | from[2];
	bitmap.premultiply();
	return bitmap;
}

fn void Bitmap.premultiply(&self)
{
	uint all = 0xFF000000;
	foreach (&pixel : self.pixels)
	{
		uint value = *pixel;
		uint alpha = value >> 24;
		all &= value;
		if (alpha == 255) continue;
		*pixel = alpha << 24 | faded(value >> 16 & 0xFF, alpha) << 16 | faded(value >> 8 & 0xFF, alpha) << 8 | faded(value & 0xFF, alpha);
	}
	self.opaque = all == 0xFF000000;
}

<* channel * alpha / 255, rounded. *>
macro uint faded(uint channel, uint alpha) @private
{
	uint product = channel * alpha + 128;
	return (product + (product >> 8)) >> 8;
}

// ---- PNG ----

<* png_image of the simplified API of libpng. tests/unit/abi_layout_test.c3 compares it with the header. *>
struct PngImage
{
	void* control;
	uint version;
	uint width;
	uint height;
	uint format;
	uint flags;
	uint colormap_entries;
	uint warning_or_error;
	char[64] message;
}

const uint PNG_IMAGE_VERSION @private = 1;
<* Blue, green, red and alpha, 8 bits each: 0xAARRGGBB in memory. *>
const uint PNG_FORMAT_BGRA @private = 0x13;

extern fn CInt png_image_begin_read_from_memory(PngImage* image, void* data, usz size) @private;
extern fn CInt png_image_finish_read(PngImage* image, void* background, void* target, int row_stride, void* colormap) @private;
extern fn void png_image_free(PngImage* image) @private;

<*
 @param max_bytes : "Of the pixels"
 @return? INVALID_IMAGE, IMAGE_TOO_LARGE
*>
fn Bitmap? from_png(char[] data, sz max_bytes)
{
	PngImage png = { .version = PNG_IMAGE_VERSION };
	if (!data.len || !png_image_begin_read_from_memory(&png, data.ptr, (usz)data.len)) return INVALID_IMAGE~;
	defer png_image_free(&png);
	sz count = area(png.width, png.height)!;
	if (count * 4 > max_bytes) return IMAGE_TOO_LARGE~;
	png.format = PNG_FORMAT_BGRA;
	Bitmap bitmap = { .pixels = mem::alloc_array(uint, count), .width = (int)png.width, .height = (int)png.height };
	if (!png_image_finish_read(&png, null, bitmap.pixels.ptr, 0, null))
	{
		bitmap.free();
		return INVALID_IMAGE~;
	}
	bitmap.premultiply();
	return bitmap;
}

// ---- Compression ----

extern fn CInt uncompress(char* target, CULong* target_size, char* source, CULong source_size) @private;

<*
 Undoes the compression of zlib. The caller owns the result.
 @param size : "The expected number of bytes"
 @require size > 0
 @return? INVALID_IMAGE : "Malformed, or more than `size` bytes"
*>
fn char[]? inflate(char[] data, sz size)
{
	char[] result = mem::alloc_array(char, size);
	CULong length = (CULong)size;
	if (uncompress(result.ptr, &length, data.ptr, (CULong)data.len))
	{
		mem::free(result.ptr);
		return INVALID_IMAGE~;
	}
	return result[:(sz)length];
}
