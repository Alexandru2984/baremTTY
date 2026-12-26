<*
 Characters that have to meet those in the neighbouring cells without a gap, whatever the
 metrics of the font are: lines, blocks, Braille patterns and the Powerline arrows. They are
 drawn for the exact size of a cell.
*>
module bt::text;
import std::math;

<*
 The four arms of U+2500 to U+257F, two bits each from the lowest: left, up, right, down.
 0 is no line, 1 a light, 2 a heavy and 3 a double one. Derived from the names of the characters.
*>
const char[128] BOX_ARMS @private = {
	0x11, 0x22, 0x44, 0x88, 0x11, 0x22, 0x44, 0x88, 0x11, 0x22, 0x44, 0x88, 0x50, 0x60, 0x90, 0xA0,
	0x41, 0x42, 0x81, 0x82, 0x14, 0x24, 0x18, 0x28, 0x05, 0x06, 0x09, 0x0A, 0x54, 0x64, 0x58, 0x94,
	0x98, 0x68, 0xA4, 0xA8, 0x45, 0x46, 0x49, 0x85, 0x89, 0x4A, 0x86, 0x8A, 0x51, 0x52, 0x61, 0x62,
	0x91, 0x92, 0xA1, 0xA2, 0x15, 0x16, 0x25, 0x26, 0x19, 0x1A, 0x29, 0x2A, 0x55, 0x56, 0x65, 0x66,
	0x59, 0x95, 0x99, 0x5A, 0x69, 0x96, 0xA5, 0x6A, 0xA6, 0x9A, 0xA9, 0xAA, 0x11, 0x22, 0x44, 0x88,
	0x33, 0xCC, 0x70, 0xD0, 0xF0, 0x43, 0xC1, 0xC3, 0x34, 0x1C, 0x3C, 0x07, 0x0D, 0x0F, 0x74, 0xDC,
	0xFC, 0x47, 0xCD, 0xCF, 0x73, 0xD1, 0xF3, 0x37, 0x1D, 0x3F, 0x77, 0xDD, 0xFF, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x01, 0x04, 0x10, 0x40, 0x02, 0x08, 0x20, 0x80, 0x21, 0x84, 0x12, 0x48,
};

const char NO_ARM @private = 0;
const char LIGHT @private = 1;
const char HEAVY @private = 2;
const char DOUBLE @private = 3;

struct Mask @private
{
	char[] coverage;
	int width;
	int height;
}

fn bool is_box_character(uint codepoint)
{
	return (codepoint >= 0x2500 && codepoint < 0x25A0) || (codepoint >= 0x2800 && codepoint < 0x2900)
		|| codepoint == 0xE0B0 || codepoint == 0xE0B2;
}

<*
 Draws a character into a mask of width * height bytes, which has to be zero before.

 @require is_box_character(codepoint) && width > 0 && height > 0
 @require coverage.len >= (sz)width * (sz)height
*>
fn void draw_box_character(uint codepoint, char[] coverage, int width, int height)
{
	Mask mask = { coverage, width, height };
	int light = math::max((int)math::round(height / 16.0), 1);
	if (codepoint < 0x2580 && BOX_ARMS[codepoint - 0x2500] && !is_dashed(codepoint))
	{
		mask.lines(BOX_ARMS[codepoint - 0x2500], light);
		return;
	}
	switch (codepoint)
	{
		case 0x2504..0x250B:
		case 0x254C..0x254F:
			mask.dashes(codepoint, light);
		case 0x256D..0x2570:
			mask.arc(codepoint, light);
		case 0x2571..0x2573:
			mask.diagonals(codepoint, light);
		case 0x2580..0x259F:
			mask.block(codepoint);
		case 0xE0B0:
		case 0xE0B2:
			mask.arrow(codepoint == 0xE0B2);
		default:
			mask.braille(codepoint);
	}
}

fn bool is_dashed(uint codepoint) @private
{
	return (codepoint >= 0x2504 && codepoint < 0x250C) || (codepoint >= 0x254C && codepoint < 0x2550);
}

<* Sets the pixels from (left, top) up to but excluding (right, bottom). *>
fn void Mask.fill(&self, int left, int top, int right, int bottom, char value = 255)
{
	left = math::max(left, 0);
	right = math::min(right, self.width);
	for (int y = math::max(top, 0); y < math::min(bottom, self.height); y++)
	{
		for (int x = left; x < right; x++) self.coverage[(sz)y * self.width + x] = value;
	}
}

