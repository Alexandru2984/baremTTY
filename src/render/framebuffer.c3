<*
 A bounds-checked view of caller-owned pixel memory.

 Pixel format: XRGB8888, one 32-bit little-endian word per pixel, 0xXXRRGGBB. In memory the
 byte order is B, G, R, X, which is what WL_SHM_FORMAT_XRGB8888 (DRM_FORMAT_XRGB8888) means.
 Every drawing operation writes 0xFF to the unused X byte.
*>
module bt::gfx;

const int BYTES_PER_PIXEL = 4;
<* Upper bound per axis. *>
const int MAX_DIMENSION = 16384;
// Sizes are passed to wl_shm as int32: the largest framebuffer must fit.
$assert (long)MAX_DIMENSION * (long)MAX_DIMENSION * BYTES_PER_PIXEL <= int::max;
<* Rows start on cache-line boundaries so that vector kernels rarely split lines. *>
const int STRIDE_ALIGNMENT = 64;

excuse INVALID_DIMENSIONS, BUFFER_TOO_SMALL;

struct Framebuffer
{
	uint* pixels;
	int width;
	int height;
	<* Distance between rows in bytes. Always a multiple of BYTES_PER_PIXEL. *>
	int stride;
}

struct Layout
{
	int stride;
	<* Bytes needed for all rows. *>
	int size;
}

<*
 Computes the stride and size for a framebuffer without overflowing.

 @return? INVALID_DIMENSIONS : "A dimension is not in 1..MAX_DIMENSION"
*>
fn Layout? layout_for(int width, int height)
{
	if (width < 1 || height < 1 || width > MAX_DIMENSION || height > MAX_DIMENSION) return INVALID_DIMENSIONS~;
	int stride = (width * BYTES_PER_PIXEL + STRIDE_ALIGNMENT - 1) & ~(STRIDE_ALIGNMENT - 1);
	return { stride, stride * height };
}

<*
 Wraps existing memory. The memory stays owned by the caller and must outlive the view.

 @return? INVALID_DIMENSIONS : "Bad width, height or stride, or misaligned memory"
 @return? BUFFER_TOO_SMALL : "The memory does not cover the last pixel"
*>
fn Framebuffer? wrap(char[] memory, int width, int height, int stride)
{
	if (width < 1 || height < 1 || width > MAX_DIMENSION || height > MAX_DIMENSION) return INVALID_DIMENSIONS~;
	if (stride < width * BYTES_PER_PIXEL || stride % BYTES_PER_PIXEL != 0) return INVALID_DIMENSIONS~;
	if ((uptr)memory.ptr % BYTES_PER_PIXEL != 0) return INVALID_DIMENSIONS~;
	long needed = (long)stride * (long)(height - 1) + (long)width * BYTES_PER_PIXEL;
	if ((long)memory.len < needed) return BUFFER_TOO_SMALL~;
	return { .pixels = (uint*)memory.ptr, .width = width, .height = height, .stride = stride };
}

<* @require y >= 0 && y < self.height *>
fn uint[] Framebuffer.row(&self, int y)
{
	return ((uint*)((char*)self.pixels + (sz)y * (sz)self.stride))[:self.width];
}

<* @require x >= 0 && x < self.width, y >= 0 && y < self.height *>
fn uint Framebuffer.get(&self, int x, int y) => self.row(y)[x];
