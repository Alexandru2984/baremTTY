<* Layout and drawing of the demonstration scene. All constants are logical pixels. *>
module bt::demo;
import std::math @norecurse;
import bt::app, bt::gfx, bt::text, bt::platform, bt::diag, bt::stats;

const uint BACKGROUND @private = 0x10141A;
const uint HEADER     @private = 0x1A2029;
const uint GRID       @private = 0x1D242E;
const uint BORDER     @private = 0x2C3644;
const uint PANEL      @private = 0x0B0E13;
const uint THUMB      @private = 0x56657A;
const uint TEXT       @private = 0xD7DEE8;
const uint TEXT_DIM   @private = 0x8A96A8;

const uint[*] ACCENTS = { 0x4FC3F7, 0x81C784, 0xFFD54F, 0xFF8A65, 0xE57373, 0xBA68C8, 0x7986CB, 0x90A4AE };
const int ACCENT_COUNT = ACCENTS.len;

const int HEADER_HEIGHT = 56;
const int MARGIN @private = 24;
const int INFO_TOP @private = 80;
const int INFO_LABEL_WIDTH @private = 136;
const int SWATCH_TOP @private = 272;
const int SWATCH_SIZE @private = 32;
const int SWATCH_GAP @private = 8;
const int SHAPES_TOP @private = 328;
const int HELP_TOP @private = 472;
const int PANEL_LEFT @private = 520;
const int PANEL_MIN_WIDTH @private = 280;
const int PANEL_MIN_HEIGHT @private = 120;
const int PANEL_PADDING @private = 8;
const int BAR_WIDTH @private = 10;
const int CURSOR_GAP @private = 12;

<* Scales logical coordinates to framebuffer pixels while drawing. *>
struct Painter @private
{
	Canvas* canvas;
	Scale scale;
}

fn void Painter.fill(&self, int x, int y, int width, int height, uint rgb)
{
	self.canvas.fill_rect(self.scaled(x, y, width, height), rgb);
}

fn void Painter.blend(&self, int x, int y, int width, int height, uint argb)
{
	self.canvas.blend_rect(self.scaled(x, y, width, height), argb);
}

fn void Painter.outline(&self, int x, int y, int width, int height, uint rgb, int thickness = 1)
{
	self.canvas.outline(self.scaled(x, y, width, height), rgb, math::max(self.scale.pixels(thickness), 1));
}

fn int Painter.text(&self, Font* font, int x, int y, String content, uint rgb)
{
	return text::draw(self.canvas, font, self.scale.pixels(x), self.scale.pixels(y), content, rgb);
}

fn Rect Painter.scaled(&self, int x, int y, int width, int height)
{
	// Neighbors share their edge at any scale.
	int left = self.scale.pixels(x);
	int top = self.scale.pixels(y);
	return { left, top, self.scale.pixels(x + width) - left, self.scale.pixels(y + height) - top };
}

fn Rect Painter.scaled_rect(&self, Rect rect) => self.scaled(rect.x, rect.y, rect.width, rect.height);

fn void draw_scene(Demo* demo, Canvas* canvas, FrameInfo info) @private
{
	Painter painter = { canvas, info.scale };
	uint accent = ACCENTS[demo.accent];

	canvas.clear(BACKGROUND);
	for (int x = 0; x < info.width; x += MARGIN) canvas.vertical_line(info.scale.pixels(x), 0, canvas.target.height, GRID);
	for (int y = 0; y < info.height; y += MARGIN) canvas.horizontal_line(0, info.scale.pixels(y), canvas.target.width, GRID);

	painter.fill(0, 0, info.width, HEADER_HEIGHT, HEADER);
	painter.fill(0, HEADER_HEIGHT, info.width, 3, demo.focused ? accent : BORDER);
	painter.text(&demo.title, MARGIN, 11, "baremTTY — From Assembly to Pixels", TEXT);

	draw_info(demo, &painter, info);
	draw_swatches(demo, &painter);
	draw_shapes(demo, &painter, accent);
	draw_help(demo, &painter, info);
	draw_text_panel(demo, &painter, info, accent);
	if (demo.pointer_inside) draw_pointer(demo, &painter, info, accent);
	painter.outline(0, 0, info.width, info.height, BORDER);
}

