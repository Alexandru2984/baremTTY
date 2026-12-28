<*
 Splits the output of a program into text and control sequences, following the state machine for
 DEC compatible terminals by Paul Williams (https://vt100.net/emu/dec_ansi_parser), with UTF-8
 text and without the 8-bit control characters it rules out.

 Sequences may be cut anywhere between two calls of feed(), and any input is acceptable.
*>
module bt::term;
import std::math;

const int MAX_PARAMETERS = 32;
const int MAX_PARAMETER = 65535;

enum ParserState @private
{
	GROUND,
	ESCAPE,
	ESCAPE_INTERMEDIATE,
	CSI_PARAMETER,
	CSI_INTERMEDIATE,
	<* A malformed CSI sequence is skipped up to its end. *>
	CSI_IGNORE,
	OSC,
	DCS,
	APC,
	<* SOS and PM strings, neither of which is supported. *>
	IGNORED_STRING,
	<* An ESC inside of a string, which ends it. *>
	STRING_ESCAPE,
}

struct Parser
{
	ParserState state;
	<* The kind of string that an ESC ended, maybe. *>
	ParserState ended_string;

	int[MAX_PARAMETERS] parameters;
	<* Bit i: parameter i was given. *>
	uint present;
	<* Bit i: parameter i follows a colon and belongs to the one before it. *>
	uint joined;
	int count;
	<* One of <=>? right after CSI, or 0. *>
	char prefix;
	<* Character before the final one, 0 if there is none. Sequences with two are not supported. *>
	char intermediate;
	bool too_many;

	<* See strings.c3. *>
	char[] string;
	sz string_length;
	bool too_long;

	<* Unfinished UTF-8 character: bits so far, bytes missing, range of the next byte. *>
	uint codepoint;
	int missing;
	char lowest;
	char highest;
}
$assert MAX_PARAMETERS <= 32;

<* Interprets output of the program in the terminal. *>
fn void Terminal.feed(&self, char[] data)
{
	Parser* parser = &self.parser;
	for (sz i = 0; i < data.len;)
	{
		char c = data[i];
		// Shortcuts for what most output consists of. Everything also works without them.
		if (parser.state == GROUND && !parser.missing)
		{
			sz length;
			switch
			{
				case c >= 0x20:
					length = self.print_text(data[i..]);
				case c == 0x1B:
					length = self.whole_csi(data[i..]);
				case c == '\r':
					self.carriage_return();
					length = 1;
				case c == '\n':
					self.newline();
					length = 1;
			}
			if (length)
			{
				i += length;
				continue;
			}
		}
		else if (c >= ' ' && parser.state >= ParserState.OSC && parser.state <= ParserState.APC)
		{
			sz length = parser.collect_text(data[i..]);
			if (length)
			{
				i += length;
				continue;
			}
		}
		self.step(c);
		i++;
	}
}

<*
 Handles a control sequence that is complete and has neither intermediate nor control characters in
 it. Returns its length, or 0 without having changed anything but the parameters.
*>
fn sz Terminal.whole_csi(&self, char[] data)
{
	Parser* parser = &self.parser;
	if (data.len < 3 || data[1] != '[') return 0;
	sz position = 2;
	char prefix;
	if (data[2] >= '<' && data[2] <= '?')
	{
		prefix = data[2];
		position++;
	}
	int count;
	uint present;
	uint joined;
	int value;
	while (position < data.len)
	{
		char c = data[position++];
		uint digit = (uint)c - '0';
		if (digit < 10)
		{
			value = math::min(value * 10 + (int)digit, MAX_PARAMETER);
			present |= 1u << count;
			continue;
		}
		parser.parameters[count] = value;
		if (c == ';' || c == ':')
		{
			if (++count == MAX_PARAMETERS) return 0;
			if (c == ':') joined |= 1u << count;
			value = 0;
			continue;
		}
		if (c < 0x40 || c >= 0x7F) return 0;
		parser.count = count;
		parser.present = present;
		parser.joined = joined;
		parser.prefix = prefix;
		parser.intermediate = 0;
		self.finish_csi(c);
		return position;
	}
	return 0;
}

<* Number of bytes from ' ' to '~' at the start of `data`. *>
fn sz printable_length(char[] data) @private @inline
{
	const ulong ONES = 0x0101010101010101;
	const ulong HIGH = 0x80 * ONES;
	sz length;
	while (length + 8 <= data.len)
	{
		ulong chunk = mem::load((ulong*)&data[length], $align: 1);
		// The high bits of bytes below ' ', of DEL and of those above. Borrows and carries can only
		// falsify the bytes after the first one found.
		ulong other = ((chunk - ' ' * ONES) | (chunk + ONES) | chunk) & HIGH;
		if (other) return length + (sz)other.ctz() / 8;
		length += 8;
	}
	while (length < data.len && data[length] >= ' ' && data[length] <= '~') length++;
	return length;
}

<*
 Decodes a character of more than one byte. Returns its size, or 0 if it is malformed, cut off or
 one of the control characters U+0080 to U+009F.
*>
fn int decode(char[] data, uint* codepoint) @private @inline
{
	if (data.len < 2) return 0;
	uint first = data[0];
	uint second = data[1];
	if (second & 0xC0 != 0x80) return 0;
	uint value;
	switch
	{
		case first < 0xC2:
			return 0;
		case first < 0xE0:
			value = (first & 0x1F) << 6 | (second & 0x3F);
			if (value < 0xA0) return 0;
			*codepoint = value;
			return 2;
		case first < 0xF0:
			if (data.len < 3 || data[2] & 0xC0 != 0x80) return 0;
			value = (first & 0x0F) << 12 | (second & 0x3F) << 6 | (data[2] & 0x3F);
			if (value < 0x800 || (value >= 0xD800 && value < 0xE000)) return 0;
			*codepoint = value;
			return 3;
		default:
			if (first > 0xF4 || data.len < 4 || data[2] & 0xC0 != 0x80 || data[3] & 0xC0 != 0x80) return 0;
			value = (first & 0x07) << 18 | (second & 0x3F) << 12 | ((uint)data[2] & 0x3F) << 6 | (data[3] & 0x3F);
			if (value < 0x10000 || value > 0x10FFFF) return 0;
			*codepoint = value;
			return 4;
	}
}

fn void Terminal.step(&self, char c)
{
	Parser* parser = &self.parser;
	if (parser.missing)
	{
		if (c >= parser.lowest && c <= parser.highest)
		{
			parser.codepoint = parser.codepoint << 6 | (c & 0x3F);
			parser.lowest = 0x80;
			parser.highest = 0xBF;
			// U+0080 to U+009F are control characters without a use in UTF-8.
			if (--parser.missing == 0 && parser.codepoint >= 0xA0) self.print(parser.codepoint);
			return;
		}
		// The bytes so far cannot become a character, but this one may start another.
		parser.missing = 0;
		self.print(REPLACEMENT);
	}

	// These work everywhere, even in the middle of a sequence.
	if (parser.state < ParserState.OSC)
	{
		switch (c)
		{
			case 0x1B:
				parser.state = ESCAPE;
				parser.intermediate = 0;
				return;
			case 0x18:
			case 0x1A:
				parser.state = GROUND;
				return;
			case 0x00..0x17:
			case 0x19:
			case 0x1C..0x1F:
				self.control(c);
				return;
			case 0x7F:
				return;
			default:
				break;
		}
	}

	switch (parser.state)
	{
		case GROUND:
			self.start_codepoint(c);
		case ESCAPE:
			self.escape(c);
		case ESCAPE_INTERMEDIATE:
			if (c < 0x30)
			{
				parser.intermediate = 0xFF; // two of them: nothing that is known
				return;
			}
			parser.state = GROUND;
			self.escape_dispatch(c);
		case CSI_PARAMETER:
			self.csi_parameter(c);
		case CSI_INTERMEDIATE:
			if (c < 0x30)
			{
				parser.intermediate = 0xFF;
				return;
			}
			if (c < 0x40)
			{
				parser.state = CSI_IGNORE;
				return;
			}
			self.finish_csi(c);
		case CSI_IGNORE:
			if (c >= 0x40) parser.state = GROUND;
		case OSC:
		case DCS:
		case APC:
		case IGNORED_STRING:
			switch (c)
			{
				case 0x07:
					if (parser.state == OSC) self.finish_string(OSC, true);
				case 0x18:
				case 0x1A:
					parser.state = GROUND;
				case 0x1B:
					parser.ended_string = parser.state;
					parser.state = STRING_ESCAPE;
				default:
					if (parser.state != IGNORED_STRING && c >= 0x20) parser.collect(c);
			}
		case STRING_ESCAPE:
			bool ended = c == '\\';
			if (ended) self.finish_string(parser.ended_string, false);
			parser.state = GROUND;
			if (ended) return;
			// Not a string terminator, but the start of another sequence.
			parser.state = ESCAPE;
			parser.intermediate = 0;
			self.step(c);
	}
}

<*
 The range for the second byte rules out overlong forms, surrogates and numbers beyond Unicode, so
 each maximal part that could have become a character is replaced by one U+FFFD, as recommended
 by the Unicode Standard.
*>
fn void Terminal.start_codepoint(&self, char c)
{
	Parser* parser = &self.parser;
	parser.lowest = 0x80;
	parser.highest = 0xBF;
	switch
	{
		case c < 0x80:
			self.print(c);
		case c >= 0xC2 && c < 0xE0:
			parser.codepoint = c & 0x1F;
			parser.missing = 1;
		case c >= 0xE0 && c < 0xF0:
			parser.codepoint = c & 0x0F;
			parser.missing = 2;
			if (c == 0xE0) parser.lowest = 0xA0;
			if (c == 0xED) parser.highest = 0x9F;
		case c >= 0xF0 && c < 0xF5:
			parser.codepoint = c & 0x07;
			parser.missing = 3;
			if (c == 0xF0) parser.lowest = 0x90;
			if (c == 0xF4) parser.highest = 0x8F;
		default:
			self.print(REPLACEMENT);
	}
}

fn void Terminal.escape(&self, char c)
{
	Parser* parser = &self.parser;
	switch (c)
	{
		case '[':
			parser.state = CSI_PARAMETER;
			parser.count = 0;
			parser.present = 0;
			parser.joined = 0;
			parser.prefix = 0;
			parser.intermediate = 0;
			parser.too_many = false;
			parser.parameters[0] = 0;
		case ']':
			parser.start_string(OSC);
		case 'P':
			parser.start_string(DCS);
		case '_':
			parser.start_string(APC);
		case 'X':
		case '^':
			parser.state = IGNORED_STRING;
		case 0x20..0x2F:
			parser.intermediate = c;
			parser.state = ESCAPE_INTERMEDIATE;
		default:
			parser.state = GROUND;
			self.escape_dispatch(c);
	}
}

fn void Terminal.csi_parameter(&self, char c)
{
	Parser* parser = &self.parser;
	switch (c)
	{
		case '0'..'9':
			if (parser.too_many) return;
			int value = parser.parameters[parser.count] * 10 + (c - '0');
			parser.parameters[parser.count] = math::min(value, MAX_PARAMETER);
			parser.present |= 1u << parser.count;
		case ';':
		case ':':
			if (parser.count == MAX_PARAMETERS - 1) parser.too_many = true;
			if (parser.too_many) return;
			parser.count++;
			parser.parameters[parser.count] = 0;
			if (c == ':') parser.joined |= 1u << parser.count;
		case '<'..'?':
			if (parser.count || parser.present || parser.prefix)
			{
				parser.state = CSI_IGNORE;
				return;
			}
			parser.prefix = c;
		case 0x20..0x2F:
			parser.intermediate = c;
			parser.state = CSI_INTERMEDIATE;
		default:
			self.finish_csi(c);
	}
}

fn void Terminal.finish_csi(&self, char c)
{
	Parser* parser = &self.parser;
	parser.state = GROUND;
	// Bytes outside of ASCII do not belong into a sequence.
	if (c >= 0x7F) return;
	parser.count++;
	self.csi_dispatch(c);
}

<* Value of a parameter, or `fallback` if it was left out. *>
fn int Parser.get(&self, int index, int fallback = 0)
{
	if (index >= self.count || !(self.present >> index & 1)) return fallback;
	return self.parameters[index];
}

<* A repetition count: 0 and a missing parameter both mean 1. *>
fn int Parser.repeat(&self, int index = 0) => math::max(self.get(index, 1), 1);
