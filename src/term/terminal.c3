<*
 A terminal compatible with the commonly used parts of xterm: its screen, cursor and modes, and
 the effects of control sequences on them. It performs no input or output. Answers to the
 program are collected in `reply`, everything else is read by the application.
*>
module bt::term;
import std::math;
import bt::unicode;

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

<* What a program has saved to put it back later, one bit for every mode in KEPT_MODES. *>
struct KeptModes
{
	uint known;
	uint on;
}

struct Modes
{
	bool application_cursor;
	bool application_keypad;
	bool reverse_screen;
	bool no_autowrap;
	bool hide_cursor;
	<* The cursor blinks, whatever DECSCUSR says. *>
	bool blink_cursor;
	bool insert;
	bool newline;
	bool bracketed_paste;
	bool focus_events;
	bool sgr_mouse;
	bool no_alternate_scroll;
	<* The program is in the middle of a frame that should not be shown yet. *>
	bool synchronized;
	<* Characters occupy cells one by one, as wcwidth() counts, instead of whole clusters. *>
	bool no_clusters;
	MouseMode mouse;
}

<*
 The cell written last, right before the cursor. As long as nothing moves the cursor, the next
 character may still belong to it.
*>
struct LastCell
{
	bool valid;
	int x;
	int y;
	int width;
	Segmenter segmenter;
}

<* What the user has chosen, for the start and for resets. *>
struct Defaults
{
	Palette palette;
	CursorShape cursor_shape;
	bool cursor_blink;
}

struct Terminal
{
	<* Changes take effect with the next reset, or with use_defaults(). *>
	Defaults defaults;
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
	bool cursor_blink;
	<* Scrolling region, both included. *>
	int top;
	int bottom;
	bool[] tabs;
	Modes modes;
	KeptModes kept_modes;
	Palette palette;
	Parser parser;
	ClusterTable clusters;
	LinkTable links;
	<* Separate for both screens. *>
	KeySettings[2] keys;
	LastCell last;
	<* The latest character, for REP after the cursor was moved. *>
	uint last_printed;
	<* Cells of a character that is wide in East Asian fonts and narrow in others: 1 or 2. *>
	int ambiguous_width;

	char[MAX_TITLE] title_buffer;
	sz title_length;
	bool title_changed;
	<* The program wants attention. The application resets it. *>
	bool bell;
	<* To be written to the program. *>
	DString reply;
	<* What the program is told about the terminal. *>
	String version;
	<* In pixels, 0 if unknown. *>
	int cell_width;
	int cell_height;

	<* Programs may write to the clipboard. *>
	bool allow_clipboard;
	<* Text for the clipboard, the primary selection or both. The application resets the flags. *>
	DString clipboard;
	bool wants_clipboard;
	bool wants_primary;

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

	// Behind everything that is used for each character.
	ImageStore images;
	<* Null if programs cannot send images as files. *>
	ImageFileReader read_image_file;
	<* They can name any file and not only temporary ones. *>
	bool allow_image_files;
}

<* @require columns > 0 && rows > 0 *>
fn void Terminal.init(&self, int columns, int rows, sz history)
{
	*self = { .columns = columns, .rows = rows, .bottom = rows - 1, .frame = 1, .all_changed = 1, .ambiguous_width = 1, .version = "0" };
	self.primary.init(columns, rows, history);
	self.alternate.init(columns, rows, 0);
	self.grid = &self.primary;
	self.tabs = mem::new_array(bool, columns);
	self.reset_tabs();
	self.row_changed = mem::new_array(ulong, rows);
	self.use_defaults({ .palette = initial_palette() });
	self.reply.init(mem);
	self.clipboard.init(mem);
	self.images.init();
}

fn void Terminal.use_defaults(&self, Defaults defaults)
{
	self.defaults = defaults;
	self.palette = defaults.palette;
	self.reset_cursor();
	self.touch_all();
}

fn void Terminal.reset_cursor(&self)
{
	self.cursor_shape = self.defaults.cursor_shape;
	self.cursor_blink = self.defaults.cursor_blink;
}

fn void Terminal.free(&self)
{
	self.primary.free();
	self.alternate.free();
	self.clusters.free_all();
	self.links.free_all();
	self.images.free_all();
	self.clipboard.free();
	if (self.parser.string.len) mem::free(self.parser.string.ptr);
	mem::free(self.tabs);
	mem::free(self.row_changed);
	self.reply.free();
	*self = {};
}

fn bool Terminal.in_alternate(&self) => self.grid == &self.alternate;
fn String Terminal.title(&self) => (String)self.title_buffer[:self.title_length];

