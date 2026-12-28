<* Helpers to feed a terminal and compare its screen with plain text. *>
module bt::tests::screen;
import std::io, std::math, std::collections::list;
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
			uint[1] single;
			uint[] characters = terminal.text_of(*cell, &single);
			if (!characters.len) out.append_char(' ');
			foreach (c : characters) out.append_char32(c);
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

<* Except for the text, because clusters may have different numbers. *>
fn bool same_cell(Cell a, Cell b)
{
	return !a.codepoint == !b.codepoint && a.foreground == b.foreground && a.background == b.background && a.flags == b.flags;
}

<* Compares characters, colors and styles, including the history. *>
fn void expect_same_cells(Terminal* left, Terminal* right)
{
	assert(left.grid.history == right.grid.history, "%d and %d lines of history", left.grid.history, right.grid.history);
	for (sz y = -left.grid.history; y < left.rows; y++)
	{
		Line* a = left.grid.line(y);
		Line* b = right.grid.line(y);
		assert(a.wrapped == b.wrapped, "row %d is wrapped only once", y);
		for (int x = 0; x < left.columns; x++) assert(same_cell(a.at(x), b.at(x)), "different cells at %d,%d", x, y);
	}
}

<* Compares the characters, whatever the numbers of their clusters are. *>
fn void expect_same_text(Terminal* left, Terminal* right)
{
	String a = text(left, -left.grid.history);
	String b = text(right, -right.grid.history);
	defer a.free(mem);
	defer b.free(mem);
	assert(a == b, "'%s' instead of '%s'", b, a);
}

<* Structural properties that have to hold after any input. *>
fn void check_invariants(Terminal* terminal)
{
	Cursor* cursor = &terminal.cursor;
	assert(cursor.x >= 0 && cursor.x < terminal.columns && cursor.y >= 0 && cursor.y < terminal.rows, "cursor");
	assert(terminal.top >= 0 && terminal.top <= terminal.bottom && terminal.bottom < terminal.rows, "region");
	assert(!cursor.wrap_pending || cursor.x == terminal.columns - 1, "pending wrap at %d", cursor.x);
	assert(terminal.view >= 0 && terminal.view <= terminal.grid.history, "view");
	assert(terminal.grid.store.count() == terminal.grid.history, "%d lines in the store and %d in the history", terminal.grid.store.count(), terminal.grid.history);
	for (sz y = -terminal.grid.history; y < terminal.rows; y++)
	{
		Line* line = terminal.grid.line(y);
		assert(line.cells.len == (y < 0 ? line.used : terminal.columns), "row %d has %d cells", y, line.cells.len);
		assert(line.used >= 0 && line.used <= terminal.columns, "%d used cells", line.used);
		for (int x = 0; x < terminal.columns; x++)
		{
			Cell cell = line.at(x);
			bool tail_follows = x + 1 < terminal.columns && line.at(x + 1).flags & term::WIDE_TAIL != 0;
			bool wide = cell.flags & term::WIDE != 0;
			assert(wide == tail_follows, "half of a wide character at %d,%d", x, y);
			if (!(cell.codepoint & term::CLUSTER)) continue;
			uint number = cell.codepoint & ~term::CLUSTER;
			assert(number < terminal.clusters.entries.len && terminal.clusters.entries[number].text.len > 1, "dangling cluster at %d,%d", x, y);
		}
	}
}

<* What has to hold for the images of a terminal at any time. *>
fn void check_images(Terminal* terminal)
{
	ImageStore* store = &terminal.images;
	sz bytes;
	sz placements;
	foreach (image : store.images)
	{
		bytes += image.bitmap.bytes();
		placements += image.placements;
	}
	assert(store.bytes == bytes && bytes <= store.max_bytes, "%d bytes instead of %d", store.bytes, bytes);
	assert(store.placements.len() == placements, "%d placements instead of %d", store.placements.len(), placements);
	int virtual_count;
	foreach (i, &placement : store.placements)
	{
		if (placement.virtual) virtual_count++;
		assert(terminal.images.has(placement.image.serial), "placement %d has no image", i);
		assert(!i || store.placements[i - 1].z <= placement.z, "placement %d is out of order", i);
		Extent extent = terminal.extent_of(placement);
		assert(extent.width > 0 && extent.height > 0 && extent.columns > 0 && extent.rows > 0, "placement %d covers nothing", i);
		if (placement.virtual || placement.image.alternate) continue;
		sz last = placement.line + math::min(extent.rows, placement.end_row) - 1;
		assert(last >= terminal.primary.pushed - terminal.primary.history, "placement %d is on forgotten lines", i);
		assert(last >= store.first_end, "placement %d ends early", i);
	}
	assert(store.virtual_count == virtual_count, "%d virtual placements instead of %d", store.virtual_count, virtual_count);
}
