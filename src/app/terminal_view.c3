<* Geometry of the terminal window and drawing of its cells. *>
module bt::app;
import std::math @norecurse;
import bt::gfx, bt::text, bt::term, bt::platform;

const int DEFAULT_FONT_SIZE = 15;
const int MIN_FONT_SIZE = 6;
const int MAX_FONT_SIZE = 72;

// In logical pixels.
const int CELL_MARGIN @private = 8;
const int TITLE_BAR_HEIGHT @private = 34;
const int BAR_WIDTH @private = 8;
const int BAR_MIN_THUMB @private = 24;

const uint SELECTION_COLOR @private = 0x2F4C6E;

<* All coordinates are physical pixels. *>
struct View
{
	KernelSet kernels;
	<* Indexed by the attributes bold (1) and italic (2). *>
	Font[4] fonts;
	int font_size;
	int scale;
	int width;
	int height;
	bool decorated;

	int cell_width;
	int cell_height;
	int columns;
	int rows;
	int left;
	int top;
	<* 0 if the compositor draws the title bar. *>
	int title_height;

	<* Colors of the row being drawn. *>
	uint[] foreground;
	uint[] background;
}

<* What is visible of the cursor. *>
struct CursorLook
{
	bool visible;
	bool focused;
	int x;
	int y;
	CursorShape shape;
	uint color;
}

fn bool CursorLook.equals(self, CursorLook other) @operator(==)
{
	return self.visible == other.visible && self.focused == other.focused && self.x == other.x && self.y == other.y
		&& self.shape == other.shape && self.color == other.color;
}

fn void? View.load_fonts(&self, String path, int size) => @pool()
{
	self.font_size = size;
	self.scale = 1;
	FontFile regular = choose_font(path)!;
	log::debug("font: %s (face %d)", regular.path, regular.index);
	foreach (style : FontStyle::values)
	{
		// A font named by its file has no known relatives.
		FontFile file = path.len ? regular : choose_font("", style) ?? regular;
		Font* font = &self.fonts[style.ordinal];
		font.load(file, size)!;
		bool same = style != REGULAR && file.path.str_view() == regular.path.str_view();
		font.embolden = same && style.bold;
		font.slant = same && style.italic;
	}
	self.measure();
}

fn void View.measure(&self)
{
	self.cell_width = self.fonts[0].advance;
	self.cell_height = self.fonts[0].line_height;
}

fn void View.free(&self)
{
	foreach (&font : self.fonts) font.free();
	mem::free(self.foreground);
	mem::free(self.background);
	*self = {};
}

<* Logical window size for a number of cells. *>
fn int View.width_for(&self, int columns) => columns * self.cell_width + 2 * CELL_MARGIN + BAR_WIDTH;
fn int View.height_for(&self, int rows) => rows * self.cell_height + 2 * CELL_MARGIN + TITLE_BAR_HEIGHT;

<* Computes the geometry for a frame. Returns whether anything is different. *>
fn bool? View.layout(&self, FrameInfo* info)
{
	int size = self.font_size * info.scale;
	int width = info.width * info.scale;
	int height = info.height * info.scale;
	if (size == self.fonts[0].pixel_size && width == self.width && height == self.height
		&& info.scale == self.scale && info.decorated == self.decorated) return false;

	foreach (&font : self.fonts) font.set_pixel_size(size)!;
	self.measure();
	self.scale = info.scale;
	self.width = width;
	self.height = height;
	self.decorated = info.decorated;
	self.title_height = info.decorated ? 0 : math::min(TITLE_BAR_HEIGHT * info.scale, height);
	int margin = CELL_MARGIN * info.scale;
	self.left = margin;
	self.top = self.title_height + margin;
	self.columns = math::max((width - 2 * margin - BAR_WIDTH * info.scale) / self.cell_width, 1);
	self.rows = math::max((height - self.top - margin) / self.cell_height, 1);
	if (self.foreground.len < self.columns)
	{
		mem::free(self.foreground);
		mem::free(self.background);
		self.foreground = mem::new_array(uint, self.columns);
		self.background = mem::new_array(uint, self.columns);
	}
	return true;
}

<* The area of some rows of cells. *>
fn Rect View.row_area(&self, int row, int count = 1)
{
	return { self.left, self.top + row * self.cell_height, self.columns * self.cell_width, count * self.cell_height };
}

<* Where the scroll bar moves. *>
fn Rect View.bar_track(&self)
{
	int inset = 2 * self.scale;
	int width = BAR_WIDTH * self.scale;
	return { self.width - width - inset, self.title_height + inset, width, math::max(self.height - self.title_height - 2 * inset, 0) };
}

<* The visible part of all lines. Its height is 0 if they fit. *>
fn Rect View.bar_thumb(&self, Terminal* terminal)
{
	Rect track = self.bar_track();
	sz history = terminal.grid.history;
	if (!history || track.height <= 0) return {};
	long total = history + terminal.rows;
	int length = (int)((long)track.height * terminal.rows / total);
	length = math::clamp(length, math::min(BAR_MIN_THUMB * self.scale, track.height), track.height);
	int offset = (int)((long)(track.height - length) * (history - terminal.view) / history);
	return { track.x, track.y + offset, track.width, length };
}

