<*
 Text with a cursor that is wrapped into rows of cells and can be scrolled. This part knows
 nothing about pixels; positions are counted in rows and in cells, one per code point.
*>
module bt::demo;
import std::math, std::collections;
import bt::text;

const String TAB_SPACES @private = "    ";

struct TextArea
{
	<* Always valid UTF-8 without control characters other than '\n'. *>
	DString content;
	<* Byte offset of the character the cursor is on, the length of the text at its end. *>
	sz cursor;
	<* Byte offset at which each row starts. Never empty after layout(). *>
	List{sz} rows;
	int columns;
	<* Number of rows that fit into the view. *>
	sz visible;
	sz first_visible;

	<* Scroll to the cursor with the next update. *>
	bool reveal;
	<* The text changed at `changed_from` or later after `rows` was computed. *>
	bool stale;
	sz changed_from;
	<* Column that moving up and down aims for, however short the rows in between are. *>
	bool has_target;
	sz target_column;
}

fn void TextArea.free(&self)
{
	self.content.free();
	if (self.rows.is_initialized()) self.rows.free();
	*self = {};
}

fn String TextArea.text(&self) => self.content.str_view();

// ---- Editing ----

<*
 Inserts text at the cursor. Line endings become '\n', tabs become spaces, malformed UTF-8
 becomes U+FFFD and other control characters are dropped. Returns whether anything was added.
*>
fn bool TextArea.insert(&self, String text)
{
	DString clean;
	clean.init(mem);
	defer clean.free();
	while (text.len)
	{
		uint codepoint = text::next_codepoint(&text);
		switch
		{
			case codepoint == '\r':
				if (text.len && text[0] == '\n') continue;
				clean.append_char('\n');
			case codepoint == '\t':
				clean.append_string(TAB_SPACES);
			case codepoint != '\n' && codepoint < 0x20:
			case codepoint >= 0x7F && codepoint < 0xA0:
				continue;
			default:
				clean.append_char32(codepoint);
		}
	}
	if (!clean.len()) return false;
	if (!self.content) self.content.init(mem);
	// DString.insert_chars_at() of C3 0.8.7 mistakes unrelated memory behind the string for an
	// overlap and then copies garbage. Append to get the space, then move the tail.
	sz length = self.content.len();
	sz added = clean.len();
	self.content.append_string(clean.str_view());
	char* at = self.content.str_view().ptr + self.cursor;
	mem::move(at + added, at, length - self.cursor);
	mem::copy(at, clean.str_view().ptr, added);
	self.text_changed(self.cursor);
	self.set_cursor(self.cursor + added);
	return true;
}

<*
 Removes the text between two offsets and leaves the cursor there.
 @require from >= 0 && from <= to && to <= self.text().len
*>
fn void TextArea.remove(&self, sz from, sz to)
{
	if (from < to)
	{
		String text = self.text();
		mem::move(text.ptr + from, text.ptr + to, text.len - to);
		self.content.chop(text.len - (to - from));
		self.text_changed(from);
	}
	self.set_cursor(from);
}

fn void TextArea.text_changed(&self, sz offset)
{
	self.changed_from = self.stale ? math::min(self.changed_from, offset) : offset;
	self.stale = true;
}

// ---- Cursor ----

fn void TextArea.set_cursor(&self, sz offset)
{
	self.cursor = offset;
	self.has_target = false;
	self.reveal = true;
}

<* Offset of the character before `offset`. *>
fn sz TextArea.previous(&self, sz offset)
{
	String text = self.text();
	if (offset > 0) offset--;
	while (offset > 0 && text[offset] & 0xC0 == 0x80) offset--;
	return offset;
}

<* Offset of the character after the one at `offset`. *>
fn sz TextArea.next(&self, sz offset)
{
	String text = self.text();
	if (offset < text.len) offset++;
	while (offset < text.len && text[offset] & 0xC0 == 0x80) offset++;
	return offset;
}

enum CharClass @private
{
	SPACE,
	WORD,
	PUNCTUATION,
}

