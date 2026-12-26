<*
 Benchmarks of the pixel kernels. Methodology and results: docs/benchmarks.md.

 For every operation and size the implementations take turns, one sample each per round, so
 that frequency changes and background load affect all of them alike. Buffers are allocated and
 touched before anything is timed, and nothing is printed inside a timed region.
*>
module bench;
import std::io, std::time, std::math, std::os::posix;
import bt::gfx, bt::cpu, bt::stats;

const int ROUNDS = 101;
const int WARMUP_ROUNDS = 10;
<* Short operations are repeated until one sample takes about this long. *>
const long SAMPLE_NANOSECONDS = 250_000;

struct Size
{
	String name;
	int width;
	int height;
	<* Row length of the surrounding framebuffer, 0 for the width of the rectangle itself. *>
	int framebuffer_width;
}

const Size[*] SIZES = {
	{ "cell 10x20", 10, 20, 1920 },
	{ "640x480", 640, 480, 0 },
	{ "1280x720", 1280, 720, 0 },
	{ "1920x1080", 1920, 1080, 0 },
	{ "2560x1440", 2560, 1440, 0 },
};

<* Letters at 15 and 30 pixels. A mask of a whole framebuffer does not occur. *>
const Size[*] MASK_SIZES = {
	{ "cell 9x18", 9, 18, 1920 },
	{ "cell 18x36", 18, 36, 3840 },
};

enum Operation : (String title)
{
	FILL { "fill_rect" },
	BLEND { "blend_rect, alpha 0x80" },
	MASK { "blend_mask" },
}

struct Candidate
{
	KernelSet kernels;
	Operation operation;
	int repetitions;
	long[ROUNDS] samples;
}

fn int main()
{
	uint features = cpu::detect();
	io::printfn("cpu_features: avx2 %s", cpu::can_use_avx2(features) ? "usable" : "not usable");
	io::printfn("rounds: %d after %d warm-up rounds", ROUNDS, WARMUP_ROUNDS);
	foreach (operation : Operation::values)
	{
		io::printfn("\n%s", operation.title);
		io::printfn("%-12s %-6s %12s %8s %12s %10s %9s", "size", "path", "median us", "mad %", "p95 us", "GB/s", "vs c3");
		if (operation == MASK)
		{
			foreach (&size : MASK_SIZES) measure(size, operation, features);
			continue;
		}
		foreach (&size : SIZES) measure(size, operation, features);
	}
	return 0;
}

fn void measure(Size* size, Operation operation, uint features)
{
	Layout layout = gfx::layout_for(size.framebuffer_width ?: size.width, size.height)!!;
	void* memory = posix::mmap(null, (usz)layout.size, posix::PROT_READ | posix::PROT_WRITE, posix::MAP_PRIVATE | posix::MAP_ANONYMOUS, -1, 0);
	if (memory == posix::MAP_FAILED) abort("cannot allocate the framebuffer");
	defer posix::munmap(memory, (usz)layout.size);
	mem::set(memory, 0x40, layout.size);

	Candidate[CpuPath::len] candidates;
	sz count;
	foreach (path : CpuPath::values)
	{
		KernelSet? kernels = gfx::kernels_for(path, features);
		if (catch kernels) continue;
		Candidate* candidate = &candidates[count++];
		candidate.kernels = kernels;
		candidate.operation = operation;
		candidate.repetitions = 1;
		long single = math::max(sample(candidate, memory, size, layout.stride), 1L);
		candidate.repetitions = (int)math::clamp(SAMPLE_NANOSECONDS / single, 1L, 100_000L);
	}

	for (int round = -WARMUP_ROUNDS; round < ROUNDS; round++)
	{
		foreach (&candidate : candidates[:count])
		{
			long elapsed = sample(candidate, memory, size, layout.stride);
			if (round >= 0) candidate.samples[round] = elapsed;
		}
	}

	double reference;
	foreach (i, &candidate : candidates[:count])
	{
		Summary summary = stats::summarize(&candidate.samples);
		double median = (double)summary.median / candidate.repetitions;
		if (!i) reference = median;
		double bytes = (double)size.width * size.height * gfx::BYTES_PER_PIXEL;
		io::printfn("%-12s %-6s %12.3f %8.2f %12.3f %10.2f %8.2fx", size.name, candidate.kernels.name, median / 1000,
			100.0 * summary.mad / summary.median, (double)summary.p95 / candidate.repetitions / 1000, bytes / median, reference / median);
	}
}

<* Times `repetitions` calls. The kernel is only known at run time, so no call can be elided. *>
fn long sample(Candidate* candidate, void* memory, Size* size, int stride) @noinline
{
	if (candidate.operation == MASK) return sample_mask(candidate, memory, size, stride);
	RectKernel kernel = candidate.operation == BLEND ? candidate.kernels.blend_rect : candidate.kernels.fill_rect;
	kernel = @volatile_load(kernel);
	Clock start = clock::now();
	for (int i = 0; i < candidate.repetitions; i++)
	{
		kernel(memory, (usz)size.width, (usz)size.height, (usz)stride, 0x80FF8040 + (uint)(i & 0xF));
	}
	return (long)start.to_now();
}

<* A mask with soft edges and empty parts, like a letter. *>
char[36 * 36] mask;

fn long sample_mask(Candidate* candidate, void* memory, Size* size, int stride) @noinline
{
	if (!mask[3]) foreach (i, &c : mask) *c = i % 7 < 3 ? 0 : (char)(i * 37 % 256);
	MaskKernel kernel = @volatile_load(candidate.kernels.blend_mask);
	Clock start = clock::now();
	for (int i = 0; i < candidate.repetitions; i++)
	{
		kernel(memory, (usz)size.width, (usz)size.height, (usz)stride, 0xFF8040 + (uint)(i & 0xF), &mask, (usz)size.width);
	}
	return (long)start.to_now();
}
