<*
 Storage for the cells of one screen and the history above it.

 All lines live in a ring. Scrolling the whole screen only advances the position of its first
 row, and the line that falls out of the history is reused at the bottom.
*>
module bt::term;
import std::math;

const uint COLOR_DEFAULT = 0;
<* Combined with an index into the palette of 256 colors. *>
const uint COLOR_INDEXED = 1 << 24;
<* Combined with 0xRRGGBB. *>
const uint COLOR_RGB     = 2 << 24;

const uint BOLD      = 1 << 0;
const uint DIM       = 1 << 1;
const uint ITALIC    = 1 << 2;
const uint UNDERLINE = 1 << 3;
const uint REVERSE   = 1 << 4;
const uint HIDDEN    = 1 << 5;
const uint STRIKE    = 1 << 6;
<* First and second cell of a character that is two cells wide. *>
const uint WIDE      = 1 << 8;
const uint WIDE_TAIL = 1 << 9;
<* Unused cell at the end of a row, because the next character is wide and did not fit. *>
const uint FILLER    = 1 << 10;
<* How a cell with UNDERLINE is underlined, a single line if there is nothing else. *>
const uint UNDERLINE_STYLE_SHIFT = 11;
const uint UNDERLINE_STYLE  = 7 << UNDERLINE_STYLE_SHIFT;
const uint UNDERLINE_DOUBLE = 1 << UNDERLINE_STYLE_SHIFT;
const uint UNDERLINE_CURLY  = 2 << UNDERLINE_STYLE_SHIFT;
const uint UNDERLINE_DOTTED = 3 << UNDERLINE_STYLE_SHIFT;
const uint UNDERLINE_DASHED = 4 << UNDERLINE_STYLE_SHIFT;

struct Cell
{
	<* 0 for a cell that was never written or was erased. With CLUSTER set, see clusters.c3. *>
	uint codepoint;
	uint foreground;
	uint background;
	uint flags;
}
$assert Cell::size == 16;

struct Line
{
	Cell[] cells;
	<*
	 Cells from here on are blank, whatever is in the memory. Most lines are short, and this saves
	 reading and clearing the rest of them. Use at() to read cells that may be beyond.
	*>
	int used;
	<* The text continues in the next line without a line break. *>
	bool wrapped;
}

struct Grid
{
	int columns;
	int rows;
	<* Maximum number of lines kept above the screen. *>
	sz limit;
	<* Lines above the screen at the moment. *>
	sz history;
	<* Lines that ever moved from the screen to the history. `pushed + y` identifies a line for good. *>
	sz pushed;
	Line[] ring;
	<* Position of the top row of the screen in `ring`. *>
	sz first;
}

<* @require columns > 0 && rows > 0 && limit >= 0 *>
fn void Grid.init(&self, int columns, int rows, sz limit)
{
	*self = {
		.columns = columns,
		.rows = rows,
		.limit = limit,
		.ring = mem::new_array(Line, rows + limit),
	};
	for (int y = 0; y < rows; y++) self.clear_line(y, {});
}

fn void Grid.free(&self)
{
	foreach (&line : self.ring)
	{
		if (line.cells.len) mem::free(line.cells);
	}
	if (self.ring.len) mem::free(self.ring);
	*self = {};
}

<*
 Rows of the screen start at 0, lines of the history have negative numbers.
 @require y >= -self.history && y < self.rows
*>
fn Line* Grid.line(&self, sz y) @inline
{
	sz index = self.first + y;
	if (index < 0)
	{
		index += self.ring.len;
	}
	else if (index >= self.ring.len)
	{
		index -= self.ring.len;
	}
	return &self.ring[index];
}

<* @require y >= 0 && y < self.rows *>
fn void Grid.clear_line(&self, sz y, Cell blank)
{
	Line* line = self.line(y);
	if (line.cells.len != self.columns)
	{
		if (line.cells.len) mem::free(line.cells);
		line.cells = mem::alloc_array(Cell, self.columns);
		line.used = 0;
	}
	line.fill(0, self.columns, blank);
	line.wrapped = false;
}

fn Cell Line.at(&self, int x) @inline => x < self.used ? self.cells[x] : {};

