<*
 Measures how fast rows of cells are drawn into memory, without a window: colors, shaping, glyph
 cache and pixels, but no Wayland. The screens are drawn completely, as after a change of all rows.

 usage: baremtty-bench-render [--path=c3|sse2|avx2] [WIDTHxHEIGHT[@SCALE]]...
*>
module bt::bench::render;
import std::io, std::time, std::sort;
import bt::app, bt::config, bt::cpu, bt::gfx, bt::platform, bt::term, bt::text;

const int WARMUP = 5;
const int ROUNDS = 101;

struct Screen
{
	String name;
	<* Writes the text of one row. *>
	WriteRow write;
}

alias WriteRow = fn void(DString* out, int row, int columns);

const Screen[*] SCREENS = {
	{ "empty", &write_nothing },
	{ "text", &write_text },
	{ "full", &write_full },
	{ "colored", &write_colored },
	{ "unicode", &write_unicode },
};

fn void write_nothing(DString* out, int row, int columns) {}

<* Half of the row has text, as in a shell. *>
fn void write_text(DString* out, int row, int columns)
{
	for (int x = 0; x < columns / 2; x++) out.append_char(x % 7 == 6 ? ' ' : (char)('a' + (x * 7 + row * 3) % 26));
}

fn void write_full(DString* out, int row, int columns)
{
	for (int x = 0; x < columns; x++) out.append_char((char)('!' + (x * 31 + row * 17) % 94));
}

<* Every word has other colors. *>
fn void write_colored(DString* out, int row, int columns)
{
	for (int x = 0; x < columns; x++)
	{
		if (x % 6 == 0) out.appendf("\e[38;5;%d;48;5;%dm", (x * 5 + row) % 256, (x + row * 11) % 256);
		out.append_char((char)('a' + (x + row) % 26));
	}
	out.append_string("\e[m");
}

fn void write_unicode(DString* out, int row, int columns)
{
	String[*] letters = { "ą", "ß", "б", "λ", "世", "한", "→", "│", "é", "😀" };
	int width;
	for (int i = row; width < columns - 2; i++)
	{
		String letter = letters[(sz)i * 7 % letters.len];
		out.append_string(letter);
		width += letter.len > 2 && letter != "→" && letter != "│" ? 2 : 1;
	}
}

fn int main(String[] args)
{
	uint features = cpu::detect();
	CpuPath path = cpu::can_use_avx2(features) ? AVX2 : SSE2;
	io::printfn("%-10s %-6s %-12s %10s %10s %10s %10s", "screen", "path", "size", "median ms", "p95 ms", "cells", "ns/cell");
	String[] sizes = {};
	foreach (i, arg : args[1..])
	{
		if (arg.starts_with("--path="))
		{
			foreach (p : CpuPath::values) if (p.label == arg[7..]) path = p;
			continue;
		}
		sizes = args[1 + i..];
		break;
	}
	KernelSet kernels = gfx::kernels_for(path, features)!!;
	foreach (size : sizes.len ? sizes : { "1920x1200" }) measure(size, kernels);
	text::shut_down();
	return 0;
}

fn void measure(String size, KernelSet kernels) => @pool()
{
	int scale = 1;
	String pixels = size;
	if (try at = size.index_of_char('@'))
	{
		scale = size[at + 1..].to_int()!!;
		pixels = size[:at];
	}
	sz cross = pixels.index_of_char('x')!!;
	int width = pixels[:cross].to_int()!!;
	int height = pixels[cross + 1..].to_int()!!;

	Config config = config::defaults();
	Problems problems;
	View view = { .kernels = kernels };
	view.load_fonts("", &config, &problems)!!;
	defer view.free();
	FrameInfo info = { .width = width / scale, .height = height / scale, .scale = platform::whole_scale(scale), .decorated = true };
	view.layout(&info)!!;
	Place* place = &view.whole;

	uint[] memory = mem::new_array(uint, (sz)width * height);
	defer mem::free(memory);
	Framebuffer target = { memory.ptr, width, height, width * 4 };
	CursorLook cursor;

	foreach (&screen : SCREENS)
	{
		Terminal terminal;
		terminal.init(place.columns, place.rows, 0);
		defer terminal.free();
		DString out;
		out.init(mem);
		defer out.free();
		for (int row = 0; row < place.rows; row++)
		{
			out.appendf("\e[%dH", row + 1);
			screen.write(&out, row, place.columns);
		}
		terminal.feed(out.str_view());

		long[ROUNDS] times;
		for (int round = -WARMUP; round < ROUNDS; round++)
		{
			Clock start = clock::now();
			for (int row = 0; row < place.rows; row++) view.draw_row(&target, place, &terminal, row, &cursor);
			if (round >= 0) times[round] = (long)start.to_now();
		}
		sort::quicksort(&times);
		int cells = place.columns * place.rows;
		io::printfn("%-10s %-6s %-12s %10.3f %10.3f %10d %10.1f", screen.name, kernels.name, size, times[ROUNDS / 2] / 1e6,
			times[ROUNDS * 95 / 100] / 1e6, cells, (double)times[ROUNDS / 2] / cells);
	}
}