<* @require columns > 0 && rows > 0 *>
fn void Terminal.resize(&self, int columns, int rows) => @pool()
{
	if (columns == self.columns && rows == self.rows) return;
	// While the other screen is shown, the position in the primary one is the saved one.
	bool alternate = self.in_alternate();
	Cursor* primary_cursor = alternate ? &self.saved[0] : &self.cursor;
	Position position = { math::min(primary_cursor.x, self.columns - 1), math::min(primary_cursor.y, self.rows - 1) };
	// The place behind a full row, which is the first one of the next row as soon as something is written there.
	if (primary_cursor.wrap_pending) position.x = self.columns;
	Mark[] marks = self.image_marks();
	self.primary.resize(columns, rows, &position, marks);
	self.alternate.crop(columns, rows);
	bool same_width = columns == self.columns;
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
		if (!same_width) cursor.wrap_pending = false;
	}
	primary_cursor.x = math::min(position.x, columns - 1);
	primary_cursor.y = position.y;
	primary_cursor.wrap_pending = position.x == columns && !self.modes.no_autowrap;
	self.view = 0;
	self.selection = {};
	self.last = {};
	self.follow_marks(marks);
	self.touch_all();
}

fn void Terminal.reset_tabs(&self)
{
	foreach (i, &tab : self.tabs) *tab = i % 8 == 0;
}

<* RIS: back to the state after init(), except for the history. *>
fn void Terminal.reset(&self)
{
	self.remove_alternate_images();
	self.set_alternate(false);
	self.images.load.free();
	self.remove_visible_images();
	self.cursor = {};
	self.saved = {};
	self.modes = {};
	self.kept_modes = {};
	self.keys = {};
	self.last = {};
	self.last_printed = 0;
	self.reset_cursor();
	self.top = 0;
	self.bottom = self.rows - 1;
	self.reset_tabs();
	self.palette = self.defaults.palette;
	self.erase_rows(0, self.rows - 1);
	self.expect_room();
}

<* The program has ended, and another one may follow. What it has asked for is over, but what it has printed stays. *>
fn void Terminal.prepare_next(&self)
{
	// Ends a sequence that was not finished.
	self.feed("\x18");
	if (self.in_alternate()) self.feed("\e[?1049l");
	self.soft_reset();
	self.modes = {};
	self.kept_modes = {};
	self.keys = {};
	self.touch_all();
	if (self.cursor.x) self.feed("\r\n");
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

<* The window has shown another terminal so far, whose next frame would have had this number. *>
fn void Terminal.continue_from(&self, ulong frame)
{
	self.frame = math::max(self.frame, frame);
	self.touch_all();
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
			// Mostly the end of the line.
			if (data[position] < 0x80) break;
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
	if (self.last.valid && self.last.segmenter.previous == PREPEND)
	{
		self.print(text[0]);
		text = text[1..];
		if (!text.len) return;
	}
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
		self.last = { .valid = true, .x = cursor.x - 1, .y = cursor.y, .width = 1 };
		if (cursor.x == self.columns)
		{
			cursor.x--;
			cursor.wrap_pending = true;
		}
		text = text[count..];
	}
}

<*
 Prints characters of more than one byte, up to the first other one or the end of the row. Those
 that belong to a cluster are left to print().
*>
fn sz Terminal.print_multibyte(&self, char[] data)
{
	Cursor* cursor = &self.cursor;
	uint codepoint;
	int size = decode(data, &codepoint);
	if (!size) return 0;
	char properties = unicode::properties(codepoint);
	int width = unicode::width_of(properties, self.ambiguous_width);
	Segmenter segmenter = self.last.valid ? self.last.segmenter : {};
	if (segmenter.joins(unicode::class_of(properties)) || !width)
	{
		self.print(codepoint);
		return size;
	}
	if (cursor.wrap_pending) self.wrap();
	int columns = self.columns;
	int x = cursor.x;
	if (x + width > columns)
	{
		self.print(codepoint);
		return size;
	}
	Line* line = self.grid.line(cursor.y);
	Cell* cells = line.cells.ptr;
	Cell pen = cursor.pen;
	self.touch(cursor.y);
	sz position;
	int start @noinit;
	while (true)
	{
		start = x;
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
		position += size;
		self.last_printed = codepoint;
		if (x == columns) break;

		size = decode(data[position..], &codepoint);
		if (!size) break;
		properties = unicode::properties(codepoint);
		width = unicode::width_of(properties, self.ambiguous_width);
		if (!width || x + width > columns) break;
		BreakClass class = unicode::class_of(properties);
		Segmenter next = segmenter;
		if (next.joins(class)) break;
		segmenter = next;
	}
	self.last = { .valid = true, .x = start, .y = cursor.y, .width = x - start, .segmenter = segmenter };
	cursor.x = x;
	if (x == columns)
	{
		cursor.x--;
		cursor.wrap_pending = true;
	}
	return position;
}

