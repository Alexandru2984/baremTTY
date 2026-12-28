<*
 Text selected with the mouse. Its ends are identified by the permanent number of their line, see
 Grid.pushed, so it stays on the same text while the terminal scrolls.
*>
module bt::term;
import std::math;

enum SelectionUnit
{
	CELL,
	WORD,
	LINE,
}

struct Point
{
	sz line;
	int x;
}

struct Selection
{
	bool active;
	SelectionUnit unit;
	<* Where the mouse was pressed and where it is now, both included. *>
	Point anchor;
	Point head;
	<* The two in order, extended to whole units. *>
	Point start;
	Point end;
}

fn bool Point.before(self, Point other) => self.line < other.line || (self.line == other.line && self.x < other.x);

<* The point at a cell of the visible part. *>
fn Point Terminal.point_at(&self, int x, int row)
{
	return { self.grid.pushed + row - self.view, math::clamp(x, 0, self.columns - 1) };
}

<* The line with a permanent number, or nothing if it is gone. *>
fn Line* Terminal.find_line(&self, sz number)
{
	sz y = number - self.grid.pushed;
	if (y < -self.grid.history || y >= self.rows) return null;
	return self.grid.line(y);
}

fn void Terminal.start_selection(&self, Point point, SelectionUnit unit)
{
	self.selection = { .unit = unit, .anchor = point };
	// A click alone selects no cell, but it does select a word or a line.
	if (unit != CELL) self.extend_selection(point);
	self.touch_all();
}

fn void Terminal.extend_selection(&self, Point point)
{
	Selection* selection = &self.selection;
	selection.active = true;
	selection.head = point;
	bool backwards = point.before(selection.anchor);
	selection.start = backwards ? point : selection.anchor;
	selection.end = backwards ? selection.anchor : point;
	switch (selection.unit)
	{
		case CELL:
			break;
		case WORD:
			selection.start = self.word_edge(selection.start, -1);
			selection.end = self.word_edge(selection.end, 1);
		case LINE:
			selection.start.x = 0;
			selection.end.x = self.columns - 1;
			// Include everything a long line was wrapped into.
			while (self.continues(selection.start.line - 1)) selection.start.line--;
			while (self.continues(selection.end.line)) selection.end.line++;
	}
	self.touch_all();
}

fn void Terminal.clear_selection(&self)
{
	if (!self.selection.active) return;
	self.selection = {};
	self.touch_all();
}

<* Whether the text of the line goes on in the next one. *>
fn bool Terminal.continues(&self, sz number)
{
	Line* line = self.find_line(number);
	return line && line.wrapped && self.find_line(number + 1);
}

fn uint Terminal.character_at(&self, Point point)
{
	Line* line = self.find_line(point.line);
	if (!line) return 0;
	if (line.at(point.x).flags & WIDE_TAIL && point.x) point.x--;
	return self.base_of(line.at(point.x));
}

<* Characters that end a word. The others include those common in paths and addresses. *>
fn bool is_separator(uint codepoint) @private
{
	if (codepoint <= ' ') return true;
	if (codepoint >= 0x80) return codepoint >= 0x2500 && codepoint < 0x2580;
	return " \"'`()[]{}<>|;,!*$^\\".contains_char((char)codepoint);
}

<* Follows a word, or a run of separators, in one direction and across wrapped rows. *>
fn Point Terminal.word_edge(&self, Point point, int direction)
{
	bool separator = is_separator(self.character_at(point));
	while (true)
	{
		Point next = { point.line, point.x + direction };
		if (next.x < 0)
		{
			if (!self.continues(point.line - 1)) return point;
			next = { point.line - 1, self.columns - 1 };
		}
		else if (next.x == self.columns)
		{
			if (!self.continues(point.line)) return point;
			next = { point.line + 1, 0 };
		}
		if (is_separator(self.character_at(next)) != separator) return point;
		point = next;
	}
}

fn bool Terminal.is_selected(&self, sz line, int x) @inline
{
	Selection* selection = &self.selection;
	if (!selection.active || line < selection.start.line || line > selection.end.line) return false;
	if (line == selection.start.line && x < selection.start.x) return false;
	return line < selection.end.line || x <= selection.end.x;
}

<* New output in a selected row makes the selection meaningless. *>
fn void Terminal.selection_overwritten(&self, int row)
{
	sz line = self.grid.pushed + row;
	if (line >= self.selection.start.line && line <= self.selection.end.line) self.clear_selection();
}

<* Appends the selected text to `out`. Wrapped rows are joined, spaces at the end of lines are left out. *>
fn void Terminal.copy_selection(&self, DString* out)
{
	Selection* selection = &self.selection;
	if (!selection.active) return;
	for (sz number = selection.start.line; number <= selection.end.line; number++)
	{
		Line* line = self.find_line(number);
		if (!line) continue;
		int from = number == selection.start.line ? selection.start.x : 0;
		int to = number == selection.end.line ? selection.end.x + 1 : self.columns;
		int length = line.wrapped ? self.columns : line.length();
		self.append_cells(out, line, from, math::min(to, length));
		if (number == selection.end.line || line.wrapped) continue;
		while (out.len() && out.str_view()[^1] == ' ') out.chop(out.len() - 1);
		out.append_char('\n');
	}
}

<*
 How many characters the cursor has to move to get to a cell of the line being edited: negative to
 the left, 0 if the cell belongs to other text. A cell behind the end of the text means its end.
*>
fn int Terminal.distance_from_cursor(&self, Point target)
{
	Point cursor = { self.grid.pushed + self.cursor.y, self.cursor.x };
	for (sz line = math::min(cursor.line, target.line); line < math::max(cursor.line, target.line); line++)
	{
		if (!self.continues(line)) return 0;
	}
	// The cursor may be behind the end itself, after a space.
	int length = self.find_line(target.line).length();
	if (target.line == cursor.line) length = math::max(length, cursor.x);
	if (target.x > length) target.x = length;
	if (target.x < self.columns && self.find_line(target.line).at(target.x).flags & WIDE_TAIL) target.x--;

	bool backwards = target.before(cursor);
	Point from = backwards ? target : cursor;
	Point to = backwards ? cursor : target;
	int count;
	while (from.before(to))
	{
		Line* line = self.find_line(from.line);
		if (from.x == self.columns)
		{
			from = { from.line + 1, 0 };
			continue;
		}
		if (!(line.at(from.x).flags & (WIDE_TAIL | FILLER))) count++;
		from.x++;
	}
	return backwards ? -count : count;
}

fn void Terminal.append_cells(&self, DString* out, Line* line, int from, int to)
{
	for (int x = from; x < to; x++)
	{
		Cell cell = line.at(x);
		if (cell.flags & (WIDE_TAIL | FILLER)) continue;
		// A part of an image is no text.
		if (self.is_placeholder(cell.codepoint)) continue;
		uint[1] single;
		uint[] text = self.text_of(cell, &single);
		if (!text.len) out.append_char(' ');
		foreach (c : text) out.append_char32(c);
	}
}