<* Brings the thumb to a position and returns the view that belongs to it. *>
fn sz View.view_for_thumb(&self, Terminal* terminal, double thumb_top)
{
	Rect track = self.bar_track();
	int room = track.height - self.bar_thumb(terminal).height;
	if (room <= 0) return 0;
	double position = math::clamp((thumb_top - track.y) / room, 0.0, 1.0);
	return terminal.grid.history - (sz)math::round(position * terminal.grid.history);
}

<* The cell at a position, clamped to the grid. *>
fn Position View.cell_at(&self, double x, double y)
{
	return {
		math::clamp((int)math::floor((x - self.left) / self.cell_width), 0, self.columns - 1),
		math::clamp((int)math::floor((y - self.top) / self.cell_height), 0, self.rows - 1),
	};
}

fn uint blend(uint over, uint under, uint alpha) @private
{
	uint result;
	for (uint shift = 0; shift < 24; shift += 8)
	{
		uint channel = ((over >> shift & 0xFF) * alpha + (under >> shift & 0xFF) * (255 - alpha) + 127) / 255;
		result |= channel << shift;
	}
	return result;
}

<* Draws one visible row including its background. *>
fn void View.draw_row(&self, Framebuffer* target, Terminal* terminal, int row, CursorLook* cursor)
{
	Rect area = gfx::clip(self.row_area(row), target.width, target.height);
	if (!area.width) return;
	// Everything is clipped to the row, so that no glyph can leave traces in a neighbour.
	Framebuffer strip = { &target.row(area.y)[area.x], area.width, area.height, target.stride };
	Canvas canvas = { &strip, self.kernels };

	sz y = row - terminal.view;
	Line* line = terminal.grid.line(y);
	Cell[] cells = line.cells[:line.used];
	bool has_cursor = cursor.visible && y == cursor.y;
	bool block = has_cursor && cursor.focused && cursor.shape == BLOCK;
	self.choose_colors(terminal, cells, terminal.grid.pushed + y);
	bool wide_cursor = has_cursor && line.at(cursor.x).flags & term::WIDE;
	if (block)
	{
		self.background[cursor.x] = cursor.color;
		self.foreground[cursor.x] = terminal.palette.background;
		if (wide_cursor) self.background[cursor.x + 1] = cursor.color;
	}

	int width = self.cell_width;
	int height = self.cell_height;
	int columns = self.columns;
	for (int x = 0; x < columns;)
	{
		uint color = self.background[x];
		int start = x;
		while (x < columns && self.background[x] == color) x++;
		canvas.fill_rect({ start * width, 0, (x - start) * width, height }, color);
	}
	Font* regular = &self.fonts[0];
	foreach (int x, &cell : cells)
	{
		uint color = self.foreground[x];
		if (cell.codepoint > ' ' && !(cell.flags & term::HIDDEN))
		{
			Font* font = regular;
			if (cell.flags & (term::BOLD | term::ITALIC) && !text::is_box_character(cell.codepoint))
			{
				font = &self.fonts[(cell.flags & term::BOLD ? 1 : 0) + (cell.flags & term::ITALIC ? 2 : 0)];
			}
			if (try glyph = font.glyph(cell.codepoint, cell.flags & term::WIDE ? 2 : 1))
			{
				canvas.draw_mask(x * width + glyph.left, regular.ascent - glyph.top, glyph.coverage, glyph.width, glyph.height, color);
			}
		}
		if (cell.flags & (term::UNDERLINE | term::STRIKE))
		{
			if (cell.flags & term::UNDERLINE) canvas.fill_rect({ x * width, regular.underline, width, regular.line_thickness }, color);
			if (cell.flags & term::STRIKE) canvas.fill_rect({ x * width, regular.ascent * 2 / 3, width, regular.line_thickness }, color);
		}
	}
	if (!has_cursor || block) return;

	Rect box = { cursor.x * width, 0, wide_cursor ? 2 * width : width, height };
	int thickness = math::max(self.scale * 2, height / 10);
	switch
	{
		case !cursor.focused:
			canvas.outline(box, cursor.color, self.scale);
		case cursor.shape == BAR:
			canvas.fill_rect({ box.x, 0, thickness, height }, cursor.color);
		default:
			canvas.fill_rect({ box.x, height - thickness, box.width, thickness }, cursor.color);
	}
}

<* Resolves the colors and attributes of a row into `foreground` and `background`. *>
fn void View.choose_colors(&self, Terminal* terminal, Cell[] cells, sz number)
{
	Palette* palette = &terminal.palette;
	uint default_foreground = palette.foreground;
	uint default_background = palette.background;
	if (terminal.modes.reverse_screen)
	{
		default_foreground = palette.background;
		default_background = palette.foreground;
	}
	bool selected = terminal.selection.active && number >= terminal.selection.start.line && number <= terminal.selection.end.line;
	foreach (int x, &cell : cells)
	{
		uint foreground = palette.resolve(cell.foreground, default_foreground);
		uint background = palette.resolve(cell.background, default_background);
		if (cell.flags & term::REVERSE)
		{
			uint swapped = foreground;
			foreground = background;
			background = swapped;
		}
		if (cell.flags & term::DIM) foreground = blend(foreground, background, 150);
		if (selected && terminal.is_selected(number, x)) background = SELECTION_COLOR;
		self.foreground[x] = foreground;
		self.background[x] = background;
	}
	for (int x = (int)cells.len; x < self.columns; x++)
	{
		self.foreground[x] = default_foreground;
		self.background[x] = selected && terminal.is_selected(number, x) ? SELECTION_COLOR : default_background;
	}
}