<* The same, but with the axes exchanged if `vertical` is set. *>
fn void Mask.stroke(&self, bool vertical, int from, int to, int across, int thickness)
{
	if (vertical)
	{
		self.fill(across, from, across + thickness, to);
	}
	else
	{
		self.fill(from, across, to, across + thickness);
	}
}

fn void Mask.lines(&self, char arms, int light)
{
	for (int direction = 0; direction < 4; direction++)
	{
		char weight = arms >> (2 * direction) & 3;
		if (weight == NO_ARM) continue;
		bool vertical = direction % 2 == 1;
		// Arms 0 and 1 begin at the left or top edge, 2 and 3 at the opposite one.
		bool backwards = direction >= 2;
		char opposite = arms >> (2 * ((direction + 2) % 4)) & 3;
		// The perpendicular arms towards smaller and larger coordinates.
		char before = arms >> (vertical ? 0 : 2) & 3;
		char after = arms >> (vertical ? 4 : 6) & 3;

		if (weight == DOUBLE)
		{
			self.rail(vertical, backwards, light, -light, double_end(before, after, opposite, light));
			self.rail(vertical, backwards, light, light, double_end(after, before, opposite, light));
			continue;
		}
		int thickness = weight == HEAVY ? 2 * light : light;
		int length = vertical ? self.height : self.width;
		int breadth = vertical ? self.width : self.height;
		int across = (breadth - thickness) / 2;
		int end;
		if (before == HEAVY || after == HEAVY || (weight == HEAVY && opposite))
		{
			// Fill the corner, or meet the other arm in the middle.
			int middle = (length - 2 * light) / 2;
			self.stroke(vertical, backwards ? middle : 0, backwards ? length : middle + 2 * light, across, thickness);
			continue;
		}
		if (!opposite && (before == DOUBLE || after == DOUBLE)) end = before == after ? -light : light;
		int middle = (length - light) / 2;
		self.stroke(vertical, backwards ? middle - end : 0, backwards ? length : middle + end + light, across, thickness);
	}
}

<*
 How far one of the lines of a double arm goes beyond the center. `near` is the perpendicular arm
 on its own side, `far` the one on the other.
*>
fn int double_end(char near, char far, char opposite, int light) @private
{
	if (near == DOUBLE) return -light;
	if (opposite == NO_ARM && near == NO_ARM && far == DOUBLE) return light;
	return 0;
}

fn void Mask.rail(&self, bool vertical, bool backwards, int light, int offset, int end)
{
	int length = vertical ? self.height : self.width;
	int breadth = vertical ? self.width : self.height;
	int middle = (length - light) / 2;
	int across = (breadth - light) / 2 + offset;
	self.stroke(vertical, backwards ? middle - end : 0, backwards ? length : middle + end + light, across, light);
}

fn void Mask.dashes(&self, uint codepoint, int light)
{
	int count = codepoint >= 0x254C ? 2 : codepoint >= 0x2508 ? 4 : 3;
	bool vertical = codepoint & 2 != 0;
	int thickness = codepoint & 1 ? 2 * light : light;
	int length = vertical ? self.height : self.width;
	int breadth = vertical ? self.width : self.height;
	// U+254C to U+254F start with the horizontal ones as well.
	for (int i = 0; i < count; i++)
	{
		int from = length * i / count;
		int next = length * (i + 1) / count;
		int gap = math::max((next - from) / 3, 1);
		self.stroke(vertical, from, next - gap, (breadth - thickness) / 2, thickness);
	}
}

<* Coverage of a pixel whose center has this distance from the middle of a line. *>
fn char line_coverage(double distance, double thickness) @private
{
	return (char)(math::clamp(thickness / 2 + 0.5 - distance, 0.0, 1.0) * 255);
}

fn void Mask.arc(&self, uint codepoint, int light)
{
	bool down = codepoint <= 0x256E;
	bool right = codepoint == 0x256D || codepoint == 0x2570;
	double center_x = (double)((self.width - light) / 2) + light / 2.0;
	double center_y = (double)((self.height - light) / 2) + light / 2.0;
	double radius = math::min(self.width, self.height) / 2.0;
	// Center of the circle.
	double x0 = right ? center_x + radius : center_x - radius;
	double y0 = down ? center_y + radius : center_y - radius;
	for (int y = 0; y < self.height; y++)
	{
		for (int x = 0; x < self.width; x++)
		{
			double px = x + 0.5;
			double py = y + 0.5;
			bool beside = right ? px >= x0 : px <= x0;
			bool beyond = down ? py >= y0 : py <= y0;
			double distance;
			switch
			{
				case beside && beyond:
					continue;
				case beside:
					distance = math::abs(py - center_y);
				case beyond:
					distance = math::abs(px - center_x);
				default:
					distance = math::abs(math::sqrt((px - x0) * (px - x0) + (py - y0) * (py - y0)) - radius);
			}
			self.coverage[(sz)y * self.width + x] = line_coverage(distance, light);
		}
	}
}

