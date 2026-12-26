<*
 A terminal compatible with the commonly used parts of xterm: its screen, cursor and modes, and
 the effects of control sequences on them. It performs no input or output. Answers to the
 program are collected in `reply`, everything else is read by the application.
*>
module bt::term;
import std::math;

const uint REPLACEMENT @private = 0xFFFD;
const sz MAX_TITLE @private = 256;

struct Cursor
{
	int x;
	int y;
	<* The last column was written. The next character goes to the following row. *>
	bool wrap_pending;
	<* Attributes for new text, with an empty character. *>
	Cell pen;
	<* Rows are counted from the top of the scrolling region. *>
	bool origin;
	<* Whether G0 and G1 are the line drawing characters, and which of the two is in use. *>
	bool[2] graphics;
	int charset;
}

enum CursorShape
{
	BLOCK,
	UNDERLINE,
	BAR,
}

enum MouseMode
{
	OFF,
	<* Buttons are reported when they are pressed and released. *>
	BUTTONS,
	<* Also movements while a button is held. *>
	DRAG,
	<* Also all other movements. *>
	MOTION,
}

struct Modes
{
	bool application_cursor;
	bool application_keypad;
	bool reverse_screen;
	bool no_autowrap;
	bool hide_cursor;
	bool insert;
	bool newline;
	bool bracketed_paste;
	bool focus_events;
	bool sgr_mouse;
	bool no_alternate_scroll;
	<* The program is in the middle of a frame that should not be shown yet. *>
	bool synchronized;
	MouseMode mouse;
}

struct Terminal
{
	int columns;
	int rows;
	Grid primary;
	Grid alternate;
	<* The one of the two that is shown. *>
	Grid* grid;

	Cursor cursor;
	<* Saved by DECSC, separately for both screens. *>
	Cursor[2] saved;
	CursorShape cursor_shape;
	<* Scrolling region, both included. *>
	int top;
	int bottom;
	bool[] tabs;
	Modes modes;
	Palette palette;
	Parser parser;
	<* The latest character, for REP. *>
	uint last_printed;

	char[MAX_TITLE] title_buffer;
	sz title_length;
	bool title_changed;
	<* To be written to the program. *>
	DString reply;

	<* Lines of the history that are scrolled into view, 0 at the end. *>
	sz view;
	Selection selection;

	<*
	 Changes are recorded as the number of the frame that has to show them. drawn() starts the
	 next frame. A buffer last drawn in frame n lacks all rows changed in a later one.
	*>
	ulong frame;
	ulong all_changed;
	ulong[] row_changed;
}

<* @require columns > 0 && rows > 0 *>
fn void Terminal.init(&self, int columns, int rows, sz history)
{
	load_width_table();
	*self = { .columns = columns, .rows = rows, .bottom = rows - 1, .frame = 1, .all_changed = 1 };
	self.primary.init(columns, rows, history);
	self.alternate.init(columns, rows, 0);
	self.grid = &self.primary;
	self.tabs = mem::new_array(bool, columns);
	self.reset_tabs();
	self.row_changed = mem::new_array(ulong, rows);
	self.palette.reset();
	self.reply.init(mem);
}

fn void Terminal.free(&self)
{
	self.primary.free();
	self.alternate.free();
	mem::free(self.tabs);
	mem::free(self.row_changed);
	self.reply.free();
	*self = {};
}

fn bool Terminal.in_alternate(&self) => self.grid == &self.alternate;
fn String Terminal.title(&self) => (String)self.title_buffer[:self.title_length];

<* @require columns > 0 && rows > 0 *>
fn void Terminal.resize(&self, int columns, int rows)
{
	if (columns == self.columns && rows == self.rows) return;
	// While the other screen is shown, the position in the primary one is the saved one.
	bool alternate = self.in_alternate();
	Cursor* primary_cursor = alternate ? &self.saved[0] : &self.cursor;
	Position position = { math::min(primary_cursor.x, self.columns - 1), math::min(primary_cursor.y, self.rows - 1) };
	self.primary.resize(columns, rows, &position);
	self.alternate.crop(columns, rows);
	primary_cursor.x = position.x;
	primary_cursor.y = position.y;

	self.columns = columns;
	self.rows = rows;
	self.top = 0;
	self.bottom = rows - 1;
	mem::free(self.tabs);
	self.tabs = mem::new_array(bool, columns);
	self.reset_tabs();
	mem::free(self.row_changed);
	self.row_changed = mem::new_array(ulong, rows);

	Cursor*[*] cursors = { &self.cursor, &self.saved[0], &self.saved[1] };
	foreach (cursor : cursors)
	{
		cursor.x = math::min(cursor.x, columns - 1);
		cursor.y = math::min(cursor.y, rows - 1);
		cursor.wrap_pending = false;
	}
	self.view = 0;
	self.selection = {};
	self.touch_all();
}

