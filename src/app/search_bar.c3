<* The line for searching in the history, opened with Ctrl+Shift+F. *>
module bt::app;
import std::math @norecurse;
import bt::gfx, bt::term, bt::input;

const String SEARCH_LABEL @private = " Find: ";
const String SEARCH_FAILED @private = " not found ";
const int MAX_VISIBLE_MATCHES @private = 512;
<* How much of the yellow of the palette is in the background of matches. *>
const uint MATCH_OPACITY @private = 100;

struct SearchBar
{
	bool active;
	DString text;
	Needle needle;
	<* The text together with what an input method has not finished. *>
	InputText shown;
	<* Where the search begins again when the text changes: the last visible cell at the start. *>
	Point origin;
	bool found;
	Match current;
	Match[] visible;
	int visible_count;
}

fn void SearchBar.free(&self)
{
	if (!self.active) return;
	self.active = false;
	self.text.free();
	mem::free(self.visible);
}

fn void TerminalApp.open_search(&self)
{
	SearchBar* search = &self.tab.search;
	if (search.active) return;
	Terminal* terminal = &self.tab.terminal;
	search.active = true;
	search.found = false;
	search.origin = terminal.point_at(terminal.columns - 1, terminal.rows - 1);
	search.text.init(mem);
	search.visible = mem::new_array(Match, MAX_VISIBLE_MATCHES);
	// What was typed so far belongs to the program, and only finished text can follow.
	self.preedit = {};
	self.show_search("", 0, 0);
}

fn void TerminalApp.close_search(&self)
{
	if (!self.tab.search.active) return;
	self.tab.search.free();
	self.tab.terminal.touch_all();
	self.window.request_redraw();
}

<* Updates the line. The unfinished text is empty most of the time. *>
fn void TerminalApp.show_search(&self, String unfinished, int begin, int end)
{
	SearchBar* search = &self.tab.search;
	DString all;
	all.init(mem);
	defer all.free();
	int length = (int)search.text.len();
	all.append_string(search.text.str_view());
	all.append_string(unfinished);
	search.shown.set(all.str_view(), length + math::max(begin, 0), length + math::max(end, 0), self.tab.terminal.ambiguous_width);
	self.tab.terminal.touch_all();
	self.window.request_redraw();
}

<* Resizing wraps the lines anew, after which old positions mean other text. *>
fn void TerminalApp.search_resized(&self)
{
	SearchBar* search = &self.tab.search;
	if (!search.active) return;
	search.origin = self.tab.terminal.point_at(self.tab.terminal.columns - 1, self.tab.terminal.rows - 1);
	if (search.needle.length) self.move_search(true, true);
}

<* Searches from the origin again, so that a longer text stays at the same match if possible. *>
fn void TerminalApp.search_changed(&self)
{
	SearchBar* search = &self.tab.search;
	search.needle.set(search.text.str_view());
	search.found = false;
	self.tab.terminal.clear_selection();
	self.move_search(true, true);
	self.show_search("", 0, 0);
}

fn void TerminalApp.move_search(&self, bool older, bool restart = false)
{
	SearchBar* search = &self.tab.search;
	Terminal* terminal = &self.tab.terminal;
	Point from = search.found && !restart ? search.current.start : search.origin;
	search.found = terminal.find(&search.needle, from, older, restart || !search.found, &search.current);
	if (!search.found) return;
	terminal.select_match(&search.current);
	self.show_match();
	self.window.request_redraw();
}

<* Scrolls if the match is not visible, so that there is something to read around it. *>
fn void TerminalApp.show_match(&self)
{
	Terminal* terminal = &self.tab.terminal;
	sz first = terminal.grid.pushed - terminal.view;
	sz line = self.tab.search.current.start.line;
	if (line > first && line < first + terminal.rows - 1) return;
	self.scroll_view(first - line + terminal.rows / 2);
}

