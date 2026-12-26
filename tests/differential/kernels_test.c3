<*
 Runs every assembly kernel against its C3 reference on identical input and requires bitwise
 identical memory afterwards, including row padding. Buffers end or begin at guard pages.
*>
module bt::tests::kernels @private;
import std::io;
import bt::gfx @public, bt::cpu, bt::tests::guarded;

const ulong SEED = 0x62617265_6D545459; // "baremTTY"
const uint[*] ALPHAS = { 0, 1, 2, 127, 128, 254, 255 };

struct Pair
{
	String name;
	RectKernel reference;
	RectKernel optimized;
	bool blends;
}

<* The kernels this machine can run. AVX2 is reported as skipped where it is missing. *>
fn Pair[] pairs(Pair[4]* storage)
{
	(*storage)[0] = { "fill sse2", &gfx::reference_fill_rect, &gfx::bt_fill_rect_sse2, false };
	(*storage)[1] = { "blend sse2", &gfx::reference_blend_rect, &gfx::bt_blend_rect_sse2, true };
	if (!cpu::can_use_avx2(cpu::detect()))
	{
		io::eprintn("SKIPPED: this machine cannot run the AVX2 kernels");
		return (*storage)[:2];
	}
	(*storage)[2] = { "fill avx2", &gfx::reference_fill_rect, &gfx::bt_fill_rect_avx2, false };
	(*storage)[3] = { "blend avx2", &gfx::reference_blend_rect, &gfx::bt_blend_rect_avx2, true };
	return (*storage)[..];
}

struct Workspace
{
	GuardedBuffer expected;
	GuardedBuffer actual;
	Random random;
}

fn void Workspace.init(&self, sz pages)
{
	self.expected = guarded::allocate(pages);
	self.actual = guarded::allocate(pages);
	self.random = { SEED };
}

fn void Workspace.free(&self)
{
	self.expected.free();
	self.actual.free();
}

<*
 With `at_end` the last pixel lies right before the trailing guard page, otherwise the first
 one lies right after the leading guard page. `offset` moves the rectangle away from that page
 by some pixels to vary the alignment.
*>
fn void Workspace.compare(&self, Pair* pair, sz width, sz height, sz stride_pixels, bool at_end, sz offset, uint color)
{
	uint[] expected = ((uint*)self.expected.bytes.ptr)[:self.expected.bytes.len / 4];
	uint[] actual = ((uint*)self.actual.bytes.ptr)[:self.actual.bytes.len / 4];

	sz used = height && width ? (height - 1) * stride_pixels + width : 0;
	assert(used + offset <= expected.len);
	sz start = at_end ? expected.len - used - offset : offset;

	// Surround the rectangle with random data as well, up to 64 pixels on both sides.
	sz from = start > 64 ? start - 64 : 0;
	sz until = start + used + 64 < expected.len ? start + used + 64 : expected.len;
	uint[] expected_window = expected[from : until - from];
	uint[] actual_window = actual[from : until - from];
	self.random.fill(expected_window);
	actual_window[..] = expected_window[..];

	pair.reference(expected.ptr + start, (usz)width, (usz)height, (usz)stride_pixels * 4, color);
	pair.optimized(actual.ptr + start, (usz)width, (usz)height, (usz)stride_pixels * 4, color);
	foreach (i, value : expected_window)
	{
		assert(value == actual_window[i], "%s: %dx%d stride %d offset %d at_end %s color %08x: pixel %d is %08x, expected %08x",
		       pair.name, width, height, stride_pixels, offset, at_end, color, from + i - start, actual_window[i], value);
	}
}

fn uint Workspace.color(&self, sz round)
{
	uint random = (uint)self.random.next();
	if (round % 2) return random;
	return (random & 0xFFFFFF) | (ALPHAS[(round / 2) % ALPHAS.len] << 24);
}

module bt::tests::kernels @test;
import std::core::test;
import bt::gfx @public, bt::cpu, bt::tests::guarded, bt::tests::abi;

