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
	int width = TITLE_BUTTON_WIDTH * view.scale;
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
	int scale = view.scale;
	Framebuffer strip = *target;
	strip.height = math::min(view.title_height, target.height);
	Canvas canvas = { &strip, view.kernels };
	canvas.fill_rect({ 0, 0, view.width, view.title_height }, TITLE_BACKGROUND);
	canvas.horizontal_line(0, view.title_height - scale, view.width, TITLE_HOVER, scale);

	uint color = self.focused ? TITLE_TEXT : TITLE_TEXT_INACTIVE;
	Font* font = &view.fonts[self.focused ? 1 : 0];
	int margin = (BUTTON_COUNT * TITLE_BUTTON_WIDTH + 12) * scale;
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
		if (try glyph = font.glyph(codepoint, cells))
		{
			canvas.draw_mask(x + glyph.left, y + font.ascent - glyph.top, glyph.coverage, glyph.width, glyph.height, color);
		}
		x += cells * font.advance;
		available -= cells;
	}

	foreach (button : TitleButton::values)
	{
		if (button == NONE) continue;
		Rect area = button_area(view, button);
		bool hovered = self.hovered == button;
		uint background = hovered ? (button == CLOSE ? CLOSE_HOVER : TITLE_HOVER) : TITLE_BACKGROUND;
		canvas.fill_rect({ area.x, 0, area.width, area.height - scale }, background);
		draw_symbol(&canvas, area, button, scale, hovered ? 0xFFFFFF : color, background, self.maximized);
	}
}

fn int title_cells(String title) @private
{
	int cells;
	while (title.len) cells += unicode::width(text::next_codepoint(&title));
	return cells;
}

fn void draw_symbol(Canvas* canvas, Rect area, TitleButton button, int scale, uint color, uint background, bool maximized) @private
{
	int size = 10 * scale;
	int x = area.x + (area.width - size) / 2;
	int y = area.y + (area.height - size) / 2;
	switch (button)
	{
		case MINIMIZE:
			canvas.fill_rect({ x, y + size - 2 * scale, size, scale }, color);
		case MAXIMIZE:
			if (!maximized)
			{
				canvas.outline({ x, y, size, size }, color, scale);
				break;
			}
			// Two overlapping windows.
			int shift = 2 * scale;
			canvas.outline({ x + shift, y, size - shift, size - shift }, color, scale);
			canvas.fill_rect({ x, y + shift, size - shift, size - shift }, background);
			canvas.outline({ x, y + shift, size - shift, size - shift }, color, scale);
		case CLOSE:
			for (int i = 0; i < size; i++)
			{
				canvas.fill_rect({ x + i, y + i, scale, scale }, color);
				canvas.fill_rect({ x + size - 1 - i, y + i, scale, scale }, color);
			}
		default:
			break;
	}
}