<* Has to be called before the cells from `from` up to but excluding `to` are written. *>
fn void Line.reserve(&self, int from, int to) @inline
{
	for (int x = self.used; x < from; x++) self.cells[x] = {};
	if (to > self.used) self.used = to;
}

<* Sets the cells from `from` up to but excluding `to`. *>
fn void Line.fill(&self, int from, int to, Cell cell)
{
	if (cell.codepoint || cell.background || cell.flags || cell.foreground)
	{
		self.reserve(from, to);
		for (int x = from; x < to; x++) self.cells[x] = cell;
		return;
	}
	if (to >= self.used)
	{
		self.used = math::min(self.used, from);
		return;
	}
	for (int x = from; x < to; x++) self.cells[x] = {};
}

<* Moves the whole screen up by a row, into the history if there is one. *>
fn void Grid.push_line(&self, Cell blank) @inline
{
	self.first++;
	if (self.first == self.ring.len) self.first = 0;
	if (self.history < self.limit) self.history++;
	self.pushed++;
	self.clear_line((sz)self.rows - 1, blank);
}

<*
 Moves the rows from `top` to `bottom` up, or down if `count` is negative. Rows that leave this
 range are lost, new ones are blank.
 @require top >= 0 && top <= bottom && bottom < self.rows
*>
fn void Grid.rotate(&self, int top, int bottom, int count, Cell blank)
{
	int height = bottom - top + 1;
	int distance = math::min(count < 0 ? -count : count, height);
	for (int i = 0; i < distance; i++)
	{
		if (distance < height)
		{
			if (count > 0)
			{
				Line line = *self.line(top);
				for (int y = top; y < bottom; y++) *self.line(y) = *self.line((sz)y + 1);
				*self.line(bottom) = line;
			}
			else
			{
				Line line = *self.line(bottom);
				for (int y = bottom; y > top; y--) *self.line(y) = *self.line((sz)y - 1);
				*self.line(top) = line;
			}
		}
		// If everything leaves the range, the order of the lines does not matter.
		int cleared = distance == height ? top + i : count > 0 ? bottom : top;
		self.clear_line(cleared, blank);
	}
}

fn void Grid.clear_history(&self)
{
	self.history = 0;
}

// ---- Changing the size ----

struct Position
{
	int x;
	int y;
}

<* A cell that something is attached to. *>
struct Mark
{
	int x;
	<* Can also be outside of the text, before the history or below the screen. *>
	int y;
	int owner;
}

fn bool Mark.is_before(self, Mark other) => self.y != other.y ? self.y < other.y : self.x < other.x;

fn bool Cell.is_blank(&self) => !self.codepoint && !self.background && !(self.flags & (REVERSE | UNDERLINE | STRIKE | WIDE_TAIL));

<* Number of cells up to the last one that is not blank. *>
fn int Line.length(&self)
{
	sz length = self.used;
	while (length > 0 && self.cells[length - 1].is_blank()) length--;
	return (int)length;
}

<* Collects cells into rows of the new width. *>
struct Reflow @private
{
	Grid next;
	<* Finished rows. Only the latest `next.ring.len` still exist. *>
	sz written;
	Line* line;
	int filled;
}

fn void Reflow.begin_row(&self)
{
	self.line = &self.next.ring[self.written % self.next.ring.len];
	if (self.line.cells.len != self.next.columns)
	{
		if (self.line.cells.len) mem::free(self.line.cells);
		self.line.cells = mem::alloc_array(Cell, self.next.columns);
	}
	self.line.wrapped = false;
	self.filled = 0;
}

fn void Reflow.end_row(&self, bool wrapped)
{
	self.line.used = self.filled;
	self.line.wrapped = wrapped;
	self.written++;
}

fn void Reflow.add(&self, Cell cell)
{
	if (cell.flags & FILLER) return;
	int columns = self.next.columns;
	if (cell.flags & WIDE && columns == 1) cell = {};
	if (cell.flags & WIDE_TAIL && columns == 1) return;
	if (cell.flags & WIDE && self.filled == columns - 1) self.line.cells[self.filled++] = { .flags = FILLER };
	if (self.filled == columns)
	{
		self.end_row(true);
		self.begin_row();
	}
	self.line.cells[self.filled++] = cell;
}

