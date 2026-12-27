<*
 Finding text on the screen and in the history. Lines that were wrapped count as one. Without a capital
 letter in the searched text, capital and small letters are the same.
*>
module bt::term;
import std::math, std::core::string::conv;

<* Characters of a searched text. More are ignored. *>
const int MAX_NEEDLE = 256;

struct Needle
{
	uint[MAX_NEEDLE] codepoints;
	int length;
	<* Capital and small letters differ. *>
	bool exact;
}

<* Its first and last cell. *>
struct Match
{
	Point start;
	Point end;
}

fn void Needle.set(&self, String text)
{
	self.length = 0;
	self.exact = false;
	while (text.len && self.length < MAX_NEEDLE)
	{
		sz size = text.len;
		Char32? decoded = conv::utf8_to_char32(text.ptr, &size);
		if (catch decoded) break;
		uint codepoint = (uint)decoded;
		if (small_letter(codepoint) != codepoint) self.exact = true;
		self.codepoints[self.length++] = codepoint;
		text = text[size..];
	}
}

<*
 The small letter of a capital one in the Latin, Greek and Cyrillic alphabets, and any other character
 as it is. Pairs that depend on the language, like those of the Turkish i, are left alone.
*>
fn uint small_letter(uint c) @inline
{
	if (c < 0x80) return c >= 'A' && c <= 'Z' ? c + 32 : c;
	return c < 0x530 ? small_letter_beyond_ascii(c) : c;
}

fn uint small_letter_beyond_ascii(uint c) @private
{
	switch (c)
	{
		case 0xC0..0xD6:
		case 0xD8..0xDE:     return c + 32;
		case 0x100..0x12F:
		case 0x132..0x137:   return c | 1;
		case 0x139..0x148:   return c & 1 ? c + 1 : c;
		case 0x14A..0x177:   return c | 1;
		case 0x178:          return 0xFF;
		case 0x179..0x17E:   return c & 1 ? c + 1 : c;
		case 0x200..0x21F:   return c | 1; // with Ș and Ț
		case 0x386:          return 0x3AC;
		case 0x388..0x38A:   return c + 37;
		case 0x38C:          return 0x3CC;
		case 0x38E..0x38F:   return c + 63;
		case 0x391..0x3A1:
		case 0x3A3..0x3AB:   return c + 32;
		case 0x400..0x40F:   return c + 80;
		case 0x410..0x42F:   return c + 32;
		case 0x460..0x481:
		case 0x48A..0x4BF:
		case 0x4D0..0x52F:   return c | 1;
		default:             return c;
	}
}

fn bool Needle.equals(&self, int index, uint codepoint) @inline
{
	return self.codepoints[index] == (self.exact ? codepoint : small_letter(codepoint));
}

<* Compares the text from a cell on, and finds the last cell if it is the same. *>
fn bool Terminal.matches(&self, Needle* needle, Point start, Point* end)
{
	Point point = start;
	Line* line = self.find_line(point.line);
	int matched;
	while (matched < needle.length)
	{
		if (point.x >= self.columns)
		{
			if (!line.wrapped) return false;
			point = { point.line + 1, 0 };
			line = self.find_line(point.line);
			if (!line) return false;
		}
		Cell cell = line.at(point.x);
		if (cell.flags & (WIDE_TAIL | FILLER))
		{
			point.x++;
			continue;
		}
		uint[1] single;
		uint[] text = self.text_of(cell, &single);
		if (!text.len)
		{
			single[0] = ' ';
			text = single[..];
		}
		// A letter also matches the same one with accents that are characters of their own.
		foreach (c : text)
		{
			if (matched == needle.length) break;
			if (!needle.equals(matched, c)) return false;
			matched++;
		}
		*end = { point.line, cell.flags & WIDE ? point.x + 1 : point.x };
		point.x++;
	}
	return true;
}

<* Whether a match can begin in a cell. This is asked for every cell of the history. *>
fn bool Terminal.may_begin(&self, Needle* needle, Cell* cell) @inline
{
	if (cell.flags & (WIDE_TAIL | FILLER)) return false;
	uint c = cell.codepoint;
	if (c & CLUSTER) c = self.base_of(*cell);
	return needle.equals(0, c ?: ' ');
}

<*
 Looks for the next match in one direction, and goes on at the other end after the last one.
 @param from : "Where to begin. This cell comes last, unless `inclusive` is set"
*>
fn bool Terminal.find(&self, Needle* needle, Point from, bool backwards, bool inclusive, Match* result)
{
	if (!needle.length) return false;
	sz oldest = self.grid.pushed - self.grid.history;
	sz count = self.grid.history + self.rows;
	from.line = math::clamp(from.line, oldest, oldest + count - 1);
	int step = backwards ? -1 : 1;
	// The line of `from` is visited twice: first the part ahead of it, and in the end the rest.
	for (sz i = 0; i <= count; i++)
	{
		sz number = oldest + ((from.line - oldest + i * step) % count + count) % count;
		Line* line = self.find_line(number);
		int low = 0;
		int high = line.used - 1;
		if (i == 0)
		{
			if (backwards)
			{
				high = math::min(high, inclusive ? from.x : from.x - 1);
			}
			else
			{
				low = inclusive ? from.x : from.x + 1;
			}
		}
		for (int x = backwards ? high : low; x >= low && x <= high; x += step)
		{
			if (!self.may_begin(needle, &line.cells[x])) continue;
			Point end;
			if (!self.matches(needle, { number, x }, &end)) continue;
			*result = { { number, x }, end };
			return true;
		}
	}
	return false;
}

<*
 Collects the matches in the visible rows, also those that begin above.
 @return "Their number, as far as there is room"
*>
fn int Terminal.visible_matches(&self, Needle* needle, Match[] found)
{
	if (!needle.length) return 0;
	sz first = self.grid.pushed - self.view;
	Point point = { first, 0 };
	for (int i = 0; i <= needle.length * 2 / self.columns && self.continues(point.line - 1); i++) point.line--;
	int count;
	while (point.line < first + self.rows && count < found.len)
	{
		Line* line = self.find_line(point.line);
		Point end;
		if (!line || point.x >= line.used)
		{
			point = { point.line + 1, 0 };
			continue;
		}
		if (!self.may_begin(needle, &line.cells[point.x]) || !self.matches(needle, point, &end))
		{
			point.x++;
			continue;
		}
		if (end.line >= first) found[count++] = { point, end };
		point = { end.line, end.x + 1 };
	}
	return count;
}

<* Selects a match, so that it can be seen and copied. *>
fn void Terminal.select_match(&self, Match* match)
{
	self.selection = { .active = true, .anchor = match.start, .head = match.end, .start = match.start, .end = match.end };
	self.touch_all();
}
