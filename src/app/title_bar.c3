<* The title bar drawn by the window itself where the compositor provides none, as on GNOME. *>
module bt::app;
import std::math @norecurse;
import bt::gfx, bt::text, bt::term, bt::unicode;

enum TitleButton
{
	NONE,
	MINIMIZE,
	MAXIMIZE,
	CLOSE,
}

const uint TITLE_BACKGROUND @private = 0x1A2029;
const uint TITLE_TEXT @private = 0xC9D1DC;
const uint TITLE_TEXT_INACTIVE @private = 0x6B7788;
const uint TITLE_HOVER @private = 0x2C3644;
const uint CLOSE_HOVER @private = 0xC94F4F;
const int TITLE_BUTTON_WIDTH @private = 40;
const int BUTTON_COUNT @private = 3;

struct TitleBar
{
	bool focused;
	bool maximized;
	TitleButton hovered;
}

<* The area of a button in physical pixels. *>
fn Rect button_area(View* view, TitleButton button) @private
{
	int width = view.scale.pixels(TITLE_BUTTON_WIDTH);
	int from_right = BUTTON_COUNT + 1 - button.ordinal;
	return { view.width - from_right * width, 0, width, view.title_height };
}

fn bool contains(Rect rect, double x, double y) @private
{
	int right = rect.x + rect.width;
	int bottom = rect.y + rect.height;
	return x >= rect.x && x < right && y >= rect.y && y < bottom;
}

fn TitleButton button_at(View* view, double x, double y)
{
	foreach (button : TitleButton::values)
	{
		if (button == NONE) continue;
		Rect area = button_area(view, button);
		if (contains(area, x, y)) return button;
	}
	return NONE;
}

fn void TitleBar.draw(&self, View* view, Framebuffer* target, String title)
{
	int line = math::max(view.scale.pixels(1), 1);
	Framebuffer strip = *target;
	strip.height = math::min(view.title_height, target.height);
	Canvas canvas = { &strip, view.kernels };
	canvas.fill_rect({ 0, 0, view.width, view.title_height }, TITLE_BACKGROUND);
	canvas.horizontal_line(0, view.title_height - line, view.width, TITLE_HOVER, line);

	uint color = self.focused ? TITLE_TEXT : TITLE_TEXT_INACTIVE;
	Font* font = &view.font;
	FontStyle style = self.focused ? BOLD : REGULAR;
	int margin = view.scale.pixels(BUTTON_COUNT * TITLE_BUTTON_WIDTH + 12);
	int available = math::max(view.width - 2 * margin, 0) / font.advance;
	int width = title_cells(title);
	int column = math::max(available - width, 0) / 2;
	int y = (view.title_height - font.line_height) / 2;
	int x = margin + (math::max(view.width - 2 * margin, 0) - math::min(width, available) * font.advance) / 2;
	while (title.len && available > 0)
	{
		uint codepoint = text::next_codepoint(&title);
		int cells = unicode::width(codepoint);
		if (!cells) continue;
		if (width > available && available <= cells) codepoint = 0x2026; // no room for the rest: an ellipsis
		font.draw_glyph(&canvas, font.glyph(codepoint, cells, style), x, y, color);
		x += cells * font.advance;
		available -= cells;
	}

	foreach (button : TitleButton::values)
	{
		if (button == NONE) continue;
		Rect area = button_area(view, button);
		bool hovered = self.hovered == button;
		uint background = hovered ? (button == CLOSE ? CLOSE_HOVER : TITLE_HOVER) : TITLE_BACKGROUND;
		canvas.fill_rect({ area.x, 0, area.width, area.height - line }, background);
		draw_symbol(&canvas, area, button, view.scale.pixels(10), line, hovered ? 0xFFFFFF : color, background, self.maximized);
	}
}

fn int title_cells(String title) @private
{
	int cells;
	while (title.len) cells += unicode::width(text::next_codepoint(&title));
	return cells;
}

fn void draw_symbol(Canvas* canvas, Rect area, TitleButton button, int size, int line, uint color, uint background, bool maximized) @private
{
	int x = area.x + (area.width - size) / 2;
	int y = area.y + (area.height - size) / 2;
	switch (button)
	{
		case MINIMIZE:
			canvas.fill_rect({ x, y + size - 2 * line, size, line }, color);
		case MAXIMIZE:
			if (!maximized)
			{
				canvas.outline({ x, y, size, size }, color, line);
				break;
			}
			// Two overlapping windows.
			int shift = 2 * line;
			canvas.outline({ x + shift, y, size - shift, size - shift }, color, line);
			canvas.fill_rect({ x, y + shift, size - shift, size - shift }, background);
			canvas.outline({ x, y + shift, size - shift, size - shift }, color, line);
		case CLOSE:
			for (int i = 0; i < size; i++)
			{
				canvas.fill_rect({ x + i, y + i, line, line }, color);
				canvas.fill_rect({ x + size - 1 - i, y + i, line, line }, color);
			}
		default:
			break;
	}
}
