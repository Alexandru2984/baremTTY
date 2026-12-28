<*
 Control strings: OSC sets titles, colors, links and the clipboard, DCS asks for the state of the
 terminal, APC is for images. The parser collects their contents, whose size is bounded. Unknown ones are ignored.
*>
module bt::term;
import std::encoding::base64, std::encoding::hex, std::math;

<* Longer strings are ignored. Titles, colors and links need far less. *>
const sz MAX_STRING = 4096;
<* What a program may put into the clipboard at once. *>
const sz MAX_CLIPBOARD = 1 << 20;
const sz MAX_CLIPBOARD_STRING @private = MAX_CLIPBOARD / 3 * 4 + 64;

<* Collects one more character of a string. *>
fn void Parser.collect(&self, char c) @inline
{
	if (self.string_length == self.string.len && !self.enlarge_string()) return;
	self.string[self.string_length++] = c;
}

<* Collects the printable ASCII characters at the start of `data`. Returns how many there are. *>
fn sz Parser.collect_text(&self, char[] data)
{
	sz length = printable_length(data);
	sz done;
	while (done < length && !self.too_long)
	{
		sz count = math::min(length - done, self.string.len - self.string_length);
		self.string[self.string_length : count] = data[done : count];
		self.string_length += count;
		done += count;
		if (done < length) self.enlarge_string();
	}
	return length;
}

<* Makes room for more of the string unless it is too long already. *>
fn bool Parser.enlarge_string(&self)
{
	sz length = self.string.len;
	sz limit = MAX_STRING;
	if (length >= 3 && self.state == OSC && (String)self.string[:3] == "52;") limit = MAX_CLIPBOARD_STRING;
	if (length && self.state == APC && self.string[0] == 'G') limit = MAX_GRAPHICS_STRING;
	if (length >= limit)
	{
		self.too_long = true;
		return false;
	}
	sz larger = math::min(length ? 2 * length : 256, limit);
	self.string = ((char*)mem::realloc(self.string.ptr, larger))[:larger];
	return true;
}

fn void Parser.start_string(&self, ParserState state)
{
	self.state = state;
	self.string_length = 0;
	self.too_long = false;
}

<* A large buffer is not kept for the rare case that it is needed again. One for a piece of an image is. *>
fn void Parser.release_string(&self)
{
	if (self.string.len <= 2 * MAX_STRING) return;
	mem::free(self.string.ptr);
	self.string = {};
	self.string_length = 0;
}

<* Handles a complete string. `bell` tells how it ended, answers end in the same way. *>
fn void Terminal.finish_string(&self, ParserState kind, bool bell)
{
	Parser* parser = &self.parser;
	parser.state = GROUND;
	defer parser.release_string();
	if (parser.too_long) return;
	String text = (String)parser.string[:parser.string_length];
	if (kind == OSC) self.operating_system_command(text, bell ? "\a" : "\x1b\\");
	if (kind == DCS) self.device_control(text);
	if (kind == APC && text.len && text[0] == 'G') self.graphics_command(text[1..]);
}

// ---- OSC ----

fn void Terminal.operating_system_command(&self, String text, String terminator)
{
	String arguments = "";
	if (try separator = text.index_of_char(';'))
	{
		arguments = text[separator + 1..];
		text = text[:separator];
	}
	switch (text)
	{
		case "0":
		case "2":
			self.set_title(arguments);
		case "4":
			self.set_indexed_colors(arguments, terminator);
		case "8":
			self.set_link(arguments);
		case "10":
			self.set_color(10, &self.palette.foreground, arguments, terminator);
		case "11":
			self.set_color(11, &self.palette.background, arguments, terminator);
		case "12":
			self.set_color(12, &self.palette.cursor, arguments, terminator);
		case "52":
			self.set_clipboard(arguments);
		case "104":
			if (!arguments.len)
			{
				self.palette.colors = self.defaults.palette.colors;
			}
			else if (try index = arguments.to_int())
			{
				if (index >= 0 && index < 256) self.palette.colors[index] = self.defaults.palette.colors[index];
			}
			self.touch_all();
		case "110":
			self.palette.foreground = self.defaults.palette.foreground;
			self.touch_all();
		case "111":
			self.palette.background = self.defaults.palette.background;
			self.touch_all();
		case "112":
			self.palette.cursor = self.defaults.palette.cursor;
			self.touch_all();
	}
}

<* Cuts at a character boundary. Control characters never get into an OSC string. *>
fn void Terminal.set_title(&self, String title)
{
	if (title.len >= MAX_TITLE)
	{
		sz end = MAX_TITLE - 1;
		while (end > 0 && title[end] & 0xC0 == 0x80) end--;
		title = title[:end];
	}
	self.title_buffer[:title.len] = title[..];
	self.title_length = title.len;
	self.title_changed = true;
}

fn void Terminal.set_indexed_colors(&self, String arguments, String terminator)
{
	while (try separator = arguments.index_of_char(';'))
	{
		int? index = arguments[:separator].to_int();
		arguments = arguments[separator + 1..];
		String color = arguments;
		if (try next = arguments.index_of_char(';'))
		{
			color = arguments[:next];
			arguments = arguments[next + 1..];
		}
		else
		{
			arguments = "";
		}
		if (catch index) return;
		if (index < 0 || index > 255) return;
		if (color == "?")
		{
			self.reply.appendf("\x1b]4;%d;", index);
			self.report_color(self.palette.colors[index], terminator);
		}
		else if (try rgb = parse_color(color))
		{
			self.palette.colors[index] = rgb;
			self.touch_all();
		}
	}
}

