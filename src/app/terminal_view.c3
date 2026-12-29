<* Geometry of the terminal window and drawing of its cells. *>
module bt::app;
import std::core::log, std::math @norecurse;
import bt::config, bt::gfx, bt::text, bt::term, bt::platform;

// In logical pixels.
const int TITLE_BAR_HEIGHT @private = 34;
const int BAR_WIDTH @private = 8;
const int BAR_MIN_THUMB @private = 24;

const char DIM_OPACITY @private = 150;
const uint STATUS_BACKGROUND @private = 0x3B4656;
const uint STATUS_TEXT @private = 0xE8EDF3;

<* Where the cells of a terminal are in the window. *>
struct Place
{
	<* With the margins and the scroll bar. *>
	Rect area;
	int left;
	int top;
	int columns;
	int rows;
}

fn bool Place.equals(self, Place other) @operator(==)
{
	return self.area == other.area && self.left == other.left && self.top == other.top && self.columns == other.columns && self.rows == other.rows;
}

<* All coordinates are physical pixels. *>
struct View
{
	KernelSet kernels;
	Font font;
	<* Look for ligatures of the font in programming operators. *>
	bool ligatures;
	uint selection_color;
	<* Around the cells, in logical pixels. *>
	int padding;
	int font_size;
	Scale scale;
	int width;
	int height;
	<* Without the own title bar. *>
	bool bare;
	<* Several ones need a bar even then. *>
	int tab_count;

	int cell_width;
	int cell_height;
	<* Of a terminal that has the whole window for itself. *>
	Place whole;
	<* Of the title bar or the tabs. 0 if the compositor draws a title or the window fills the screen, and there is one tab. *>
	int title_height;
	StripCache strips;

