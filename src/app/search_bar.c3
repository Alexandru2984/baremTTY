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
	SearchBar* search = &self.tab.pane.search;
	if (search.active) return;
	Terminal* terminal = &self.tab.pane.terminal;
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
	if (!self.tab.pane.search.active) return;
	self.tab.pane.search.free();
	self.tab.pane.terminal.touch_all();
	self.window.request_redraw();
}

<* Updates the line. The unfinished text is empty most of the time. *>
fn void TerminalApp.show_search(&self, String unfinished, int begin, int end)
{
	SearchBar* search = &self.tab.pane.search;
	DString all;
	all.init(mem);
	defer all.free();
	int length = (int)search.text.len();
	all.append_string(search.text.str_view());
	all.append_string(unfinished);
	search.shown.set(all.str_view(), length + math::max(begin, 0), length + math::max(end, 0), self.tab.pane.terminal.ambiguous_width);
	self.tab.pane.terminal.touch_all();
	self.window.request_redraw();
}

<* Resizing wraps the lines anew, after which old positions mean other text. *>
fn void TerminalApp.search_resized(&self, Pane* pane)
{
	SearchBar* search = &pane.search;
	if (!search.active) return;
	search.origin = pane.terminal.point_at(pane.terminal.columns - 1, pane.terminal.rows - 1);
	if (search.needle.length) self.move_search(pane, true, true);
}

<* Searches from the origin again, so that a longer text stays at the same match if possible. *>
fn void TerminalApp.search_changed(&self)
{
	SearchBar* search = &self.tab.pane.search;
	search.needle.set(search.text.str_view());
	search.found = false;
	self.tab.pane.terminal.clear_selection();
	self.move_search(self.tab.pane, true, true);
	self.show_search("", 0, 0);
}

fn void TerminalApp.move_search(&self, Pane* pane, bool older, bool restart = false)
{
	SearchBar* search = &pane.search;
	Terminal* terminal = &pane.terminal;
	Point from = search.found && !restart ? search.current.start : search.origin;
	search.found = terminal.find(&search.needle, from, older, restart || !search.found, &search.current);
	if (!search.found) return;
	terminal.select_match(&search.current);
	self.show_match(pane);
	self.window.request_redraw();
}

<* Scrolls if the match is not visible, so that there is something to read around it. *>
fn void TerminalApp.show_match(&self, Pane* pane)
{
	Terminal* terminal = &pane.terminal;
	sz first = terminal.grid.pushed - terminal.view;
	sz line = pane.search.current.start.line;
	if (line > first && line < first + terminal.rows - 1) return;
	self.scroll_pane(pane, first - line + terminal.rows / 2);
}

fn void TerminalApp.enter_search_text(&self, String text)
{
	SearchBar* search = &self.tab.pane.search;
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
	SearchBar* search = &self.tab.pane.search;
	switch (event.keysym)
	{
		case input::KEY_ESCAPE:
			self.close_search();
		case input::KEY_RETURN:
		case input::KEY_KP_ENTER:
			self.move_search(self.tab.pane, !held.shift);
		case input::KEY_UP:
		case input::KEY_KP_UP:
			self.move_search(self.tab.pane, true);
		case input::KEY_DOWN:
		case input::KEY_KP_DOWN:
			self.move_search(self.tab.pane, false);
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
fn int Pane.search_row(&self)
{
	Terminal* terminal = &self.terminal;
	sz last = terminal.grid.pushed - terminal.view + terminal.rows - 1;
	bool hidden = self.search.found && terminal.selection.active && terminal.selection.end.line >= last;
	return hidden ? 0 : terminal.rows - 1;
}

fn bool Pane.search_failed(&self) => self.search.needle.length && !self.search.found;

<* The columns for the text, between the label and the message that there is no match. *>
fn int Pane.search_columns(&self)
{
	int columns = self.place.columns - (int)SEARCH_LABEL.len;
	if (self.search_failed() && columns > 2 * SEARCH_FAILED.len) columns -= (int)SEARCH_FAILED.len;
	return columns;
}

<* The column of the caret, counted from the left edge of the row. *>
fn int Pane.search_caret(&self)
{
	return (int)SEARCH_LABEL.len + self.search.shown.place(0, math::max(self.search_columns(), 1)).caret;
}

fn void View.draw_search(&self, Framebuffer* target, Pane* pane)
{
	SearchBar* search = &pane.search;
	Rect area = gfx::clip(self.row_area(&pane.place, pane.search_row()), target.width, target.height);
	if (!area.width) return;
	Framebuffer strip = { &target.row(area.y)[area.x], area.width, area.height, target.stride };
	Canvas canvas = { &strip, self.kernels };
	canvas.fill_rect({ 0, 0, area.width, area.height }, STATUS_BACKGROUND);
	foreach (int i, c : SEARCH_LABEL) self.font.draw_glyph(&canvas, self.font.glyph(c), i * self.cell_width, 0, STATUS_TEXT);

	int label = (int)SEARCH_LABEL.len;
	int columns = pane.search_columns();
	if (columns < 1) return;
	if (label + columns < pane.place.columns)
	{
		foreach (int i, c : SEARCH_FAILED)
		{
			self.font.draw_glyph(&canvas, self.font.glyph(c), (label + columns + i) * self.cell_width, 0, pane.terminal.palette.colors[11]);
		}
	}
	Framebuffer field = { &strip.row(0)[label * self.cell_width], area.width - label * self.cell_width, area.height, strip.stride };
	Canvas field_canvas = { &field, self.kernels };
	TextLook look = { .color = STATUS_TEXT, .background = STATUS_BACKGROUND, .marked = self.selection_color, .caret = pane.terminal.palette.cursor };
	self.draw_text(&field_canvas, &search.shown, search.shown.place(0, columns), columns, look);
}