fn void TerminalApp.enter_search_text(&self, String text)
{
	SearchBar* search = &self.tab.search;
	sz before = search.text.len();
	foreach (c : text)
	{
		// Only the first line of pasted text.
		if (c == '\n' || c == '\r') break;
		if (c >= ' ' && c != 0x7F && search.text.len() < MAX_INPUT_TEXT) search.text.append_char(c);
	}
	if (search.text.len() != before) self.search_changed();
}

<* Handles the keys while the line is open. Those of modifiers are left to the program. *>
fn void TerminalApp.search_key(&self, KeyEvent* event)
{
	if (!event.pressed) return;
	Modifiers held = event.modifiers;
	SearchBar* search = &self.tab.search;
	switch (event.keysym)
	{
		case input::KEY_ESCAPE:
			self.close_search();
		case input::KEY_RETURN:
		case input::KEY_KP_ENTER:
			self.move_search(!held.shift);
		case input::KEY_UP:
		case input::KEY_KP_UP:
			self.move_search(true);
		case input::KEY_DOWN:
		case input::KEY_KP_DOWN:
			self.move_search(false);
		case input::KEY_BACKSPACE:
			InputText* shown = &search.shown;
			if (!shown.part_count) return;
			// A character with everything that belongs to it.
			DString rest;
			rest.init(mem);
			foreach (c : shown.codepoints[:shown.parts[shown.part_count - 1].first]) rest.append_char32((Char32)c);
			search.text.free();
			search.text = rest;
			self.search_changed();
		default:
			if (held.ctrl || held.alt || held.logo) return;
			self.enter_search_text(event.text());
	}
}

<* The line covers the last row, or the first one if it would hide the match. *>
fn int TerminalApp.search_row(&self)
{
	Terminal* terminal = &self.tab.terminal;
	sz last = terminal.grid.pushed - terminal.view + terminal.rows - 1;
	bool hidden = self.tab.search.found && terminal.selection.active && terminal.selection.end.line >= last;
	return hidden ? 0 : terminal.rows - 1;
}

fn bool TerminalApp.search_failed(&self) => self.tab.search.needle.length && !self.tab.search.found;

<* The columns for the text, between the label and the message that there is no match. *>
fn int TerminalApp.search_columns(&self)
{
	int columns = self.view.columns - (int)SEARCH_LABEL.len;
	if (self.search_failed() && columns > 2 * SEARCH_FAILED.len) columns -= (int)SEARCH_FAILED.len;
	return columns;
}

<* The column of the caret, counted from the left edge of the row. *>
fn int TerminalApp.search_caret(&self)
{
	return (int)SEARCH_LABEL.len + self.tab.search.shown.place(0, math::max(self.search_columns(), 1)).caret;
}

fn void TerminalApp.draw_search(&self, Framebuffer* target)
{
	View* view = &self.view;
	SearchBar* search = &self.tab.search;
	Rect area = gfx::clip(view.row_area(self.search_row()), target.width, target.height);
	if (!area.width) return;
	Framebuffer strip = { &target.row(area.y)[area.x], area.width, area.height, target.stride };
	Canvas canvas = { &strip, view.kernels };
	canvas.fill_rect({ 0, 0, area.width, area.height }, STATUS_BACKGROUND);
	foreach (int i, c : SEARCH_LABEL) view.font.draw_glyph(&canvas, view.font.glyph(c), i * view.cell_width, 0, STATUS_TEXT);

	int label = (int)SEARCH_LABEL.len;
	int columns = self.search_columns();
	if (columns < 1) return;
	if (label + columns < view.columns)
	{
		foreach (int i, c : SEARCH_FAILED)
		{
			view.font.draw_glyph(&canvas, view.font.glyph(c), (label + columns + i) * view.cell_width, 0, self.tab.terminal.palette.colors[11]);
		}
	}
	Framebuffer field = { &strip.row(0)[label * view.cell_width], area.width - label * view.cell_width, area.height, strip.stride };
	Canvas field_canvas = { &field, view.kernels };
	TextLook look = { .color = STATUS_TEXT, .background = STATUS_BACKGROUND, .marked = view.selection_color, .caret = self.tab.terminal.palette.cursor };
	view.draw_text(&field_canvas, &search.shown, search.shown.place(0, columns), columns, look);
}
