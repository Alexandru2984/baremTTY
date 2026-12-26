<*
 Editable text that is wrapped into rows of cells and can be scrolled. This part knows nothing
 about pixels; positions are counted in rows and in cells, one per code point.
*>
module bt::app;
import std::math, std::collections;
import bt::text;

const String TAB_SPACES @private = "    ";

struct TextArea
{
	<* Always valid UTF-8 without control characters other than '\n'. *>
	DString content;
	<* Byte offset at which each row starts. Never empty after layout(). *>
	List{sz} rows;
	int columns;
	<* Number of rows that fit into the view. *>
	sz visible;
	sz first_visible;
	<* The user looks at earlier text. Otherwise the view follows the end. *>
	bool detached;
	<* The end of the text changed after `rows` was computed. *>
	bool stale;
}

fn void TextArea.free(&self)
{
	self.content.free();
	if (self.rows.is_initialized()) self.rows.free();
	*self = {};
}

fn String TextArea.text(&self) => self.content.str_view();

<*
 Appends text and shows the end. Line endings become '\n', tabs become spaces, malformed UTF-8
 becomes U+FFFD and other control characters are dropped. Returns whether anything was added.
*>
fn bool TextArea.append(&self, String text)
{
	if (!self.content) self.content.init(mem);
	sz before = self.content.len();
	while (text.len)
	{
		uint codepoint = text::next_codepoint(&text);
		switch
		{
			case codepoint == '\r':
				if (text.len && text[0] == '\n') continue;
				self.content.append_char('\n');
			case codepoint == '\t':
				self.content.append_string(TAB_SPACES);
			case codepoint != '\n' && codepoint < 0x20:
			case codepoint >= 0x7F && codepoint < 0xA0:
				continue;
			default:
				self.content.append_char32(codepoint);
		}
	}
	if (self.content.len() == before) return false;
	self.detached = false;
	self.stale = true;
	return true;
}

<* Removes the last code point, not just its last byte, and shows the end. *>
fn void TextArea.erase(&self)
{
	self.detached = false;
	String text = self.text();
	if (!text.len) return;
	sz end = text.len - 1;
	while (end > 0 && text[end] & 0xC0 == 0x80) end--;
	self.content.chop(end);
	self.stale = true;
}

<*
 Wraps the text for a view of the given size.
 @require columns > 0 && visible > 0
*>
fn void TextArea.layout(&self, int columns, int visible)
{
	if (columns != self.columns)
	{
		// Keep the same text at the top of the view although all row numbers change.
		sz anchor = self.rows.len() ? self.rows[self.first_visible] : 0;
		if (!self.rows.is_initialized()) self.rows.init(mem);
		self.rows.clear();
		self.rows.push(0);
		self.columns = columns;
		self.wrap_last_row();
		self.first_visible = 0;
		while (self.first_visible + 1 < self.rows.len() && self.rows[self.first_visible + 1] <= anchor) self.first_visible++;
	}
	self.visible = visible;
	self.update();
}

<* Brings `rows` and the view up to date after the text changed. *>
fn void TextArea.update(&self)
{
	if (!self.columns) return;
	if (self.stale)
	{
		// Text only changes at its end. The last row may exist just because the one before it is
		// full or ends with a line break, so both are computed again.
		if (self.rows.len() > 1) self.rows.remove_last();
		self.wrap_last_row();
	}
	self.first_visible = self.detached ? math::min(self.first_visible, self.last_position()) : self.last_position();
}

<* Splits everything from the start of the last known row. *>
fn void TextArea.wrap_last_row(&self)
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
	self.stale = false;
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

<* The value of `first_visible` that shows the end of the text. *>
fn sz TextArea.last_position(&self) => math::max(self.rows.len() - self.visible, (sz)0);

<* Moves the view so that it starts at `row`, as far as there is text. *>
fn void TextArea.scroll_to(&self, sz row)
{
	self.update();
	self.first_visible = math::clamp(row, (sz)0, self.last_position());
	self.detached = self.first_visible < self.last_position();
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