fn void Terminal.print(&self, uint codepoint)
{
	Cursor* cursor = &self.cursor;
	if (cursor.graphics[cursor.charset] && codepoint >= '_' && codepoint <= '~') codepoint = LINE_DRAWING[codepoint - '_'];
	char properties = unicode::properties(codepoint);
	BreakClass class = unicode::class_of(properties);
	int width = unicode::width_of(properties, self.ambiguous_width);

	Segmenter segmenter = self.last.segmenter;
	bool joins = self.last.valid && segmenter.joins(class);
	if (joins && (!width || !self.modes.no_clusters))
	{
		self.last.segmenter = segmenter;
		self.extend_last(codepoint);
		return;
	}
	if (!self.last.valid || joins) segmenter.start(class);
	if (!width)
	{
		self.last.segmenter = segmenter;
		if (is_mark(codepoint, class)) self.print_lone_mark(codepoint, class);
		return;
	}
	self.place(codepoint, width);
	self.last.segmenter = segmenter;
	self.last_printed = codepoint;
}

<* Writes a character or a stored cluster at the cursor. *>
fn void Terminal.place(&self, uint codepoint, int width)
{
	Cursor* cursor = &self.cursor;
	if (width > self.columns) width = 1;
	if (cursor.wrap_pending && !self.modes.no_autowrap) self.wrap();
	if (cursor.x + width > self.columns)
	{
		if (self.modes.no_autowrap)
		{
			cursor.x = self.columns - width;
		}
		else
		{
			self.leave_filler();
			self.wrap();
		}
	}
	if (self.modes.insert) self.insert_cells(width);

	Line* line = self.grid.line(cursor.y);
	self.split_wide(line, cursor.x, cursor.x + width);
	line.reserve(cursor.x, cursor.x + width);
	Cell cell = cursor.pen;
	cell.codepoint = codepoint;
	line.cells[cursor.x] = cell;
	if (width == 2) line.make_wide(cursor.x);
	self.touch(cursor.y);
	self.last = { .valid = true, .x = cursor.x, .y = cursor.y, .width = width };
	self.advance(width);
}

<* Marks the rest of the row as unused, because a wide character does not fit. *>
fn void Terminal.leave_filler(&self)
{
	int x = self.cursor.x;
	Line* line = self.grid.line(self.cursor.y);
	self.split_wide(line, x, self.columns);
	line.fill(x, self.columns, { .background = self.cursor.pen.background, .flags = FILLER });
	self.touch(self.cursor.y);
}

fn void Terminal.advance(&self, int width) @inline
{
	Cursor* cursor = &self.cursor;
	cursor.x += width;
	if (cursor.x == self.columns)
	{
		cursor.x--;
		cursor.wrap_pending = true;
	}
}

<* Turns a cell and the one after it into the halves of a wide character. *>
fn void Line.make_wide(&self, int x)
{
	Cell* cell = &self.cells[x];
	cell.flags |= WIDE;
	self.cells[x + 1] = { .foreground = cell.foreground, .background = cell.background, .flags = (cell.flags & ~WIDE) | WIDE_TAIL };
}

// ---- Clusters ----

<* Zero width characters that can be seen, unlike joiners, variation selectors and format characters. *>
fn bool is_mark(uint codepoint, BreakClass class) @private
{
	switch (class)
	{
		case EXTEND:
		case EXTEND_CONJUNCT:
		case LINKER:
		case SPACING:
		case HANGUL_V:
		case HANGUL_T:
			bool selector = (codepoint >= 0xFE00 && codepoint <= 0xFE0F) || (codepoint >= 0xE0000 && codepoint < 0xE1000);
			return !selector && codepoint != 0x200C;
		default:
			return false;
	}
}

<*
 A combining mark that follows nothing, because it comes first or the cursor was moved. It goes to
 the character left of the cursor. If there is none, it gets a cell of its own.
*>
fn void Terminal.print_lone_mark(&self, uint codepoint, BreakClass class)
{
	Cursor* cursor = &self.cursor;
	int x = cursor.wrap_pending ? cursor.x : cursor.x - 1;
	Line* line = self.grid.line(cursor.y);
	if (x > 0 && line.at(x).flags & WIDE_TAIL) x--;
	uint[1] single;
	uint[] text;
	if (x >= 0 && !(line.at(x).flags & FILLER)) text = self.text_of(line.at(x), &single);
	if (!text.len)
	{
		self.place(codepoint, 1);
		self.last.segmenter.start(class);
		self.last_printed = codepoint;
		return;
	}
	self.last = { .valid = true, .x = x, .y = cursor.y, .width = line.at(x).flags & WIDE ? 2 : 1 };
	Segmenter* segmenter = &self.last.segmenter;
	segmenter.start(unicode::class_of(unicode::properties(text[0])));
	foreach (c : text[1..]) segmenter.joins(unicode::class_of(unicode::properties(c)));
	segmenter.joins(class);
	self.extend_last(codepoint);
}