<* Everything outside of ASCII counts as part of a word. *>
fn CharClass class_of(char c) @private
{
	switch (c)
	{
		case ' ':
		case '\n':
			return SPACE;
		case '0'..'9':
		case 'A'..'Z':
		case 'a'..'z':
		case '_':
		case 0x80..0xFF:
			return WORD;
		default:
			return PUNCTUATION;
	}
}

<* Start of the word that `offset` is in or behind. A run of punctuation counts as a word. *>
fn sz TextArea.word_before(&self, sz offset)
{
	String text = self.text();
	while (offset > 0 && class_of(text[offset - 1]) == SPACE) offset--;
	if (!offset) return 0;
	CharClass word = class_of(text[offset - 1]);
	while (offset > 0 && class_of(text[offset - 1]) == word) offset--;
	return offset;
}

<* End of the word that `offset` is in or in front of. *>
fn sz TextArea.word_after(&self, sz offset)
{
	String text = self.text();
	while (offset < text.len && class_of(text[offset]) == SPACE) offset++;
	if (offset == text.len) return offset;
	CharClass word = class_of(text[offset]);
	while (offset < text.len && class_of(text[offset]) == word) offset++;
	return offset;
}

<* Start and end of the line around `offset`, which may be wrapped into several rows. *>
fn sz TextArea.line_start(&self, sz offset)
{
	String text = self.text();
	while (offset > 0 && text[offset - 1] != '\n') offset--;
	return offset;
}

fn sz TextArea.line_end(&self, sz offset)
{
	String text = self.text();
	while (offset < text.len && text[offset] != '\n') offset++;
	return offset;
}

<* Moves the cursor down by a number of rows, or up if `count` is negative. *>
fn void TextArea.move_rows(&self, sz count)
{
	self.update();
	if (!self.rows.len()) return;
	sz column = self.has_target ? self.target_column : self.cursor_column();
	sz row = math::clamp(self.cursor_row() + count, (sz)0, self.rows.len() - 1);
	self.set_cursor(self.offset_at(row, column));
	self.has_target = true;
	self.target_column = column;
}

<* Puts the cursor on a cell of the view. Below the last row is the end of the text. *>
fn void TextArea.click(&self, sz view_row, sz column)
{
	self.update();
	sz row = self.first_visible + math::max(view_row, (sz)0);
	self.set_cursor(row < self.rows.len() ? self.offset_at(row, math::max(column, (sz)0)) : self.text().len);
}

<* Row the cursor is in. Needs an up to date layout, like the next three. *>
fn sz TextArea.cursor_row(&self)
{
	sz low = 0;
	sz high = self.rows.len();
	while (high - low > 1)
	{
		sz middle = low + (high - low) / 2;
		if (self.rows[middle] <= self.cursor)
		{
			low = middle;
		}
		else
		{
			high = middle;
		}
	}
	return low;
}

<* Number of cells in front of the cursor in its row. *>
fn sz TextArea.cursor_column(&self)
{
	sz column;
	for (sz i = self.rows[self.cursor_row()]; i < self.cursor; i = self.next(i)) column++;
	return column;
}

<*
 Offset of a cell. Behind the end of a row it is the line break, or the last character of a row
 without one, because what follows that is already in the next row.
*>
fn sz TextArea.offset_at(&self, sz row, sz column)
{
	sz offset = self.rows[row];
	sz end = offset + self.row(row).len;
	bool wrapped = row + 1 < self.rows.len() && self.rows[row + 1] == end;
	if (wrapped) end = self.previous(end);
	while (offset < end && column-- > 0) offset = self.next(offset);
	return offset;
}

fn bool TextArea.cursor_in_view(&self)
{
	sz row = self.cursor_row();
	return row >= self.first_visible && row < self.first_visible + self.visible;
}

// ---- Layout ----

<*
 Wraps the text for a view of the given size.
 @require columns > 0 && visible > 0
