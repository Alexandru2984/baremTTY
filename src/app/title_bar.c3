<*
 The title bar drawn by the window itself where the compositor provides none, as on GNOME. Several tabs share it,
 and get a bar without the buttons of the window elsewhere.
*>
module bt::app;
import std::math @norecurse;
import bt::gfx, bt::text, bt::term, bt::unicode;

enum TitleButton
{
	NONE,
	MINIMIZE,
	MAXIMIZE,
	CLOSE,
	NEW_TAB,
}

const uint TITLE_BACKGROUND @private = 0x1A2029;
const uint TITLE_TEXT @private = 0xC9D1DC;
const uint TITLE_TEXT_INACTIVE @private = 0x6B7788;
const uint TITLE_HOVER @private = 0x2C3644;
const uint CLOSE_HOVER @private = 0xC94F4F;
const uint TAB_TEXT @private = 0x9AA6B6;
const uint TAB_ACCENT @private = 0x4FA3E0;
const uint TAB_BELL @private = 0xE5B454;
// In logical pixels.
const int TITLE_BUTTON_WIDTH @private = 40;
const int TAB_WIDTH @private = 220;
const int TAB_PADDING @private = 10;
<* At the right side of a tab, for its mark or the cross. *>
const int TAB_END @private = 26;
<* Narrower ones have no cross, so that something else remains to click on. *>
const int TAB_WITH_CROSS @private = 80;
const int BUTTON_COUNT @private = 3;

<* What is at some position of the title bar. *>
struct TitlePlace
{
	TitleButton button;
	<* Counted from 1, 0 for none. *>
	int tab;
	<* The cross of the tab. *>
	bool cross;
}

fn bool TitlePlace.equals(self, TitlePlace other) @operator(==)
{
	return self.button == other.button && self.tab == other.tab && self.cross == other.cross;
}

struct TitleBar
{
	bool focused;
	bool maximized;
	TitlePlace hovered;
}

struct TabLook
{
	String title;
	TabMark mark;
	bool shown;
	<* Of the server to which it is connected. *>
	uint color;
	bool colored;
}

fn bool contains(Rect rect, double x, double y) @private
{
	int right = rect.x + rect.width;
	int bottom = rect.y + rect.height;
	return x >= rect.x && x < right && y >= rect.y && y < bottom;
}

<* The area of a button in physical pixels. *>
fn Rect button_area(View* view, TitleButton button) @private
{
	int width = view.scale.pixels(TITLE_BUTTON_WIDTH);
	if (button == NEW_TAB) return { view.tab_count > 1 ? view.tab_count * tab_area(view, 0).width : 0, 0, width, view.title_height };
	if (view.bare) return {};
	int from_right = BUTTON_COUNT + 1 - button.ordinal;
	return { view.width - from_right * width, 0, width, view.title_height };
}

<* The area of one of several tabs. *>
fn Rect tab_area(View* view, int index) @private
{
	// Next to the buttons there is always some room to take hold of the window.
	int taken = view.scale.pixels(TITLE_BUTTON_WIDTH) * (view.bare ? 1 : BUTTON_COUNT + 2);
	int width = math::clamp((view.width - taken) / view.tab_count, 1, view.scale.pixels(TAB_WIDTH));
	return { index * width, 0, width, view.title_height };
}

<* Where the cross of a tab is, without an area if there is no room for it. *>
fn Rect cross_area(View* view, Rect tab) @private
{
	if (tab.width < view.scale.pixels(TAB_WITH_CROSS)) return {};
	int width = view.scale.pixels(TAB_END);
	return { tab.x + tab.width - width, tab.y, width, tab.height };
}

fn TitlePlace title_place_at(View* view, double x, double y)
{
	foreach (button : TitleButton::values)
	{
		if (button != NONE && contains(button_area(view, button), x, y)) return { .button = button };
	}
	for (int i = 0; view.tab_count > 1 && i < view.tab_count; i++)
	{
		Rect area = tab_area(view, i);
		if (contains(area, x, y)) return { .tab = i + 1, .cross = contains(cross_area(view, area), x, y) };
	}
	return {};
}

fn void TitleBar.draw(&self, View* view, Framebuffer* target, TabLook[] tabs, uint terminal_background)
{
	int line = math::max(view.scale.pixels(1), 1);
	Framebuffer strip = *target;
	strip.height = math::min(view.title_height, target.height);
	Canvas canvas = { &strip, view.kernels };
	canvas.fill_rect({ 0, 0, view.width, view.title_height }, TITLE_BACKGROUND);
	canvas.horizontal_line(0, view.title_height - line, view.width, TITLE_HOVER, line);

	uint color = self.focused ? TITLE_TEXT : TITLE_TEXT_INACTIVE;
	if (tabs.len > 1)
	{
		foreach (int i, &tab : tabs) self.draw_tab(view, &canvas, i, tab, terminal_background);
	}
	else
	{
		Font* font = &view.font;
		int margin = view.scale.pixels(BUTTON_COUNT * TITLE_BUTTON_WIDTH + 12);
		int room = math::max(view.width - 2 * margin, 0);
		int available = room / font.advance;
		int width = title_cells(tabs[0].title);
		draw_title(view, &canvas, tabs[0].title, margin + (room - math::min(width, available) * font.advance) / 2, available, self.focused ? BOLD : REGULAR, color);
	}

	foreach (button : TitleButton::values)
	{
		Rect area = button_area(view, button);
		if (button == NONE || !area.width) continue;
		bool hovered = self.hovered.button == button;
		uint background = hovered ? (button == CLOSE ? CLOSE_HOVER : TITLE_HOVER) : TITLE_BACKGROUND;
		canvas.fill_rect({ area.x, 0, area.width, area.height - line }, background);
		draw_symbol(&canvas, area, button, view.scale.pixels(10), line, hovered ? 0xFFFFFF : color, background, self.maximized);
	}
}

