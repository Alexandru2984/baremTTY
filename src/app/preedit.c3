<*
 Text that an input method is still working on. It is shown over the row of the cursor, underlined,
 but belongs neither to the screen nor to the program before it is finished.
*>
module bt::app;
import std::math @norecurse, std::core::string::conv;
import bt::gfx, bt::term, bt::text, bt::unicode;

<* Input methods send a few words. Whatever is longer than this is not shown. *>
const int MAX_PREEDIT @private = 256;

<* One grapheme cluster. *>
struct PreeditPart @private
{
	int first;
	int count;
	int width;
	<* Being changed right now, for example the word that suggestions are shown for. *>
	bool marked;
}

struct Preedit
{
	uint[MAX_PREEDIT] codepoints;
	PreeditPart[MAX_PREEDIT] parts;
	int part_count;
	int codepoint_count;
	<* The number of parts before the caret, -1 if it is hidden. *>
	int caret;
}

fn bool Preedit.active(&self) => self.part_count > 0;

<*
 @param begin : "Where the marked text or the caret is, in bytes of the text, -1 for nowhere"
*>
fn void Preedit.set(&self, String text, int begin, int end, int ambiguous_width)
{
	self.part_count = 0;
	self.codepoint_count = 0;
	self.caret = -1;
	Segmenter segmenter;
	int offset;
	while (text.len && self.codepoint_count < MAX_PREEDIT)
	{
		sz size = text.len;
		Char32? decoded = conv::utf8_to_char32(text.ptr, &size);
		if (catch decoded) break;
		if (offset == begin) self.caret = self.part_count;
		uint codepoint = (uint)decoded;
		text = text[size..];
		int start = offset;
		offset += (int)size;
		if (codepoint < ' ' || (codepoint >= 0x7F && codepoint < 0xA0)) continue;

		char properties = unicode::properties(codepoint);
		BreakClass class = unicode::class_of(properties);
		self.codepoints[self.codepoint_count++] = codepoint;
		if (self.part_count && segmenter.joins(class))
		{
			PreeditPart* last = &self.parts[self.part_count - 1];
			last.count++;
			if (codepoint == 0xFE0F) last.width = 2;
			continue;
		}
		if (!self.part_count) segmenter.start(class);
		self.parts[self.part_count++] = {
			.first = self.codepoint_count - 1,
			.count = 1,
			.width = math::max(unicode::width_of(properties, ambiguous_width), 1),
			.marked = start >= begin && start < end,
		};
	}
	if (offset == begin) self.caret = self.part_count;
}

<* Where the preedit goes in a row of `columns`, so that its end or the caret can be seen. *>
struct PreeditPlace
{
	<* The first part that is shown. *>
	int first;
	int column;
	<* The column of the caret, or of the first part without one. *>
	int caret;
}

fn PreeditPlace Preedit.place(&self, int cursor, int columns)
{
	int total;
	foreach (&part : self.parts[:self.part_count]) total += part.width;
	PreeditPlace place = { .column = math::clamp(columns - total, 0, cursor) };
	int last = self.caret < 0 ? self.part_count : self.caret;
	int before;
	foreach (&part : self.parts[:last]) before += part.width;
	// Leave a column for the caret.
	while (before > columns - 1 && place.first < last) before -= self.parts[place.first++].width;
	place.caret = place.column + (self.caret < 0 ? 0 : before);
	return place;
}

fn void View.draw_preedit(&self, Framebuffer* target, Terminal* terminal, Preedit* preedit)
{
	Rect area = gfx::clip(self.row_area(terminal.cursor.y), target.width, target.height);
	if (!area.width) return;
	Framebuffer strip = { &target.row(area.y)[area.x], area.width, area.height, target.stride };
	Canvas canvas = { &strip, self.kernels };
	uint color = terminal.palette.foreground;
	PreeditPlace place = preedit.place(terminal.cursor.x, self.columns);
	int x = place.column;
	foreach (&part : preedit.parts[place.first:preedit.part_count - place.first])
	{
		if (x + part.width > self.columns) break;
		uint background = part.marked ? self.selection_color : terminal.palette.background;
		canvas.fill_rect({ x * self.cell_width, 0, part.width * self.cell_width, self.cell_height }, background);
		uint[] codepoints = preedit.codepoints[part.first:part.count];
		Glyph* glyph;
		if (part.count > 1)
		{
			glyph = self.font.cluster(codepoints, part.width, REGULAR);
		}
		else if (codepoints[0] > ' ')
		{
			glyph = self.font.glyph(codepoints[0], part.width, REGULAR);
		}
		if (glyph) self.font.draw_glyph(&canvas, glyph, x * self.cell_width, 0, color);
		for (int i = 0; i < part.width; i++) self.underline(&canvas, x + i, 0, color);
		x += part.width;
	}
	if (preedit.caret < 0) return;
	int thickness = math::max(self.scale.pixels(2), self.cell_height / 10);
	int left = math::min(place.caret * self.cell_width, area.width - thickness);
	canvas.fill_rect({ left, 0, thickness, self.cell_height }, terminal.palette.cursor);
}