fn void draw_info(Demo* demo, Painter* painter, FrameInfo info) @private
{
	Framebuffer* target = painter.canvas.target;
	Metrics* metrics = &demo.window.metrics;
	Summary render = metrics.render_time.summary();

	int y = INFO_TOP;
	// Formatted on the stack: drawing a frame does not allocate.
	char[160] buffer;
	info_row(demo, painter, &y, "Renderer", "software, wl_shm XRGB8888");
	info_row(demo, painter, &y, "CPU path", demo.kernels.name);
	info_row(demo, painter, &y, "Window", string::bformat(&buffer, "%d x %d, scale %.4g", info.width, info.height, info.scale.factor()));
	info_row(demo, painter, &y, "Framebuffer", string::bformat(&buffer, "%d x %d, stride %d bytes", target.width, target.height, target.stride));
	info_row(demo, painter, &y, "Render time", string::bformat(&buffer, "last %.3f ms, median %.3f ms",
		milliseconds(metrics.render_time.last()), milliseconds(render.median)));
	info_row(demo, painter, &y, "Frames", string::bformat(&buffer, "%d submitted, %d resizes", metrics.frames_submitted, metrics.resizes));
	info_row(demo, painter, &y, "Shared memory", string::bformat(&buffer, "%d KiB in use", metrics.buffer_bytes / 1024));
}

fn void info_row(Demo* demo, Painter* painter, int* y, String label, String value) @private
{
	painter.text(&demo.body, MARGIN, *y, label, TEXT_DIM);
	painter.text(&demo.body, MARGIN + INFO_LABEL_WIDTH, *y, value, TEXT);
	*y += 24;
}

fn double milliseconds(long nanoseconds) @private => (double)nanoseconds / 1_000_000.0;

fn int swatch_x(sz index) @private => MARGIN + (int)index * (SWATCH_SIZE + SWATCH_GAP);

<* @return? app::NOTHING_HIT *>
fn int? swatch_at(double x, double y)
{
	if (y < SWATCH_TOP || y >= SWATCH_TOP + SWATCH_SIZE) return app::NOTHING_HIT~;
	foreach (i, color : ACCENTS)
	{
		double left = swatch_x(i);
		if (x >= left && x < left + SWATCH_SIZE) return (int)i;
	}
	return app::NOTHING_HIT~;
}

fn void draw_swatches(Demo* demo, Painter* painter) @private
{
	int hovered = -1;
	if (demo.pointer_inside) hovered = swatch_at(demo.pointer_x, demo.pointer_y) ?? -1;
	foreach (i, color : ACCENTS)
	{
		painter.fill(swatch_x(i), SWATCH_TOP, SWATCH_SIZE, SWATCH_SIZE, color);
		if (i == hovered) painter.blend(swatch_x(i), SWATCH_TOP, SWATCH_SIZE, SWATCH_SIZE, 0x50FFFFFF);
		if (i == demo.accent) painter.outline(swatch_x(i) - 3, SWATCH_TOP - 3, SWATCH_SIZE + 6, SWATCH_SIZE + 6, TEXT, 2);
	}
}

fn void draw_shapes(Demo* demo, Painter* painter, uint accent) @private
{
	// Three overlapping translucent squares.
	painter.blend(MARGIN, SHAPES_TOP, 96, 96, 0xA0E53935);
	painter.blend(MARGIN + 40, SHAPES_TOP + 32, 96, 96, 0xA043A047);
	painter.blend(MARGIN + 80, SHAPES_TOP, 96, 96, 0xA01E88E5);

	// The accent color over a black and white checkerboard, from transparent to opaque.
	const int STEPS = 16;
	const int CELL = 16;
	int left = MARGIN + 216;
	for (int i = 0; i < STEPS; i++)
	{
		for (int row = 0; row < 4; row++)
		{
			painter.fill(left + i * CELL, SHAPES_TOP + row * CELL, CELL, CELL, (i + row) % 2 ? 0xFFFFFF : 0x000000);
		}
		painter.blend(left + i * CELL, SHAPES_TOP, CELL, 4 * CELL, (uint)(i * 17) << 24 | accent);
	}
	painter.outline(left, SHAPES_TOP, STEPS * CELL, 4 * CELL, BORDER);

	// Moves only during the frame pacing test.
	int position = demo.animation_step * 4 % (STEPS * CELL - 32);
	painter.fill(left, SHAPES_TOP + 88, STEPS * CELL, 8, HEADER);
	painter.fill(left + position, SHAPES_TOP + 84, 32, 16, accent);
}

fn void draw_help(Demo* demo, Painter* painter, FrameInfo info) @private
{
	const String[*] LINES = {
		"Type, or paste with Ctrl+V. The arrows or a click",
		"move the cursor, with Ctrl by words. Ctrl+Backspace",
		"deletes a word. Alt+Left/Right or a swatch picks the",
		"color. The wheel or the bar scrolls. Drag the header",
		"to move, an edge to resize. Escape quits.",
	};
	foreach (i, line : LINES) painter.text(&demo.body, MARGIN, HELP_TOP + (int)i * 20, line, TEXT_DIM);
}

