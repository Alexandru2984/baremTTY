<* Helpers to feed a terminal and compare its screen with plain text. *>
module bt::tests::screen;
import std::io;
import bt::term;

<* The rows from `from` on, without blank ends, separated by '|'. Blank rows at the end are left out. *>
fn String text(Terminal* terminal, sz from = 0) => @pool()
{
	DString out;
	out.init(tmem);
	sz blank_rows;
	for (sz y = from; y < terminal.rows; y++)
	{
		Line* line = terminal.grid.line(y);
		int length = line.length();
		if (!length)
		{
			blank_rows++;
			continue;
		}
		for (sz i = 0; i < blank_rows; i++) out.append_char('|');
		blank_rows = 1;
		foreach (&cell : line.cells[:length])
		{
			if (cell.flags & (term::WIDE_TAIL | term::FILLER)) continue;
			out.append_char32(cell.codepoint ?: ' ');
		}
	}
	return out.str_view().copy(mem);
}

fn void expect(Terminal* terminal, String expected, sz from = 0, String file = $$FILE, int line = $$LINE)
{
	String actual = text(terminal, from);
	defer actual.free(mem);
	assert(actual == expected, "%s:%d: screen is '%s' instead of '%s'", file, line, actual, expected);
}

<* Structural properties that have to hold after any input. *>
fn void check_invariants(Terminal* terminal)
{
	Cursor* cursor = &terminal.cursor;
	assert(cursor.x >= 0 && cursor.x < terminal.columns && cursor.y >= 0 && cursor.y < terminal.rows, "cursor");
	assert(terminal.top >= 0 && terminal.top <= terminal.bottom && terminal.bottom < terminal.rows, "region");
	assert(!cursor.wrap_pending || cursor.x == terminal.columns - 1, "pending wrap at %d", cursor.x);
	assert(terminal.view >= 0 && terminal.view <= terminal.grid.history, "view");
	for (sz y = -terminal.grid.history; y < terminal.rows; y++)
	{
		Line* line = terminal.grid.line(y);
		assert(line.cells.len == terminal.columns, "row %d has %d cells", y, line.cells.len);
		foreach (x, &cell : line.cells)
		{
			bool tail_follows = x + 1 < line.cells.len && line.cells[x + 1].flags & term::WIDE_TAIL != 0;
			bool wide = cell.flags & term::WIDE != 0;
			assert(wide == tail_follows, "half of a wide character at %d,%d", x, y);
		}
	}
}