fn void Terminal.set_color(&self, int number, uint* target, String argument, String terminator)
{
	if (argument == "?")
	{
		self.reply.appendf("\x1b]%d;", number);
		self.report_color(*target, terminator);
	}
	else if (try rgb = parse_color(argument))
	{
		*target = rgb;
		self.touch_all();
	}
}

fn void Terminal.report_color(&self, uint rgb, String terminator)
{
	uint red = (rgb >> 16 & 0xFF) * 0x101;
	uint green = (rgb >> 8 & 0xFF) * 0x101;
	uint blue = (rgb & 0xFF) * 0x101;
	self.reply.appendf("rgb:%04x/%04x/%04x%s", red, green, blue, terminator);
}

<*
 `OSC 52 ; targets ; base64`. Writing has to be allowed by the user, because the program may run on
 another machine or print a file somebody else has made. Requests for the contents of the clipboard
 are never answered.
*>
fn void Terminal.set_clipboard(&self, String arguments)
{
	if (!self.allow_clipboard) return;
	sz? separator = arguments.index_of_char(';');
	if (catch separator) return;
	String targets = arguments[:separator];
	String encoded = arguments[separator + 1..];
	while (encoded.len && encoded[encoded.len - 1] == '=') encoded = encoded[:encoded.len - 1];
	if (!encoded.len || encoded.len % 4 == 1 || encoded.len > MAX_CLIPBOARD / 3 * 4) return;
	char[]? decoded = base64::decode(mem, encoded, base64::NO_PAD);
	if (catch decoded) return;
	defer mem::free(decoded.ptr);
	if (!is_clipboard_text(decoded)) return;
	bool primary;
	bool clipboard = !targets.len;
	foreach (c : targets)
	{
		if (c == 'c') clipboard = true;
		if (c == 'p' || c == 's') primary = true;
	}
	if (!clipboard && !primary) return;
	self.clipboard.clear();
	self.clipboard.append_string((String)decoded);
	self.wants_clipboard = clipboard;
	self.wants_primary = primary;
}

<* Valid UTF-8 without NUL. *>
fn bool is_clipboard_text(char[] text) @private
{
	for (sz i = 0; i < text.len;)
	{
		if (!text[i]) return false;
		sz size = text.len - i;
		if (catch conv::utf8_to_char32(&text[i], &size)) return false;
		i += size;
	}
	return true;
}

// ---- DCS ----

fn void Terminal.device_control(&self, String text)
{
	switch
	{
		case text.starts_with("$q"): self.report_setting(text[2..]);
		case text.starts_with("+q"): self.report_capabilities(text[2..]);
	}
}

<* DECRQSS: the current value of what a control sequence sets, named by its last characters. *>
fn void Terminal.report_setting(&self, String setting)
{
	DString* reply = &self.reply;
	switch (setting)
	{
		case "m":
			reply.append_string("\x1bP1$r");
			self.report_graphics();
			reply.append_string("m\x1b\\");
		case "r":
			reply.appendf("\x1bP1$r%d;%dr\x1b\\", self.top + 1, self.bottom + 1);
		case " q":
			reply.appendf("\x1bP1$r%d q\x1b\\", 2 * self.cursor_shape.ordinal + (self.cursor_blink ? 1 : 2));
		default:
			reply.append_string("\x1bP0$r\x1b\\");
	}
}

<* The attributes for new text as parameters of SGR. *>
fn void Terminal.report_graphics(&self)
{
	DString* reply = &self.reply;
	Cell pen = self.cursor.pen;
	reply.append_char('0');
	const char[*] SIMPLE = { 1, 2, 3, 0, 7, 8, 9 };
	foreach (i, number : SIMPLE) if (number && pen.flags >> i & 1) reply.appendf(";%d", number);
	if (pen.flags & UNDERLINE)
	{
		uint style = pen.flags >> UNDERLINE_STYLE_SHIFT & 7;
		reply.append_string(";4");
		if (style) reply.appendf(":%d", style + 1);
	}
	uint[2] colors = { pen.foreground, pen.background };
	foreach (i, color : colors)
	{
		int base = i ? 48 : 38;
		uint value = color & 0xFFFFFF;
		if (color & COLOR_INDEXED) reply.appendf(";%d:5:%d", base, value);
		if (color & COLOR_RGB) reply.appendf(";%d:2::%d:%d:%d", base, value >> 16, value >> 8 & 0xFF, value & 0xFF);
	}
}

const String TERMINFO_NAME = "xterm-baremtty";

<* XTGETTCAP: values of the terminfo entry, by their names in hexadecimal. *>
fn void Terminal.report_capabilities(&self, String names) => @pool()
{
	int count;
	while (names.len && count++ < 16)
	{
		String encoded = names;
		if (try end = names.index_of_char(';'))
		{
			encoded = names[:end];
			names = names[end + 1..];
		}
		else
		{
			names = "";
		}
		if (encoded.len % 2) continue;
		char[]? name = hex::decode(tmem, encoded);
		if (catch name) continue;
		String value;
		switch ((String)name)
		{
			case "TN":     value = TERMINFO_NAME;
			case "Co":
			case "colors": value = "256";
			case "RGB":    value = "8";
			case "Smulx":  value = "\\E[4:%p1%dm";
			case "Ss":     value = "\\E[%p1%d q";
			case "Se":     value = "\\E[2 q";
		}
		if (!value.len)
		{
			self.reply.appendf("\x1bP0+r%s\x1b\\", encoded);
			continue;
		}
		self.reply.appendf("\x1bP1+r%s=%s\x1b\\", encoded, hex::tencode(value));
	}
}