fn void Terminal.reset_tabs(&self)
{
	foreach (i, &tab : self.tabs) *tab = i % 8 == 0;
}

<* RIS: back to the state after init(), except for the history. *>
fn void Terminal.reset(&self)
{
	self.set_alternate(false);
	self.cursor = {};
	self.saved = {};
	self.modes = {};
	self.cursor_shape = BLOCK;
	self.top = 0;
	self.bottom = self.rows - 1;
	self.reset_tabs();
	self.palette.reset();
	self.erase_rows(0, self.rows - 1);
}

// ---- Damage ----

fn void Terminal.touch(&self, int row) @inline
{
	self.row_changed[row] = self.frame;
	if (self.selection.active) self.selection_overwritten(row);
}

<* The row has to be drawn again, although its text is the same. *>
fn void Terminal.refresh_row(&self, int row)
{
	if (row < self.rows) self.row_changed[row] = self.frame;
}

fn void Terminal.touch_all(&self) @inline
{
	self.all_changed = self.frame;
}

<* Whether a buffer that was last drawn in `frame` lacks a change of this row. *>
fn bool Terminal.changed_since(&self, int row, ulong frame) => self.all_changed > frame || self.row_changed[row] > frame;

<* Everything so far was drawn. Returns the number of that frame. *>
fn ulong Terminal.drawn(&self) => self.frame++;

// ---- Text ----

fn Cell Terminal.blank(&self) @inline => { .background = self.cursor.pen.background };

<* Overwriting one half of a wide character removes the other one as well. *>
fn void Terminal.split_wide(&self, Line* line, int from, int to) @inline
{
	if (from < line.used && line.cells[from].flags & WIDE_TAIL && from > 0) line.cells[from - 1] = {};
	if (to < line.used && line.cells[to].flags & WIDE_TAIL) line.cells[to] = {};
}

fn void Terminal.wrap(&self) @inline
{
	self.grid.line(self.cursor.y).wrapped = true;
	self.cursor.x = 0;
	self.linefeed();
}

<*
 Prints the plain text at the start of `data` and returns its length. Stops at control characters
 and at anything unusual, such as malformed or incomplete characters, which step() takes care of.
*>
fn sz Terminal.print_text(&self, char[] data)
{
	Cursor* cursor = &self.cursor;
	if (self.modes.insert || self.modes.no_autowrap || cursor.graphics[cursor.charset]) return 0;
	sz position;
	while (position < data.len)
	{
		sz length = printable_length(data[position..]);
		if (length)
		{
			self.print_ascii(data[position:length]);
		}
		else
		{
			length = self.print_multibyte(data[position..]);
			if (!length) break;
		}
		position += length;
	}
	return position;
}

<* Prints characters from ' ' to '~'. *>
fn void Terminal.print_ascii(&self, char[] text)
{
	Cursor* cursor = &self.cursor;
	self.last_printed = text[text.len - 1];
	while (text.len)
	{
		if (cursor.wrap_pending) self.wrap();
		int count = (int)math::min(text.len, (sz)(self.columns - cursor.x));
		Line* line = self.grid.line(cursor.y);
		self.split_wide(line, cursor.x, cursor.x + count);
		line.reserve(cursor.x, cursor.x + count);
		Cell cell = cursor.pen;
		Cell* target = &line.cells[cursor.x];
		char* source = text.ptr;
		for (int i = 0; i < count; i++)
		{
			cell.codepoint = source[i];
			target[i] = cell;
		}
		self.touch(cursor.y);
		cursor.x += count;
		if (cursor.x == self.columns)
		{
			cursor.x--;
			cursor.wrap_pending = true;
		}
		text = text[count..];
	}
}

<* Prints characters of more than one byte, up to the first other one or the end of the row. *>
fn sz Terminal.print_multibyte(&self, char[] data)
{
	Cursor* cursor = &self.cursor;
	uint codepoint;
	int size = decode(data, &codepoint);
	if (!size) return 0;
	if (cursor.wrap_pending)
	{
		if (!char_width(codepoint)) return size;
		self.wrap();
	}
	int columns = self.columns;
	int x = cursor.x;
	Line* line = self.grid.line(cursor.y);
	Cell* cells = line.cells.ptr;
	Cell pen = cursor.pen;
	sz position;
	uint printed;
	self.touch(cursor.y);
	do
	{
		int width = char_width(codepoint);
		if (width)
		{
			if (x + width > columns) break;
			self.split_wide(line, x, x + width);
			line.reserve(x, x + width);
			pen.codepoint = codepoint;
			cells[x] = pen;
			if (width == 2)
			{
				cells[x].flags |= WIDE;
				pen.codepoint = 0;
				cells[x + 1] = pen;
				cells[x + 1].flags |= WIDE_TAIL;
			}
			x += width;
			printed = codepoint;
		}
		position += size;
		if (x == columns) break;
		size = decode(data[position..], &codepoint);
	}
	while (size);

	if (printed) self.last_printed = printed;
	cursor.x = x;
	if (x == columns)
	{
		cursor.x--;
		cursor.wrap_pending = true;
	}
	if (!position)
	{
		// A wide character that does not fit into the last column.
		self.print(codepoint);
		return size;
	}
	return position;
}

