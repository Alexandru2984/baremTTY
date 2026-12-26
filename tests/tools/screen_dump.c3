<*
 Interprets terminal output from standard input and prints the resulting screen as text, one row
 per line, followed by the position of the cursor. Used by tests/integration/compare_tmux.py.

 usage: screen_dump <columns> <rows>
*>
module screen_dump;
import std::io;
import bt::term;

fn int main(String[] args)
{
	Terminal terminal;
	terminal.init(args[1].to_int()!!, args[2].to_int()!!, 1000);
	defer terminal.free();
	char[4096] buffer;
	while (try count = io::stdin().read(&buffer))
	{
		if (!count) break;
		terminal.feed(buffer[:count]);
	}
	for (int y = 0; y < terminal.rows; y++)
	{
		for (int x = 0; x < terminal.columns; x++)
		{
			Cell cell = terminal.grid.line(y).at(x);
			if (cell.flags & (term::WIDE_TAIL | term::FILLER)) continue;
			uint[1] single;
			uint[] text = terminal.text_of(cell, &single);
			if (!text.len) io::print(" ");
			foreach (c : text) io::printf("%c", c);
		}
		io::printn();
	}
	io::printfn("%d,%d", terminal.cursor.x, terminal.cursor.y);
	return 0;
}