<* The one that is shown has the color of the terminal, as if it were a part of it. *>
fn void TitleBar.draw_tab(&self, View* view, Canvas* canvas, int index, TabLook* tab, uint terminal_background) => @pool()
{
	Rect area = tab_area(view, index);
	int line = math::max(view.scale.pixels(1), 1);
	bool hovered = self.hovered.tab == index + 1;
	uint background = tab.shown ? terminal_background : hovered ? TITLE_HOVER : TITLE_BACKGROUND;
	canvas.fill_rect({ area.x, 0, area.width, tab.shown ? area.height : area.height - line }, background);
	if (tab.shown && self.focused) canvas.fill_rect({ area.x, 0, area.width, 2 * line }, TAB_ACCENT);
	int stripe = view.scale.pixels(SERVER_LINE);
	if (tab.colored) canvas.fill_rect({ area.x, tab.shown ? area.height - stripe : area.height - line - stripe, area.width, stripe }, tab.color);
	canvas.vertical_line(area.x + area.width - line, 0, area.height, TITLE_HOVER, line);

	// Light text would vanish on the background of a light terminal.
	uint shown_text = blend(is_light(terminal_background) ? 0x000000 : 0xFFFFFF, terminal_background, self.focused ? 200 : 120);
	uint color = tab.shown ? shown_text : tab.mark == BELL ? TAB_BELL : self.focused ? TAB_TEXT : TITLE_TEXT_INACTIVE;
	Rect end = cross_area(view, area);
	int padding = math::min(view.scale.pixels(TAB_PADDING), area.width / 8);
	int mark = view.scale.pixels(tab.mark == NOTHING || end.width ? 0 : 10);
	int available = math::max(area.width - 2 * padding - math::max(end.width - padding, mark), 0) / view.font.advance;
	// The number is that of the key which leads here.
	String title = index < 9 ? string::tformat("%d %s", index + 1, tab.title) : tab.title;
	draw_title(view, canvas, title, area.x + padding, available, tab.shown ? BOLD : REGULAR, color);

	if (end.width && (tab.shown || hovered))
	{
		uint cross = hovered && self.hovered.cross ? 0xFFFFFF : color;
		if (hovered && self.hovered.cross)
		{
			int size = view.scale.pixels(18);
			background = CLOSE_HOVER;
			canvas.fill_rect({ end.x + (end.width - size) / 2, (end.height - size) / 2, size, size }, background);
		}
		draw_symbol(canvas, end, CLOSE, view.scale.pixels(8), line, cross, background, false);
		return;
	}
	if (!end.width) end = { area.x + area.width - padding - mark, 0, mark, area.height };
	int size = view.scale.pixels(8);
	switch (tab.mark)
	{
		case WORKING:
			draw_dot(canvas, end, size, TAB_TEXT);
			draw_dot(canvas, end, size - 2 * math::max(view.scale.pixels(2), 1), background);
		case QUIET:
			draw_dot(canvas, end, size, TAB_ACCENT);
		case BELL:
			draw_dot(canvas, end, size, TAB_BELL);
		default:
			break;
	}
}

<* In the middle of an area. *>
fn void draw_dot(Canvas* canvas, Rect area, int size, uint color) @private
{
	int x = area.x + (area.width - size) / 2;
	int y = area.y + (area.height - size) / 2;
	for (int row = 0; row < size; row++)
	{
		// Twice the distances from the center, so that they are whole numbers.
		int down = 2 * row + 1 - size;
		int half;
		while ((2 * half + 1 + size % 2) * (2 * half + 1 + size % 2) + down * down <= size * size) half++;
		int width = 2 * half + size % 2;
		canvas.fill_rect({ x + (size - width) / 2, y + row, width, 1 }, color);
	}
}

<* Text in a number of cells. An ellipsis shows that there is no room for the rest. *>
fn void draw_title(View* view, Canvas* canvas, String title, int x, int available, FontStyle style, uint color) @private
{
	draw_label(view, canvas, title, x, (view.title_height - view.font.line_height) / 2, available, style, color);
}

fn void draw_label(View* view, Canvas* canvas, String title, int x, int y, int available, FontStyle style, uint color) @private
{
	Font* font = &view.font;
	bool cut = title_cells(title) > available;
	while (title.len && available > 0)
	{
		uint codepoint = text::next_codepoint(&title);
		int cells = unicode::width(codepoint);
		if (!cells) continue;
		if (cut && available <= cells) codepoint = 0x2026;
		font.draw_glyph(canvas, font.glyph(codepoint, cells, style), x, y, color);
		x += cells * font.advance;
		available -= cells;
	}
}

fn bool is_light(uint color) @private => (color >> 16 & 0xFF) * 2 + (color >> 8 & 0xFF) * 5 + (color & 0xFF) > 8 * 128;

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
		case NEW_TAB:
			canvas.fill_rect({ x, y + (size - line) / 2, size, line }, color);
			canvas.fill_rect({ x + (size - line) / 2, y, line, size }, color);
		default:
			break;
	}
}