	// Of the terminal whose rows are drawn.
	<* The number of the link to be underlined, 0 for none. *>
	uint hovered_link;
	<* What a search has found in the visible rows. *>
	Match[] matches;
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

<* @param path : "A font file to use for everything, or empty" *>
fn void? View.load_fonts(&self, String path, Config* config, Problems* problems) => @pool()
{
	self.font_size = config.font_size;
	self.padding = config.padding;
	self.selection_color = config.selection;
	self.ligatures = config.ligatures;
	self.font.plain_emoji = !config.color_emoji;
	self.font.fallback.preferred = config.font_fallback;
	self.scale = platform::whole_scale(1);
	String family = config.font_family;
	if (!path.len && @catch(text::find_font(tmem, family)))
	{
		problems.add("font.family", 0, "there is no font '%s'", family);
		family = "monospace";
	}
	FontFile regular = choose_font(path, family)!;
	log::debug("font: %s (face %d)", regular.path, regular.index);
	self.font.load(regular, self.font_size)!;
	foreach (style : FontStyle::values)
	{
		// A font named by its file has no known relatives.
		if (path.len || style == REGULAR) continue;
		FontFile? file = choose_font("", family, style);
		if (catch file) continue;
		if (file.path.str_view() == regular.path.str_view() && file.index == regular.index) continue;
		if (catch err = self.font.load_style(style, file, false)) log::warn("no %s font: %s", style, err);
	}
	self.measure();
}

fn void View.measure(&self)
{
	self.cell_width = self.font.advance;
	self.cell_height = self.font.line_height;
}

fn void View.free(&self)
{
	self.font.free();
	self.strips.free();
	mem::free(self.foreground);
	mem::free(self.background);
	*self = {};
}

<* The smallest logical size with room for a number of cells. *>
fn void? View.size_for(&self, Scale scale, bool bare, int columns, int rows, int* width, int* height)
{
	self.font.set_pixel_size(math::max(scale.pixels(self.font_size), 1))!;
	self.measure();
	long parts = scale.parts;
	int cells_wide = (int)(((long)columns * self.cell_width * platform::SCALE_UNIT + parts - 1) / parts);
	int cells_high = (int)(((long)rows * self.cell_height * platform::SCALE_UNIT + parts - 1) / parts);
	*width = cells_wide + 2 * self.padding + BAR_WIDTH;
	*height = cells_high + 2 * self.padding + (bare && self.tab_count < 2 ? 0 : TITLE_BAR_HEIGHT);
}

<* Computes the geometry for a frame. Returns whether anything is different. *>
fn bool? View.layout(&self, FrameInfo* info)
{
	Scale scale = info.scale;
	int size = math::max(scale.pixels(self.font_size), 1);
	int width = scale.pixels(info.width);
	int height = scale.pixels(info.height);
	bool bare = info.decorated || info.fullscreen;
	if (size == self.font.pixel_size && width == self.width && height == self.height
		&& scale == self.scale && bare == self.bare) return false;

	self.font.set_pixel_size(size)!;
	self.measure();
	self.scale = scale;
	self.width = width;
	self.height = height;
	self.bare = bare;
	self.arrange();
	return true;
}

<* Sets the number of tabs. Returns whether that changes the geometry. *>
fn bool View.show_tabs(&self, int count)
{
	int before = self.title_height;
	self.tab_count = count;
	// Without a size there was no frame yet.
	if (self.width) self.arrange();
	return self.title_height != before;
}

<* Divides the window. *>
fn void View.arrange(&self)
{
	self.title_height = self.bare && self.tab_count < 2 ? 0 : math::min(self.scale.pixels(TITLE_BAR_HEIGHT), self.height);
	self.whole = self.place_in({ 0, self.title_height, self.width, self.height - self.title_height });
	int columns = self.whole.columns;
	if (self.foreground.len < columns)
	{
		mem::free(self.foreground);
		mem::free(self.background);
		self.foreground = mem::new_array(uint, columns);
		self.background = mem::new_array(uint, columns);
	}
}

<* As many cells as an area has room for, but at least one. *>
fn Place View.place_in(&self, Rect area)
{
	int margin = self.scale.pixels(self.padding);
	return {
		.area = area,
		.left = area.x + margin,
		.top = area.y + margin,
		.columns = math::max((area.width - 2 * margin - self.scale.pixels(BAR_WIDTH)) / self.cell_width, 1),
		.rows = math::max((area.height - 2 * margin) / self.cell_height, 1),
	};
}

<* The area of some rows of cells, as far as there is room for them. *>
fn Rect View.row_area(&self, Place* place, int row, int count = 1)
{
	Rect rows = { place.left, place.top + row * self.cell_height, place.columns * self.cell_width, count * self.cell_height };
	return rows.overlap(place.area);
}

<* Where the scroll bar moves. *>
fn Rect View.bar_track(&self, Place* place)
{
	int inset = self.scale.pixels(2);
	int width = self.scale.pixels(BAR_WIDTH);
	Rect area = place.area;
	return { area.x + area.width - width - inset, area.y + inset, width, math::max(area.height - 2 * inset, 0) };
}

<* The visible part of all lines. Its height is 0 if they fit. *>
fn Rect View.bar_thumb(&self, Place* place, Terminal* terminal)
{
	Rect track = self.bar_track(place);
	sz history = terminal.grid.history;
	if (!history || track.height <= 0) return {};
	long total = history + terminal.rows;
	int length = (int)((long)track.height * terminal.rows / total);
	length = math::clamp(length, math::min(self.scale.pixels(BAR_MIN_THUMB), track.height), track.height);
	int offset = (int)((long)(track.height - length) * (history - terminal.view) / history);
	return { track.x, track.y + offset, track.width, length };
}

<* Brings the thumb to a position and returns the view that belongs to it. *>
fn sz View.view_for_thumb(&self, Place* place, Terminal* terminal, double thumb_top)
{
	Rect track = self.bar_track(place);
	int room = track.height - self.bar_thumb(place, terminal).height;
	if (room <= 0) return 0;
	double position = math::clamp((thumb_top - track.y) / room, 0.0, 1.0);
	return terminal.grid.history - (sz)math::round(position * terminal.grid.history);
}

<* The cell at a position, clamped to the grid. *>
fn Position View.cell_at(&self, Place* place, double x, double y)
{
	return {
		math::clamp((int)math::floor((x - place.left) / self.cell_width), 0, place.columns - 1),
		math::clamp((int)math::floor((y - place.top) / self.cell_height), 0, place.rows - 1),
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
fn void View.draw_row(&self, Framebuffer* target, Place* place, Terminal* terminal, int row, CursorLook* cursor)
{
	Rect area = gfx::clip(self.row_area(place, row), target.width, target.height);
	if (!area.width) return;
	// Everything is clipped to the row, so that no glyph can leave traces in a neighbour.
	Framebuffer strip = { &target.row(area.y)[area.x], area.width, area.height, target.stride };
	Canvas canvas = { &strip, self.kernels };

	sz y = row - terminal.view;
	Line* line = terminal.grid.line(y);
	Cell[] cells = line.cells[:line.used];
	bool has_cursor = cursor.visible && y == cursor.y;
	bool block = has_cursor && cursor.focused && cursor.shape == BLOCK;
	int columns = place.columns;
	self.choose_colors(terminal, cells, terminal.grid.pushed + y, columns);
	bool wide_cursor = has_cursor && line.at(cursor.x).flags & term::WIDE;
	if (block)
	{
		self.background[cursor.x] = cursor.color;
		self.foreground[cursor.x] = terminal.palette.background;
		if (wide_cursor) self.background[cursor.x + 1] = cursor.color;
	}

	int width = self.cell_width;
	int height = self.cell_height;
	bool has_images = terminal.images.placements.len() != 0;
	sz number = terminal.grid.pushed + y;
	uint empty = terminal.modes.reverse_screen ? terminal.palette.foreground : terminal.palette.background;
	if (has_images)
	{
		canvas.fill_rect({ 0, 0, columns * width, height }, empty);
		self.draw_images(&canvas, terminal, number, int::min, term::BEHIND_BACKGROUNDS - 1);
	}
	for (int x = 0; x < columns;)
	{
		uint color = self.background[x];
		int start = x;
		while (x < columns && self.background[x] == color) x++;
		if (has_images && color == empty) continue;
		canvas.fill_rect({ start * width, 0, (x - start) * width, height }, color);
	}
	if (has_images)
	{
		self.draw_images(&canvas, terminal, number, term::BEHIND_BACKGROUNDS, -1);
		if (block) canvas.fill_rect({ cursor.x * width, 0, wide_cursor ? 2 * width : width, height }, cursor.color);
	}
	Font* font = &self.font;
	int run_end;
	foreach (int x, &cell : cells)
	{
		uint color = self.foreground[x];
		if (terminal.is_placeholder(cell.codepoint)) continue;
		if (cell.codepoint > ' ' && !(cell.flags & term::HIDDEN) && x >= run_end)
		{
			FontStyle style = FontStyle::from_ordinal((cell.flags & term::BOLD ? 1 : 0) + (cell.flags & term::ITALIC ? 2 : 0));
			int cell_count = cell.flags & term::WIDE ? 2 : 1;
			Glyph* glyph;
			if (self.ligatures && is_operator(cell.codepoint))
			{
				uint[text::MAX_RUN] run @noinit;
				int length = self.operator_run(cells, x, has_cursor ? cursor.x : -1, &run);
				if (length > 1) glyph = font.ligature(run[:length], style);
				if (glyph) run_end = x + length;
			}
			switch
			{
				case glyph != null:
					break;
				case cell.codepoint & term::CLUSTER != 0:
					glyph = font.cluster(terminal.clusters.get(cell.codepoint), cell_count, style);
				default:
					glyph = font.glyph(cell.codepoint, cell_count, style);
			}
			font.draw_glyph(&canvas, glyph, x * width, 0, color, cell.flags & term::DIM ? DIM_OPACITY : 255);
		}
		uint link = cell.flags >> term::LINK_SHIFT;
		// Cells without a link have number 0, and so has the hovered link if there is none.
		bool hovered = link && link == self.hovered_link;
		if (cell.flags & term::UNDERLINE || hovered)
		{
			self.underline(&canvas, x, hovered ? 0 : cell.flags & term::UNDERLINE_STYLE, color);
		}
		if (cell.flags & term::STRIKE) canvas.fill_rect({ x * width, font.ascent * 2 / 3, width, font.line_thickness }, color);
	}
	if (terminal.images.virtual_count) self.draw_placeholders(&canvas, terminal, cells);
	if (has_images) self.draw_images(&canvas, terminal, number, 0, int::max);
	if (!has_cursor || block) return;

	Rect box = { cursor.x * width, 0, wide_cursor ? 2 * width : width, height };
	int thickness = math::max(self.scale.pixels(2), height / 10);
	switch
	{
		case !cursor.focused:
			canvas.outline(box, cursor.color, math::max(self.scale.pixels(1), 1));
		case cursor.shape == BAR:
			canvas.fill_rect({ box.x, 0, thickness, height }, cursor.color);
		default:
			canvas.fill_rect({ box.x, height - thickness, box.width, thickness }, cursor.color);
	}
}

<* Patterns depend on the position in the row, so they continue from cell to cell. *>
fn void View.underline(&self, Canvas* canvas, int column, uint style, uint color)
{
	int width = self.cell_width;
	int x = column * width;
	int thickness = self.font.line_thickness;
	int y = self.font.underline;
	switch (style)
	{
		case term::UNDERLINE_DOUBLE:
			// The second line below the first one, or above it if there is no room.
			int second = y + 2 * thickness;
			if (second + thickness > self.cell_height) second = y - 2 * thickness;
			canvas.fill_rect({ x, second, width, thickness }, color);
			canvas.fill_rect({ x, y, width, thickness }, color);
		case term::UNDERLINE_CURLY:
			// A zigzag of 45 degrees with a whole number of periods in each cell.
			int amplitude = math::max(math::min(self.cell_height - y - thickness, width / 4), 1);
			for (int i = 0; i < width; i++)
			{
				int phase = i * 4 * amplitude / width % (2 * amplitude);
				int offset = phase < amplitude ? phase : 2 * amplitude - phase;
				canvas.fill_rect({ x + i, y + offset - math::max(y + amplitude + thickness - self.cell_height, 0), 1, thickness }, color);
			}
		case term::UNDERLINE_DOTTED:
			for (int i = x - x % (2 * thickness); i < x + width; i += 2 * thickness)
			{
				int start = math::max(i, x);
				canvas.fill_rect({ start, y, math::min(i + thickness, x + width) - start, thickness }, color);
			}
		case term::UNDERLINE_DASHED:
			canvas.fill_rect({ x, y, (width + 1) / 3, thickness }, color);
			canvas.fill_rect({ x + width - width / 3, y, width / 3, thickness }, color);
		default:
			canvas.fill_rect({ x, y, width, thickness }, color);
	}
}

<* Shows a line of ASCII over the last row. If it is too long, the end is left out and marked. *>
fn void View.draw_status(&self, Framebuffer* target, Place* place, String text)
{
	Rect area = gfx::clip(self.row_area(place, place.rows - 1), target.width, target.height);
	int columns = area.width / self.cell_width;
	if (columns < 2 || !text.len) return;
	int length = (int)math::min(text.len, (sz)columns - 1);
	Framebuffer strip = { &target.row(area.y)[area.x], area.width, area.height, target.stride };
	Canvas canvas = { &strip, self.kernels };
	canvas.fill_rect({ 0, 0, (length + 1) * self.cell_width, area.height }, STATUS_BACKGROUND);
	for (int i = 0; i < length; i++)
	{
		bool cut = i == length - 1 && length < text.len;
		self.font.draw_glyph(&canvas, self.font.glyph(cut ? 0x2026 : text[i]), i * self.cell_width + self.cell_width / 2, 0, STATUS_TEXT);
	}
}

<* The ASCII characters that fonts for programming have ligatures of. *>
fn bool is_operator(uint codepoint) @private
{
	return codepoint > ' ' && codepoint < 0x7F && !((char)codepoint).is_alnum();
}

<*
 Collects the operators from `x` on that look the same. The cell of the cursor stays on its own, so
 that what is edited can be seen.
 @return "Their number, 1 if there are more than fit"
*>
fn int View.operator_run(&self, Cell[] cells, int x, int cursor, uint[text::MAX_RUN]* run)
{
	int end = x;
	const ushort LOOK = term::BOLD | term::ITALIC | term::DIM | term::HIDDEN;
	while (end < cells.len && is_operator(cells[end].codepoint) && self.foreground[end] == self.foreground[x]
		&& (cells[end].flags ^ cells[x].flags) & LOOK == 0 && end != cursor)
	{
		if (end - x == text::MAX_RUN) return 1;
		(*run)[end - x] = cells[end].codepoint;
		end++;
	}
	return end - x;
}

<* Resolves the colors and attributes of a row into `foreground` and `background`. *>
fn void View.choose_colors(&self, Terminal* terminal, Cell[] cells, sz number, int columns)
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
		if (cell.flags & term::DIM) foreground = blend(foreground, background, DIM_OPACITY);
		if (selected && terminal.is_selected(number, x)) background = self.selection_color;
		self.foreground[x] = foreground;
		self.background[x] = background;
	}
	for (int x = (int)cells.len; x < columns; x++)
	{
		self.foreground[x] = default_foreground;
		self.background[x] = selected && terminal.is_selected(number, x) ? self.selection_color : default_background;
	}
	foreach (&match : self.matches)
	{
		if (number < match.start.line || number > match.end.line) continue;
		int from = number == match.start.line ? match.start.x : 0;
		int to = number == match.end.line ? match.end.x + 1 : columns;
		uint found = blend(palette.colors[3], default_background, MATCH_OPACITY);
		for (int x = from; x < math::min(to, columns); x++) if (!terminal.is_selected(number, x)) self.background[x] = found;
	}
}