fn void Mask.diagonals(&self, uint codepoint, int light)
{
	double w = self.width;
	double h = self.height;
	double length = math::sqrt(w * w + h * h);
	for (int y = 0; y < self.height; y++)
	{
		for (int x = 0; x < self.width; x++)
		{
			double px = x + 0.5;
			double py = y + 0.5;
			char falling = line_coverage(math::abs(px * h - py * w) / length, light);
			char rising = line_coverage(math::abs(px * h + py * w - w * h) / length, light);
			if (codepoint == 0x2571) falling = 0;
			if (codepoint == 0x2572) rising = 0;
			self.coverage[(sz)y * self.width + x] = math::max(falling, rising);
		}
	}
}

fn void Mask.block(&self, uint codepoint)
{
	int w = self.width;
	int h = self.height;
	// Rounded the same way in both directions, so complementary blocks do not overlap.
	int middle_x = (w + 1) / 2;
	int middle_y = (h + 1) / 2;
	switch (codepoint)
	{
		case 0x2580:         self.fill(0, 0, w, middle_y);
		case 0x2581..0x2588: self.fill(0, h - eighths(h, (int)codepoint - 0x2580), w, h);
		case 0x2589..0x258F: self.fill(0, 0, eighths(w, 0x2590 - (int)codepoint), h);
		case 0x2590:         self.fill(middle_x, 0, w, h);
		case 0x2591..0x2593: self.fill(0, 0, w, h, (char)((codepoint - 0x2590) * 64));
		case 0x2594:         self.fill(0, 0, w, eighths(h, 1));
		case 0x2595:         self.fill(w - eighths(w, 1), 0, w, h);
		default:
			// Bits: upper left, upper right, lower left, lower right.
			const char[10] QUADRANTS = { 0b0100, 0b1000, 0b0001, 0b1101, 0b1001, 0b0111, 0b1011, 0b0010, 0b0110, 0b1110 };
			char set = QUADRANTS[codepoint - 0x2596];
			if (set & 1) self.fill(0, 0, middle_x, middle_y);
			if (set & 2) self.fill(middle_x, 0, w, middle_y);
			if (set & 4) self.fill(0, middle_y, middle_x, h);
			if (set & 8) self.fill(middle_x, middle_y, w, h);
	}
}

<* At least one pixel, or a thin block would disappear. *>
fn int eighths(int size, int count) @private => math::max((size * count + 4) / 8, 1);

fn void Mask.braille(&self, uint codepoint)
{
	int size = math::max(math::min(self.width / 4, self.height / 8), 1);
	for (int dot = 0; dot < 8; dot++)
	{
		if (!(codepoint >> dot & 1)) continue;
		// Dots 1 to 3 and 4 to 6 are the columns, 7 and 8 were added below.
		int column = dot < 6 ? dot / 3 : dot - 6;
		int row = dot < 6 ? dot % 3 : 3;
		int x = (2 * column + 1) * self.width / 4 - size / 2;
		int y = (2 * row + 1) * self.height / 8 - size / 2;
		self.fill(x, y, x + size, y + size);
	}
}

<* A triangle that points right, or left. *>
fn void Mask.arrow(&self, bool left)
{
	const int SAMPLES = 4;
	for (int y = 0; y < self.height; y++)
	{
		for (int x = 0; x < self.width; x++)
		{
			int inside;
			for (int i = 0; i < SAMPLES * SAMPLES; i++)
			{
				double px = (x + (i % SAMPLES + 0.5) / SAMPLES) / self.width;
				double py = (y + ((double)(i / SAMPLES) + 0.5) / SAMPLES) / self.height;
				if (left) px = 1 - px;
				if (px <= 1 - math::abs(2 * py - 1)) inside++;
			}
			self.coverage[(sz)y * self.width + x] = (char)(inside * 255 / (SAMPLES * SAMPLES));
		}
	}
}