<* Every width around the vector sizes, all alignments, tight and padded rows, both guard pages. *>
fn void small_rectangles()
{
	Pair[4] storage;
	Workspace w;
	w.init(2);
	defer w.free();
	sz[*] heights = { 0, 1, 2, 5 };
	sz[*] paddings = { 0, 1, 7 };
	foreach (&pair : pairs(&storage))
	{
		sz round;
		for (sz width = 0; width <= 67; width++)
		{
			foreach (height : heights) foreach (padding : paddings) for (sz offset = 0; offset < 8; offset++)
			{
				w.compare(pair, width, height, width + padding, true, offset, w.color(round));
				w.compare(pair, width, height, width + padding, false, offset, w.color(round));
				round++;
			}
		}
	}
}

fn void random_shapes()
{
	Pair[4] storage;
	Workspace w;
	w.init(64);
	defer w.free();
	foreach (&pair : pairs(&storage))
	{
		for (sz round = 0; round < 400; round++)
		{
			sz width = 1 + (sz)(w.random.next() % 300);
			sz height = 1 + (sz)(w.random.next() % 100);
			sz stride = width + (sz)(w.random.next() % 40);
			w.compare(pair, width, height, stride, round % 2 == 0, (sz)(w.random.next() % 16), w.color(round));
		}
	}
}

fn void framebuffer_sized_rectangles()
{
	Pair[4] storage;
	Workspace w;
	w.init(4000);
	defer w.free();
	foreach (&pair : pairs(&storage))
	{
		w.compare(pair, 1920, 1080, 1920, true, 0, 0x80FF8040);
		w.compare(pair, 2559, 1439, 2571, true, 3, 0x33102030);
	}
}

<*
 All 2^24 combinations of alpha, source and destination value. Channels are computed
 independently, so covering one value per channel at a time covers the arithmetic completely.
*>
fn void blend_arithmetic_is_exhaustively_identical()
{
	Pair[4] storage;
	uint[256] destination;
	foreach (i, &pixel : destination) *pixel = (uint)i << 16 | (uint)(255 - i) << 8 | (uint)(i ^ 0x55);
	foreach (&pair : pairs(&storage))
	{
		if (!pair.blends) continue;
		for (uint alpha = 0; alpha < 256; alpha++) for (uint source = 0; source < 256; source++)
		{
			uint argb = alpha << 24 | source << 16 | source << 8 | source;
			uint[256] expected = destination;
			uint[256] actual = destination;
			pair.reference(&expected, 256, 1, 1024, argb);
			pair.optimized(&actual, 256, 1, 1024, argb);
			assert(expected == actual, "%s differs for %08x", pair.name, argb);
		}
	}
}

fn void kernels_follow_the_abi()
{
	Pair[4] storage;
	uint[40 * 3] pixels;
	foreach (&pair : pairs(&storage))
	{
		// Widths select every tail path; zero sizes take the early exit.
		for (usz width = 0; width <= 40; width++)
		{
			test::eq(abi::probe((void*)pair.optimized, &pixels, width, 3, 160, 0x80123456), 0U);
			test::eq(abi::probe((void*)pair.optimized, &pixels, width, 0, 160, 0x80123456), 0U);
		}
	}
}

fn void dispatch_follows_cpu_features()
{
	const uint FULL = cpu::FEATURE_AVX | cpu::FEATURE_AVX2 | cpu::FEATURE_YMM_STATE;
	test::eq(gfx::best_path(FULL), CpuPath.AVX2);
	test::eq(gfx::best_path(FULL & ~cpu::FEATURE_YMM_STATE), CpuPath.SSE2);
	test::eq(gfx::best_path(0), CpuPath.SSE2);

	test::@error(gfx::kernels_for(AVX2, 0), gfx::UNSUPPORTED_CPU_PATH);
	test::eq((void*)gfx::kernels_for(AVX2, FULL)!!.fill_rect, (void*)&gfx::bt_fill_rect_avx2);
	test::eq((void*)gfx::kernels_for(SSE2, 0)!!.blend_rect, (void*)&gfx::bt_blend_rect_sse2);
	test::eq((void*)gfx::kernels_for(C3, 0)!!.fill_rect, (void*)&gfx::reference_fill_rect);
}
