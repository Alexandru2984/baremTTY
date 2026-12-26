<* Layout and drawing of the demonstration scene. All constants are logical pixels. *>
module bt::app;
import bt::gfx, bt::text, bt::platform, bt::diag, bt::stats;

const uint BACKGROUND @private = 0x10141A;
const uint HEADER     @private = 0x1A2029;
const uint GRID       @private = 0x1D242E;
const uint BORDER     @private = 0x2C3644;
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

<* Scales logical coordinates to framebuffer pixels while drawing. *>
struct Painter @private
{
	Canvas* canvas;
	int scale;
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
	self.canvas.outline(self.scaled(x, y, width, height), rgb, thickness * self.scale);
}

fn int Painter.text(&self, Font* font, int x, int y, String content, uint rgb)
{
	return text::draw(self.canvas, font, x * self.scale, y * self.scale, content, rgb);
}

fn Rect Painter.scaled(&self, int x, int y, int width, int height)
{
	return { x * self.scale, y * self.scale, width * self.scale, height * self.scale };
}

fn void draw_scene(Demo* demo, Canvas* canvas, FrameInfo info) @private
{
	Painter painter = { canvas, info.scale };
	uint accent = ACCENTS[demo.accent];

	canvas.clear(BACKGROUND);
	for (int x = 0; x < info.width; x += MARGIN) canvas.vertical_line(x * info.scale, 0, canvas.target.height, GRID);
	for (int y = 0; y < info.height; y += MARGIN) canvas.horizontal_line(0, y * info.scale, canvas.target.width, GRID);

	painter.fill(0, 0, info.width, HEADER_HEIGHT, HEADER);
	painter.fill(0, HEADER_HEIGHT, info.width, 3, demo.focused ? accent : BORDER);
	painter.text(&demo.title, MARGIN, 11, "baremTTY — From Assembly to Pixels", TEXT);

	draw_info(demo, &painter, info);
	draw_swatches(demo, &painter);
	draw_shapes(demo, &painter, accent);
	draw_input_line(demo, &painter, info, accent);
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
	info_row(demo, painter, &y, "Window", string::bformat(&buffer, "%d x %d, scale %d", info.width, info.height, info.scale));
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

<* @return? NOTHING_HIT *>
fn int? swatch_at(double x, double y)
{
	if (y < SWATCH_TOP || y >= SWATCH_TOP + SWATCH_SIZE) return NOTHING_HIT~;
	foreach (i, color : ACCENTS)
	{
		double left = swatch_x(i);
		if (x >= left && x < left + SWATCH_SIZE) return (int)i;
	}
	return NOTHING_HIT~;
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

fn void draw_input_line(Demo* demo, Painter* painter, FrameInfo info, uint accent) @private
{
	int y = SHAPES_TOP + 152;
	int pen = painter.text(&demo.body, MARGIN, y, "> ", accent);
	pen = text::draw(painter.canvas, &demo.body, pen, y * info.scale, demo.typed(), TEXT);
	if (demo.focused) painter.canvas.fill_rect({ pen, y * info.scale, demo.body.advance, demo.body.line_height }, accent);
	painter.text(&demo.body, MARGIN, y + 32, "Type text. Left/Right or a click picks the color. Escape quits.", TEXT_DIM);
	painter.text(&demo.body, MARGIN, y + 54, "Drag the header to move the window and its edges to resize it.", TEXT_DIM);
}

fn void draw_pointer(Demo* demo, Painter* painter, FrameInfo info, uint accent) @private
{
	int x = (int)demo.pointer_x;
	int y = (int)demo.pointer_y;
	uint translucent = 0x60000000 | accent;
	painter.blend(0, y, info.width, 1, translucent);
	painter.blend(x, 0, 1, info.height, translucent);
}
