<*
 Measures how fast the terminal interprets output, without a pseudoterminal or a window.

 usage: baremtty-bench-parser [--columns=N] [--rows=N] FILE...
*>
module bt::bench::parser;
import std::math, std::io, std::io::file, std::time, std::sort;
import bt::term;

const int REPETITIONS = 9;
<* What the terminal reads at once. *>
const sz CHUNK = 65536;

fn int main(String[] args)
{
	int columns = 210;
	int rows = 65;
	io::printfn("%-14s %10s %10s", "", "MB/s", "best");
	foreach (arg : args[1..])
	{
		if (arg.starts_with("--columns=")) { columns = arg[10..].to_int()!!; continue; }
		if (arg.starts_with("--rows=")) { rows = arg[7..].to_int()!!; continue; }
		char[] data = file::load(mem, arg)!!;
		defer mem::free(data);
		Terminal terminal;
		terminal.init(columns, rows, 10_000);
		defer terminal.free();
		long[REPETITIONS] times;
		// The first run fills the history and is not counted.
		for (int run = -1; run < REPETITIONS; run++)
		{
			Clock start = clock::now();
			for (sz i = 0; i < data.len; i += CHUNK) terminal.feed(data[i:math::min(CHUNK, data.len - i)]);
			if (run >= 0) times[run] = (long)start.to_now();
			terminal.reply.clear();
		}
		sort::quicksort(&times);
		String name = arg;
		if (try slash = arg.rindex_of_char('/')) name = arg[slash + 1..];
		io::printfn("%-14s %10.0f %10.0f", name, data.len * 1000.0 / times[REPETITIONS / 2], data.len * 1000.0 / times[0]);
	}
	return 0;
}