fn void Terminal.print(&self, uint codepoint)
{
	Cursor* cursor = &self.cursor;
	if (cursor.graphics[cursor.charset] && codepoint >= '_' && codepoint <= '~') codepoint = LINE_DRAWING[codepoint - '_'];
	int width = char_width(codepoint);
	// Combining characters are not supported yet.
	if (!width) return;
	if (width > self.columns) width = 1;
	self.last_printed = codepoint;

	if (cursor.wrap_pending && !self.modes.no_autowrap) self.wrap();
	if (cursor.x + width > self.columns)
	{
		if (self.modes.no_autowrap)
		{
			cursor.x = self.columns - width;
		}
		else
		{
			self.split_wide(self.grid.line(cursor.y), cursor.x, self.columns);
			self.grid.line(cursor.y).fill(cursor.x, self.columns, { .background = cursor.pen.background, .flags = FILLER });
			self.touch(cursor.y);
			self.wrap();
		}
	}
	if (self.modes.insert) self.insert_cells(width);

	Line* line = self.grid.line(cursor.y);
	self.split_wide(line, cursor.x, cursor.x + width);
	line.reserve(cursor.x, cursor.x + width);
	Cell cell = cursor.pen;
	cell.codepoint = codepoint;
	if (width == 2)
	{
		cell.flags |= WIDE;
		line.cells[cursor.x + 1] = { .background = cell.background, .foreground = cell.foreground, .flags = cursor.pen.flags | WIDE_TAIL };
	}
	line.cells[cursor.x] = cell;
	self.touch(cursor.y);
	cursor.x += width;
	if (cursor.x == self.columns)
	{
		cursor.x--;
		cursor.wrap_pending = true;
	}
}

<* DEC Special Graphics, from '_' to '~'. *>
const uint[*] LINE_DRAWING @private = {
	' ', 0x25C6, 0x2592, 0x2409, 0x240C, 0x240D, 0x240A, 0x00B0, 0x00B1, 0x2424, 0x240B,
	0x2518, 0x2510, 0x250C, 0x2514, 0x253C, 0x23BA, 0x23BB, 0x2500, 0x23BC, 0x23BD,
	0x251C, 0x2524, 0x2534, 0x252C, 0x2502, 0x2264, 0x2265, 0x03C0, 0x2260, 0x00A3, 0x00B7,
};
$assert LINE_DRAWING.len == '~' - '_' + 1;

// ---- Scrolling ----

<* Moves the contents of the scrolling region up by `count` rows, or down if it is negative. *>
fn void Terminal.scroll(&self, int count)
{
	self.scroll_rows(self.top, count);
}

fn void Terminal.scroll_rows(&self, int top, int count)
{
	Cell blank = self.blank();
	// Only text that leaves the primary screen at its top is worth keeping.
	if (count > 0 && top == 0 && self.top == 0 && !self.in_alternate())
	{
		for (int i = 0; i < math::min(count, self.bottom + 1); i++)
		{
			self.grid.push_line(blank);
			// Rows below the region moved too. Put them back.
			if (self.bottom < self.rows - 1) self.grid.rotate(self.bottom, self.rows - 1, -1, blank);
			// Keep looking at the same lines.
			if (self.view) self.view = math::min(self.view + 1, self.grid.history);
		}
		self.touch_all();
		return;
	}
	self.grid.rotate(top, self.bottom, count, blank);
	if (self.selection.active) self.selection = {};
	if (top == 0 && self.bottom == self.rows - 1)
	{
		self.touch_all();
		return;
	}
	for (int y = top; y <= self.bottom; y++) self.touch(y);
}

fn void Terminal.linefeed(&self) @inline
{
	self.cursor.wrap_pending = false;
	if (self.cursor.y == self.bottom)
	{
		self.scroll(1);
	}
	else if (self.cursor.y < self.rows - 1)
	{
		self.cursor.y++;
	}
}