<* Adds a character to the cluster in the cell written last. *>
fn void Terminal.extend_last(&self, uint codepoint)
{
	Cell* cell = &self.grid.line(self.last.y).cells[self.last.x];
	uint[1] single;
	uint[] text = self.text_of(*cell, &single);
	if (!text.len || text.len == MAX_CLUSTER_LENGTH) return;
	uint[MAX_CLUSTER_LENGTH] longer @noinit;
	longer[:text.len] = text[..];
	longer[text.len] = codepoint;
	text = longer[:text.len + 1];
	uint? number = self.intern(text);
	if (catch number) return;
	cell.codepoint = number;
	self.last_printed = 0;
	int width = math::min(self.cluster_width(text), self.columns);
	if (width != self.last.width) self.resize_last(width);
	self.touch(self.last.y);
}

<*
 A cluster is as wide as its characters together, at most two cells. A variation selector decides
 between the narrow text form and the wide emoji form of the characters that have both.
 @require text.len > 0
*>
fn int Terminal.cluster_width(&self, uint[] text)
{
	int width = unicode::width_of(unicode::properties(text[0]), self.ambiguous_width);
	if (text.len > 1 && unicode::has_variations(text[0]))
	{
		if (text[1] == unicode::VARIATION_EMOJI) return self.modes.no_clusters ? width : 2;
		if (text[1] == unicode::VARIATION_TEXT && !self.modes.no_clusters) width = 1;
	}
	foreach (c : text[1..]) width += unicode::width_of(unicode::properties(c), self.ambiguous_width);
	return math::clamp(width, 1, 2);
}

<* Changes the width of the cell written last, which is right before the cursor. *>
fn void Terminal.resize_last(&self, int width)
{
	Cursor* cursor = &self.cursor;
	LastCell* last = &self.last;
	Line* line = self.grid.line(last.y);
	if (width == 1)
	{
		line.cells[last.x].flags &= ~WIDE;
		line.cells[last.x + 1] = self.blank();
		last.width = 1;
		cursor.x = last.x + 1;
		cursor.wrap_pending = false;
		return;
	}
	if (last.x + 2 > self.columns)
	{
		// The same as if it had been wide from the start, see place().
		Cell cell = line.cells[last.x];
		cursor.x = last.x;
		if (self.modes.no_autowrap)
		{
			self.split_wide(line, last.x - 1, last.x);
			line.cells[last.x] = {};
			cursor.x--;
		}
		else
		{
			self.leave_filler();
			self.wrap();
		}
		line = self.grid.line(cursor.y);
		self.split_wide(line, cursor.x, cursor.x + 2);
		line.reserve(cursor.x, cursor.x + 2);
		line.cells[cursor.x] = cell;
		last.x = cursor.x;
		last.y = cursor.y;
		self.touch(cursor.y);
	}
	else
	{
		cursor.x = last.x + 1;
		if (self.modes.insert) self.insert_cells(1);
		self.split_wide(line, cursor.x, cursor.x + 1);
		line.reserve(cursor.x, cursor.x + 1);
		cursor.x = last.x;
	}
	line.make_wide(cursor.x);
	last.width = 2;
	cursor.wrap_pending = false;
	self.advance(2);
}

<* REP *>
fn void Terminal.repeat_last(&self, int count)
{
	uint codepoint = self.last_printed;
	int width = codepoint ? math::max(unicode::width_of(unicode::properties(codepoint), self.ambiguous_width), 1) : 0;
	if (self.last.valid)
	{
		codepoint = self.grid.line(self.last.y).at(self.last.x).codepoint;
		width = self.last.width;
	}
	if (!codepoint) return;
	Segmenter segmenter = self.last.segmenter;
	// More than a full screen of repetitions cannot make a difference.
	for (int i = 0; i < math::min(count, self.columns * self.rows); i++) self.place(codepoint, width);
	self.last.segmenter = segmenter;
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
			if (@unlikely(self.images.placements.len() != 0)) self.images_pushed();
		}
		self.touch_all();
		return;
	}
	self.grid.rotate(top, self.bottom, count, blank);
	if (@unlikely(self.images.placements.len() != 0)) self.images_rotated(top, self.bottom, count);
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