<*
 Logical position of the text panel: to the right of everything else, or at the bottom if the
 window is too narrow for that. There it may cover other parts to keep a useful height.
*>
fn Rect text_panel(int width, int height)
{
	if (width >= PANEL_LEFT + PANEL_MIN_WIDTH + MARGIN)
	{
		return { PANEL_LEFT, INFO_TOP, width - PANEL_LEFT - MARGIN, math::max(height - INFO_TOP - MARGIN, 1) };
	}
	int bottom = height - MARGIN;
	int top = math::max(math::min(HELP_TOP, bottom - PANEL_MIN_HEIGHT), HEADER_HEIGHT + PANEL_PADDING);
	return { MARGIN, top, math::max(width - 2 * MARGIN, 1), math::max(bottom - top, 1) };
}

<* The part of the panel for text. The gap to the bar has room for a cursor behind a full row. *>
fn Rect text_cells(Rect panel)
{
	Rect bar = scroll_bar(panel);
	int x = panel.x + PANEL_PADDING;
	return { x, bar.y, math::max(bar.x - CURSOR_GAP - x, 1), bar.height };
}

fn bool contains(Rect rect, double x, double y)
{
	int right = rect.x + rect.width;
	int bottom = rect.y + rect.height;
	return x >= rect.x && x < right && y >= rect.y && y < bottom;
}

fn Rect scroll_bar(Rect panel)
{
	return { panel.x + panel.width - PANEL_PADDING - BAR_WIDTH, panel.y + PANEL_PADDING, BAR_WIDTH, math::max(panel.height - 2 * PANEL_PADDING, 1) };
}

<* The bar can be grabbed a little next to it, too. *>
fn bool over_scroll_bar(Rect bar, double x, double y)
{
	return contains({ bar.x - PANEL_PADDING, bar.y, bar.width + 2 * PANEL_PADDING, bar.height }, x, y);
}

fn void draw_text_panel(Demo* demo, Painter* painter, FrameInfo info, uint accent) @private
{
	Rect panel = text_panel(info.width, info.height);
	Rect bar = scroll_bar(panel);
	painter.fill(panel.x, panel.y, panel.width, panel.height, PANEL);
	painter.outline(panel.x, panel.y, panel.width, panel.height, demo.focused ? accent : BORDER);

	Font* font = &demo.body;
	TextArea* area = &demo.area;
	Rect cells = painter.scaled_rect(text_cells(panel));
	int columns = math::max(cells.width / font.advance, 1);
	int visible = math::max(cells.height / font.line_height, 1);
	area.layout(columns, visible);

	int y = cells.y;
	sz end = math::min(area.first_visible + visible, area.rows.len());
	for (sz i = area.first_visible; i < end; i++)
	{
		text::draw(painter.canvas, font, cells.x, y, area.row(i), accent);
		y += font.line_height;
	}
	if (area.cursor_in_view()) draw_cursor(demo, painter, cells, accent);

	Thumb thumb = area.thumb(bar.height);
	bool highlighted = demo.dragging_bar || (demo.pointer_inside && over_scroll_bar(bar, demo.pointer_x, demo.pointer_y));
	painter.fill(bar.x, bar.y, bar.width, bar.height, HEADER);
	painter.fill(bar.x, bar.y + thumb.offset, bar.width, thumb.length, highlighted ? accent : THUMB);
}

<* A block with the character under it inverted, or just its outline without keyboard focus. *>
fn void draw_cursor(Demo* demo, Painter* painter, Rect cells, uint accent) @private
{
	Font* font = &demo.body;
	TextArea* area = &demo.area;
	int x = cells.x + (int)area.cursor_column() * font.advance;
	int y = cells.y + (int)(area.cursor_row() - area.first_visible) * font.line_height;
	Rect block = { x, y, font.advance, font.line_height };
	if (!demo.focused)
	{
		painter.canvas.outline(block, accent, math::max(painter.scale.pixels(1), 1));
		return;
	}
	painter.canvas.fill_rect(block, accent);
	String under = area.text()[area.cursor:area.next(area.cursor) - area.cursor];
	if (under != "\n") text::draw(painter.canvas, font, x, y, under, PANEL);
}

fn void draw_pointer(Demo* demo, Painter* painter, FrameInfo info, uint accent) @private
{
	int x = (int)demo.pointer_x;
	int y = (int)demo.pointer_y;
	uint translucent = 0x60000000 | accent;
	painter.blend(0, y, info.width, 1, translucent);
	painter.blend(x, 0, 1, info.height, translucent);
}
