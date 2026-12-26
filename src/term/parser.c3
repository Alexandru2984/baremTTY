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
<* Longer OSC strings are ignored. Titles and colors need far less. *>
const sz MAX_STRING = 4096;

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
	<* DCS, SOS, PM and APC strings, none of which is supported. *>
	IGNORED_STRING,
	<* An ESC inside of a string, which ends it. *>
	STRING_ESCAPE,
}

struct Parser
{
	ParserState state;
	bool is_osc;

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

	char[MAX_STRING] string;
	sz string_length;

	<* Unfinished UTF-8 character: bits so far, bytes missing, smallest value of this length. *>
	uint codepoint;
	int missing;
	uint minimum;
}
$assert MAX_PARAMETERS <= 32;

<* Interprets output of the program in the terminal. *>
fn void Terminal.feed(&self, char[] data)
{
	Parser* parser = &self.parser;
	for (sz i = 0; i < data.len;)
	{
		char c = data[i];
		if (parser.state == GROUND && !parser.missing && c >= 0x20 && c < 0x7F)
		{
			sz length = printable_length(data[i..]);
			self.print_ascii(data[i:length]);
			i += length;
			continue;
		}
		self.step(c);
		i++;
	}
}

<* Number of bytes from ' ' to '~' at the start of `data`. *>
fn sz printable_length(char[] data) @private
{
	foreach (i, c : data)
	{
		if (c < 0x20 || c >= 0x7F) return i;
	}
	return data.len;
}

fn void Terminal.step(&self, char c)
{
	Parser* parser = &self.parser;
	if (parser.missing)
	{
		if (c & 0xC0 == 0x80)
		{
			parser.codepoint = parser.codepoint << 6 | (c & 0x3F);
			if (--parser.missing == 0) self.finish_codepoint();
			return;
		}
		// A new character starts before the last one was complete.
		parser.missing = 0;
		self.print(REPLACEMENT);
	}

	// These work everywhere, even in the middle of a sequence.
	if (parser.state != OSC && parser.state != IGNORED_STRING && parser.state != STRING_ESCAPE)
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
		case IGNORED_STRING:
			switch (c)
			{
				case 0x07:
					if (parser.state == OSC) self.finish_osc(true);
				case 0x18:
				case 0x1A:
					parser.state = GROUND;
				case 0x1B:
					parser.is_osc = parser.state == OSC;
					parser.state = STRING_ESCAPE;
				default:
					if (parser.state != OSC || c < 0x20) return;
					// One more than allowed marks the string as too long.
					if (parser.string_length < MAX_STRING) parser.string[parser.string_length] = c;
					if (parser.string_length <= MAX_STRING) parser.string_length++;
			}
		case STRING_ESCAPE:
			bool ended = c == '\\';
			if (ended && parser.is_osc) self.finish_osc(false);
			parser.state = GROUND;
			if (ended) return;
			// Not a string terminator, but the start of another sequence.
			parser.state = ESCAPE;
			parser.intermediate = 0;
			self.step(c);
	}
}

fn void Terminal.start_codepoint(&self, char c)
{
	Parser* parser = &self.parser;
	switch
	{
		case c < 0x80:
			self.print(c);
		case c >= 0xC2 && c < 0xE0:
			parser.codepoint = c & 0x1F;
			parser.missing = 1;
			parser.minimum = 0x80;
		case c >= 0xE0 && c < 0xF0:
			parser.codepoint = c & 0x0F;
			parser.missing = 2;
			parser.minimum = 0x800;
		case c >= 0xF0 && c < 0xF5:
			parser.codepoint = c & 0x07;
			parser.missing = 3;
			parser.minimum = 0x10000;
		default:
			self.print(REPLACEMENT);
	}
}

fn void Terminal.finish_codepoint(&self)
{
	uint codepoint = self.parser.codepoint;
	bool surrogate = codepoint >= 0xD800 && codepoint < 0xE000;
	if (codepoint < self.parser.minimum || codepoint > 0x10FFFF || surrogate) codepoint = REPLACEMENT;
	// U+0080 to U+009F are control characters without a use in UTF-8.
	if (codepoint >= 0x80 && codepoint < 0xA0) return;
	self.print(codepoint);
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
			parser.state = OSC;
			parser.string_length = 0;
		case 'P':
		case 'X':
		case '^':
		case '_':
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
