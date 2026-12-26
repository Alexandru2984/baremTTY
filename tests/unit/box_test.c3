module bt::tests::box @private;
import bt::text @public;

const int WIDTH = 9;
const int HEIGHT = 18;

struct Cell
{
	char[WIDTH * HEIGHT] coverage;
}

fn Cell draw(uint codepoint)
{
	Cell cell;
	text::draw_box_character(codepoint, &cell.coverage, WIDTH, HEIGHT);
	return cell;
}

fn bool Cell.at(&self, int x, int y) => self.coverage[y * WIDTH + x] != 0;

<* Bits like in the table: whether anything touches the left, upper, right and lower edge. *>
fn int Cell.edges(&self)
{
	int edges;
	for (int x = 0; x < WIDTH; x++)
	{
		if (self.at(x, 0)) edges |= 2;
		if (self.at(x, HEIGHT - 1)) edges |= 8;
	}
	for (int y = 0; y < HEIGHT; y++)
	{
		if (self.at(0, y)) edges |= 1;
		if (self.at(WIDTH - 1, y)) edges |= 4;
	}
	return edges;
}

<* Number of pixels that can be reached from one of them. All of the drawing if it is connected. *>
fn int Cell.connected(&self)
{
	bool[WIDTH * HEIGHT] seen;
	foreach (i, value : self.coverage)
	{
		if (!value) continue;
		seen[i] = true;
		break;
	}
	bool again = true;
	int count;
	while (again)
	{
		again = false;
		count = 0;
		for (int y = 0; y < HEIGHT; y++)
		{
			for (int x = 0; x < WIDTH; x++)
			{
				int i = y * WIDTH + x;
				if (seen[i]) count++;
				if (seen[i] || !self.at(x, y)) continue;
				if ((x && seen[i - 1]) || (x < WIDTH - 1 && seen[i + 1]) || (y && seen[i - WIDTH]) || (y < HEIGHT - 1 && seen[i + WIDTH]))
				{
					seen[i] = true;
					again = true;
				}
			}
		}
	}
	return count;
}

fn int Cell.filled(&self)
{
	int count;
	foreach (value : self.coverage) count += value ? 1 : 0;
	return count;
}

module bt::tests::box @test;
import std::core::test;
import bt::text @public;

fn void lines_reach_exactly_their_edges()
{
	for (uint c = 0x2500; c < 0x2580; c++)
	{
		char arms = text::BOX_ARMS[c - 0x2500];
		if (!arms || text::is_dashed(c)) continue;
		int expected;
		for (int i = 0; i < 4; i++) if (arms >> (2 * i) & 3) expected |= 1 << i;
		Cell cell = draw(c);
		test::eq(cell.edges(), expected);
		// Apart from double lines, all parts of a character touch each other.
		bool has_double;
		for (int i = 0; i < 4; i++) if ((arms >> (2 * i) & 3) == text::DOUBLE) has_double = true;
		if (!has_double) test::eq(cell.connected(), cell.filled());
	}
	test::eq(draw(0x256D).edges(), 4 | 8);
	test::eq(draw(0x2570).edges(), 2 | 4);
}

fn void blocks_complement_each_other()
{
	const uint[2][*] PAIRS = { { 0x2580, 0x2584 }, { 0x258C, 0x2590 }, { 0x259A, 0x259E }, { 0x2596, 0x259C }, { 0x2598, 0x259F } };
	foreach (pair : PAIRS)
	{
		Cell first = draw(pair[0]);
		Cell second = draw(pair[1]);
		for (int i = 0; i < WIDTH * HEIGHT; i++) test::eq((int)first.coverage[i] + second.coverage[i], 255);
	}
	test::eq(draw(0x2588).filled(), WIDTH * HEIGHT);
	test::eq((int)draw(0x2592).coverage[0], 128);
}

fn void every_character_is_drawn_at_any_size()
{
	char[40 * 60] memory;
	for (uint c = 0x2500; c < 0x2900; c++)
	{
		if (!text::is_box_character(c) || c == 0x2800) continue;
		const int[2][*] SIZES = { { 1, 1 }, { 3, 5 }, { 9, 18 }, { 40, 60 } };
		foreach (size : SIZES)
		{
			char[] mask = memory[:(sz)(size[0] * size[1])];
			mask[..] = 0;
			text::draw_box_character(c, mask, size[0], size[1]);
			if (size[0] < 9) continue; // too small to show everything
			bool drawn = false;
			foreach (value : mask) drawn |= value != 0;
			assert(drawn, "U+%04X is empty at %dx%d", c, size[0], size[1]);
		}
	}
}

fn void missing_characters_come_from_other_fonts() => @pool()
{
	Font font;
	defer font.free();
	font.load(text::find_monospace(tmem)!!, 15)!!;
	// Whether an installed font has the character depends on the machine, but it must always fit.
	const uint[*] MISSING = { 0x4E16, 0xAC00, 0x1F600, 0xF115, 0x10FFFD };
	foreach (codepoint : MISSING)
	{
		Glyph* glyph = font.glyph(codepoint, 2)!!;
		assert(glyph.width <= 2 * font.advance + 2, "U+%04X is %d pixels wide", codepoint, glyph.width);
	}
}