fn void Terminal.reverse_linefeed(&self)
{
	self.cursor.wrap_pending = false;
	if (self.cursor.y == self.top)
	{
		self.scroll(-1);
	}
	else if (self.cursor.y > 0)
	{
		self.cursor.y--;
	}
}

<* Shows older lines, or newer ones if `count` is negative. *>
fn void Terminal.scroll_view(&self, sz count)
{
	sz view = math::clamp(self.view + count, (sz)0, self.grid.history);
	if (view == self.view) return;
	self.view = view;
	self.touch_all();
}

// ---- Erasing and editing ----

fn void Terminal.erase_cells(&self, int y, int from, int to)
{
	if (from >= to) return;
	self.split_wide(self.grid.line(y), from, to);
	self.fill_blank(y, from, to);
}

<* Erases cells that contain no half of a wide character whose other half stays. *>
fn void Terminal.fill_blank(&self, int y, int from, int to)
{
	Line* line = self.grid.line(y);
	line.fill(from, to, self.blank());
	if (to == self.columns) line.wrapped = false;
	self.touch(y);
}

fn void Terminal.erase_rows(&self, int from, int to)
{
	for (int y = from; y <= to; y++)
	{
		self.grid.clear_line(y, self.blank());
		self.touch(y);
	}
}

<* Moves the rest of the row to the right. The pushed out cells are lost. *>
fn void Terminal.insert_cells(&self, int count)
{
	int x = self.cursor.x;
	Line* line = self.grid.line(self.cursor.y);
	count = math::min(count, self.columns - x);
	self.split_wide(line, x, x);
	if (line.used > x)
	{
		line.reserve(x, math::min(line.used + count, self.columns));
		for (int i = line.used - 1; i >= x + count; i--) line.cells[i] = line.cells[i - count];
		if (line.at(self.columns - 1).flags & WIDE) line.cells[self.columns - 1] = {};
	}
	self.fill_blank(self.cursor.y, x, x + count);
	self.cursor.wrap_pending = false;
}

<* Moves the rest of the row to the left over the deleted cells. *>
fn void Terminal.delete_cells(&self, int count)
{
	int x = self.cursor.x;
	Line* line = self.grid.line(self.cursor.y);
	count = math::min(count, self.columns - x);
	self.split_wide(line, x, x + count);
	if (line.used > x)
	{
		for (int i = x; i < line.used - count; i++) line.cells[i] = line.cells[i + count];
		line.used = math::max(line.used - count, x);
	}
	self.fill_blank(self.cursor.y, self.columns - count, self.columns);
	self.cursor.wrap_pending = false;
}

// ---- Cursor ----

<* Coordinates start at 0. With DECOM rows are relative to the scrolling region. *>
fn void Terminal.move_to(&self, int x, int y)
{
	int first = self.cursor.origin ? self.top : 0;
	int last = self.cursor.origin ? self.bottom : self.rows - 1;
	self.cursor.x = math::clamp(x, 0, self.columns - 1);
	self.cursor.y = math::clamp(y + first, first, last);
	self.cursor.wrap_pending = false;
}

<* Moves up or down. The margins of the scrolling region stop a cursor that is inside of it. *>
fn void Terminal.move_rows(&self, int count)
{
	int y = self.cursor.y;
	if (count < 0)
	{
		self.cursor.y = math::max(y + count, y >= self.top ? self.top : 0);
	}
	else
	{
		self.cursor.y = math::min(y + count, y <= self.bottom ? self.bottom : self.rows - 1);
	}
	self.cursor.wrap_pending = false;
}

fn void Terminal.move_columns(&self, int count)
{
	self.cursor.x = math::clamp(self.cursor.x + count, 0, self.columns - 1);
	self.cursor.wrap_pending = false;
}

fn void Terminal.tab(&self, int count)
{
	int x = self.cursor.x;
	int direction = count < 0 ? -1 : 1;
	for (int i = 0; i < math::min(count * direction, self.columns); i++)
	{
		do
		{
			x += direction;
		}
		while (x > 0 && x < self.columns - 1 && !self.tabs[x]);
		x = math::clamp(x, 0, self.columns - 1);
	}
	self.cursor.x = x;
	self.cursor.wrap_pending = false;
}

fn int Terminal.screen_index(&self) @inline => self.in_alternate() ? 1 : 0;

fn void Terminal.save_cursor(&self)
{
	self.saved[self.screen_index()] = self.cursor;
}

fn void Terminal.restore_cursor(&self)
{
	self.cursor = self.saved[self.screen_index()];
}

fn void Terminal.set_alternate(&self, bool on)
{
	if (on == self.in_alternate()) return;
	self.grid = on ? &self.alternate : &self.primary;
	self.view = 0;
	self.selection = {};
	self.touch_all();
}