*>
fn void TextArea.layout(&self, int columns, int visible)
{
	if (!self.rows.is_initialized())
	{
		self.rows.init(mem);
		self.rows.push(0);
		self.text_changed(0);
	}
	self.update();
	// A cursor that can be seen stays in view when the size changes.
	bool reveal = self.columns ? self.cursor_in_view() : self.reveal;
	self.visible = visible;
	if (columns != self.columns)
	{
		// Keep the same text at the top of the view although all row numbers change.
		sz top = self.rows[self.first_visible];
		self.columns = columns;
		self.text_changed(0);
		self.update();
		self.first_visible = 0;
		while (self.first_visible + 1 < self.rows.len() && self.rows[self.first_visible + 1] <= top) self.first_visible++;
	}
	self.reveal = reveal;
	self.update();
}

<* Brings `rows` and the view up to date. *>
fn void TextArea.update(&self)
{
	if (!self.columns) return;
	if (self.stale)
	{
		// The start of a row depends on the text before it and on the character it starts with.
		while (self.rows.len() > 1 && self.rows[self.rows.len() - 1] >= self.changed_from) self.rows.remove_last();
		self.wrap_from_last_row();
		self.stale = false;
	}
	if (self.reveal)
	{
		sz row = self.cursor_row();
		self.first_visible = math::clamp(self.first_visible, row - self.visible + 1, row);
		self.reveal = false;
	}
	self.first_visible = math::clamp(self.first_visible, (sz)0, self.last_position());
}

<* Splits everything from the start of the last known row. *>
fn void TextArea.wrap_from_last_row(&self)
{
	String text = self.text();
	String rest = text[self.rows[self.rows.len() - 1]..];
	int column;
	while (rest.len)
	{
		sz offset = text.len - rest.len;
		if (text::next_codepoint(&rest) == '\n')
		{
			self.rows.push(offset + 1);
			column = 0;
			continue;
		}
		if (column == self.columns)
		{
			self.rows.push(offset);
			column = 0;
		}
		column++;
	}
	// The cursor behind the last character needs a cell too.
	if (column == self.columns) self.rows.push(text.len);
}

<*
 The text of a row without its line break.
 @require index >= 0 && index < self.rows.len()
*>
fn String TextArea.row(&self, sz index)
{
	String text = self.text();
	sz start = self.rows[index];
	sz end = index + 1 < self.rows.len() ? self.rows[index + 1] : text.len;
	if (end > start && text[end - 1] == '\n') end--;
	return text[start:end - start];
}

// ---- Scrolling, which leaves the cursor where it is ----

<* The largest value of `first_visible`, which shows the end of the text. *>
fn sz TextArea.last_position(&self) => math::max(self.rows.len() - self.visible, (sz)0);

<* Moves the view so that it starts at `row`, as far as there is text. *>
fn void TextArea.scroll_to(&self, sz row)
{
	self.update();
	self.first_visible = math::clamp(row, (sz)0, self.last_position());
}

<* Moves the view down, or up if `count` is negative. *>
fn void TextArea.scroll_by(&self, sz count)
{
	self.update();
	self.scroll_to(self.first_visible + count);
}

// ---- Scroll bar ----

const int MIN_THUMB @private = 24;

struct Thumb
{
	int offset;
	int length;
}

<* Position of the thumb in a scroll bar of the given length. It fills it if all rows fit. *>
fn Thumb TextArea.thumb(&self, int track)
{
	sz last = self.last_position();
	if (!last) return { 0, track };
	int length = (int)math::clamp((sz)track * self.visible / self.rows.len(), (sz)math::min(MIN_THUMB, track), (sz)track);
	return { (int)((sz)(track - length) * self.first_visible / last), length };
}

<* Scrolls to where the thumb would start at `offset`, the inverse of thumb(). *>
fn void TextArea.drag_thumb(&self, int track, double offset)
{
	int space = track - self.thumb(track).length;
	if (space <= 0) return;
	double position = math::clamp(offset / space, 0.0, 1.0);
	self.scroll_to((sz)(position * self.last_position() + 0.5));
}
