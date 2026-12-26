<* Colors of the terminal, as 0xRRGGBB. Programs can change them. *>
module bt::term;

const uint DEFAULT_FOREGROUND = 0xD7DEE8;
const uint DEFAULT_BACKGROUND = 0x10141A;
const uint DEFAULT_CURSOR = 0x4FC3F7;

const uint[16] BASE_COLORS @private = {
	0x262D38, 0xE5626B, 0x81C784, 0xFFD54F, 0x5CA8F5, 0xC583DB, 0x4DC4CF, 0xC9D1DC,
	0x5C6A7E, 0xFF8A8F, 0xA5E0A8, 0xFFE57F, 0x8CC6FF, 0xDFA6EE, 0x84DFE8, 0xF4F7FB,
};

struct Palette
{
	uint[256] colors;
	uint foreground;
	uint background;
	uint cursor;
}

<* The colors without any configuration. *>
fn Palette initial_palette()
{
	Palette palette = { .foreground = DEFAULT_FOREGROUND, .background = DEFAULT_BACKGROUND, .cursor = DEFAULT_CURSOR };
	for (int i = 0; i < 256; i++) palette.colors[i] = initial_color(i);
	return palette;
}

<* 16 base colors, a cube of 6x6x6 and 24 shades of gray, as in xterm. *>
fn uint initial_color(int index)
{
	if (index < 16) return BASE_COLORS[index];
	if (index >= 232) return (uint)(8 + (index - 232) * 10) * 0x010101;
	int rest = index - 16;
	uint red = cube_level(rest / 36);
	uint green = cube_level(rest / 6 % 6);
	uint blue = cube_level(rest % 6);
	return red << 16 | green << 8 | blue;
}

fn uint cube_level(int step) @private => step ? (uint)(55 + step * 40) : 0;

<* Resolves the color of a cell. *>
fn uint Palette.resolve(&self, uint color, uint fallback) @inline
{
	switch (color >> 24)
	{
		case COLOR_INDEXED >> 24: return self.colors[color & 0xFF];
		case COLOR_RGB >> 24:     return color & 0xFFFFFF;
		default:                  return fallback;
	}
}

<* Parses `#RRGGBB` or `rgb:R/G/B` with one to four digits each, as sent by OSC 4, 10, 11 and 12. *>
fn uint? parse_color(String text)
{
	uint[3] channels;
	if (text.starts_with("#") && text.len == 7)
	{
		for (int i = 0; i < 3; i++) channels[i] = parse_channel(text[1 + i * 2:2])!;
	}
	else if (text.starts_with("rgb:"))
	{
		text = text[4..];
		for (int i = 0; i < 3; i++)
		{
			sz end = i == 2 ? text.len : text.index_of_char('/')!;
			channels[i] = parse_channel(text[:end])!;
			if (i < 2) text = text[end + 1..];
		}
	}
	else
	{
		return NOT_A_COLOR~;
	}
	return channels[0] << 16 | channels[1] << 8 | channels[2];
}

excuse NOT_A_COLOR;

<* Scales one to four hexadecimal digits to 0 to 255. *>
fn uint? parse_channel(String digits) @private
{
	if (digits.len < 1 || digits.len > 4) return NOT_A_COLOR~;
	uint value;
	foreach (c : digits)
	{
		if (!c.is_xdigit()) return NOT_A_COLOR~;
		value = value * 16 + (c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10);
	}
	uint maximum = (1u << (4 * (uint)digits.len)) - 1;
	return (value * 255 + maximum / 2) / maximum;
}