<*
 Changes the size of the screen. Wrapped lines are joined and wrapped again at the new width,
 and `cursor` moves with the character it is on. So do the marks, which keep their distance to the end of the
 text if they are behind it.
 @param marks : "In the order of the text"
 @require columns > 0 && rows > 0
*>
fn void Grid.resize(&self, int columns, int rows, Position* cursor, Mark[] marks = {})
{
	// Blank rows below the cursor carry no information.
	int last = self.rows - 1;
	while (last > cursor.y && !self.line(last).length()) last--;
	bool was_full = last == self.rows - 1;

	Reflow flow;
	flow.next = {
		.columns = columns,
		.rows = rows,
		.limit = self.limit,
		.ring = mem::new_array(Line, rows + self.limit),
	};
	sz top;
	sz cursor_row;
	int cursor_x;
	bool continued = false;
	// Their rows are counted like `written` until the end.
	sz mark;
	for (; mark < marks.len && marks[mark].y < -self.history; mark++) marks[mark].y += (int)self.history;
	for (sz y = -self.history; y <= last; y++)
	{
		Line* line = self.line(y);
		if (!continued) flow.begin_row();
		if (y == 0) top = flow.written;
		bool has_cursor = y == cursor.y;

		if (columns == self.columns)
		{
			// Same width: take the row as it is.
			@swap(line.cells, flow.line.cells);
			if (has_cursor)
			{
				cursor_row = flow.written;
				cursor_x = cursor.x;
			}
			for (; mark < marks.len && marks[mark].y == y; mark++) marks[mark].y = (int)flow.written;
			flow.filled = line.used;
			flow.end_row(line.wrapped);
			continue;
		}

		int length = line.wrapped ? self.columns : line.length();
		if (has_cursor) length = math::max(length, cursor.x);
		for (int x = 0; x < length; x++)
		{
			if (has_cursor && x == cursor.x)
			{
				// The row of the next cell, which may be a new one.
				cursor_row = flow.filled == columns ? flow.written + 1 : flow.written;
				cursor_x = flow.filled == columns ? 0 : flow.filled;
			}
			for (; mark < marks.len && marks[mark].y == y && marks[mark].x == x; mark++)
			{
				bool full = flow.filled == columns;
				marks[mark].x = full ? 0 : flow.filled;
				marks[mark].y = (int)flow.written + (full ? 1 : 0);
			}
			flow.add(line.at(x));
		}
		for (; mark < marks.len && marks[mark].y == y; mark++)
		{
			marks[mark].x += flow.filled - length;
			marks[mark].y = (int)flow.written;
		}
		if (has_cursor && cursor.x >= length)
		{
			cursor_row = flow.written;
			cursor_x = math::min(flow.filled, columns - 1);
		}
		continued = line.wrapped && y < last;
		if (!continued) flow.end_row(false);
	}

	Grid* next = &flow.next;
	sz end = flow.written;
	foreach (&below : marks[mark..]) below.y += (int)end - last - 1;
	// Keep the same line at the top. If the screen was full keep it full, using the history.
	sz start = top;
	if (was_full) start = math::max(end - rows, (sz)0);
	if (end - start > rows) start = end - rows;
	start = math::clamp(start, cursor_row - rows + 1, cursor_row);

	next.first = start % next.ring.len;
	sz oldest = math::max(math::max(end, start + rows) - next.ring.len, (sz)0);
	next.history = math::max(start - oldest, (sz)0);
	next.pushed = next.history;
	for (sz y = math::max(end - start, (sz)0); y < rows; y++) next.clear_line(y, {});

	cursor.x = cursor_x;
	cursor.y = (int)(cursor_row - start);
	foreach (&moved : marks) moved.y -= (int)start;
	self.free();
	*self = flow.next;
}

<* Changes the size of a screen without history. Applications redraw it, so nothing is wrapped. *>
fn void Grid.crop(&self, int columns, int rows)
{
	Grid next;
	next.init(columns, rows, self.limit);
	for (int y = 0; y < math::min(rows, self.rows); y++)
	{
		int count = math::min(columns, self.columns);
		Line* source = self.line(y);
		Line* target = next.line(y);
		target.used = math::min(count, source.used);
		target.cells[:target.used] = source.cells[:target.used];
		if (target.at(count - 1).flags & WIDE) target.cells[count - 1] = {};
	}
	self.free();
	*self = next;
}
