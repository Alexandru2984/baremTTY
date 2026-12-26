<* The effects of control characters and sequences. Unknown ones are ignored. *>
module bt::term;
import std::math, std::io;

const String NAME @private = "baremTTY";

fn void Terminal.control(&self, char c)
{
	if (c >= '\b' && c <= '\r') self.last.valid = false;
	switch (c)
	{
		case '\b':
			self.move_columns(-1);
		case '\t':
			self.tab(1);
		case '\n':
		case '\v':
		case '\f':
			self.linefeed();
			if (self.modes.newline) self.cursor.x = 0;
		case '\r':
			self.cursor.x = 0;
			self.cursor.wrap_pending = false;
		case 0x0E:
			self.cursor.charset = 1;
		case 0x0F:
			self.cursor.charset = 0;
		default:
			break; // BEL among others
	}
}

fn void Terminal.escape_dispatch(&self, char c)
{
	self.last.valid = false;
	switch (self.parser.intermediate)
	{
		case 0:
			break;
		case '(':
		case ')':
			self.cursor.graphics[self.parser.intermediate - '('] = c == '0';
			return;
		case '#':
			if (c == '8') self.alignment_test();
			return;
		default:
			return;
	}
	switch (c)
	{
		case '7':
			self.save_cursor();
		case '8':
			self.restore_cursor();
		case 'D':
			self.linefeed();
		case 'E':
			self.cursor.x = 0;
			self.linefeed();
		case 'H':
			self.tabs[self.cursor.x] = true;
		case 'M':
			self.reverse_linefeed();
		case 'c':
			self.reset();
		case '=':
			self.modes.application_keypad = true;
		case '>':
			self.modes.application_keypad = false;
		default:
			break;
	}
}

<* DECALN fills the screen with E. *>
fn void Terminal.alignment_test(&self)
{
	self.top = 0;
	self.bottom = self.rows - 1;
	self.move_to(0, 0);
	for (int y = 0; y < self.rows; y++)
	{
		self.grid.line(y).fill(0, self.columns, { .codepoint = 'E' });
		self.touch(y);
	}
}

fn void Terminal.csi_dispatch(&self, char c)
{
	Parser* parser = &self.parser;
	// Only a change of colors may come between a letter and its accents.
	if ((c != 'm' && c != 'b') || parser.intermediate || parser.prefix) self.last.valid = false;
	if (parser.intermediate)
	{
		self.csi_intermediate(c);
		return;
	}
	if (parser.prefix)
	{
		self.csi_private(c);
		return;
	}
	int count = parser.repeat();
	switch (c)
	{
		case '@':
			self.insert_cells(count);
		case 'A':
			self.move_rows(-count);
		case 'B':
		case 'e':
			self.move_rows(count);
		case 'C':
		case 'a':
			self.move_columns(count);
		case 'D':
			self.move_columns(-count);
		case 'E':
			self.move_rows(count);
			self.cursor.x = 0;
		case 'F':
			self.move_rows(-count);
			self.cursor.x = 0;
		case 'G':
		case '`':
			self.cursor.x = math::min(count, self.columns) - 1;
			self.cursor.wrap_pending = false;
		case 'H':
		case 'f':
			self.move_to(parser.repeat(1) - 1, count - 1);
		case 'I':
			self.tab(count);
		case 'J':
			self.erase_display(parser.get(0));
		case 'K':
			self.erase_line(parser.get(0));
		case 'L':
			self.insert_rows(count);
		case 'M':
			self.insert_rows(-count);
		case 'P':
			self.delete_cells(count);
		case 'S':
			self.scroll(count);
		case 'T':
			self.scroll(-count);
		case 'X':
			self.erase_cells(self.cursor.y, self.cursor.x, math::min(self.cursor.x + count, self.columns));
			self.cursor.wrap_pending = false;
		case 'Z':
			self.tab(-count);
		case 'b':
			self.repeat_last(count);
		case 'c':
			if (!parser.get(0)) self.reply.append_string("\x1b[?62;22c");
		case 'd':
			int x = self.cursor.x;
			self.move_to(x, count - 1);
		case 'g':
			switch (parser.get(0))
			{
				case 0: self.tabs[self.cursor.x] = false;
				case 3: foreach (&tab : self.tabs) *tab = false;
			}
		case 'h':
		case 'l':
			for (int i = 0; i < parser.count; i++)
			{
				switch (parser.get(i))
				{
					case 4:  self.modes.insert = c == 'h';
					case 20: self.modes.newline = c == 'h';
				}
			}
		case 'm':
			self.select_graphics();
		case 'n':
			switch (parser.get(0))
			{
				case 5:
					self.reply.append_string("\x1b[0n");
				case 6:
					int y = self.cursor.y - (self.cursor.origin ? self.top : 0);
					self.reply.appendf("\x1b[%d;%dR", y + 1, self.cursor.x + 1);
			}
		case 'r':
			int top = count - 1;
			int bottom = math::min(math::max(parser.get(1, self.rows), 0) ?: self.rows, self.rows) - 1;
			if (top >= bottom) return;
			self.top = top;
			self.bottom = bottom;
			self.move_to(0, 0);
		case 's':
			self.save_cursor();
		case 't':
			if (parser.get(0) == 18) self.reply.appendf("\x1b[8;%d;%dt", self.rows, self.columns);
		case 'u':
			self.restore_cursor();
		default:
			break;
	}
}

fn void Terminal.csi_intermediate(&self, char c)
{
	Parser* parser = &self.parser;
	if (parser.intermediate == '!' && c == 'p')
	{
		self.soft_reset();
		return;
	}
	if (parser.intermediate == ' ' && c == 'q')
	{
		// Odd numbers blink, which is not supported.
		switch (parser.get(0))
		{
			case 0..2: self.cursor_shape = BLOCK;
			case 3..4: self.cursor_shape = UNDERLINE;
			case 5..6: self.cursor_shape = BAR;
		}
		return;
	}
	if (parser.intermediate == '$' && c == 'p' && parser.prefix == '?')
	{
		int mode = parser.get(0);
		int state = 0;
		if (try enabled = self.private_mode(mode)) state = enabled ? 1 : 2;
		self.reply.appendf("\x1b[?%d;%d$y", mode, state);
	}
}

fn void Terminal.csi_private(&self, char c)
{
	Parser* parser = &self.parser;
	switch (parser.prefix)
	{
		case '?':
			switch (c)
			{
				case 'h':
				case 'l':
					for (int i = 0; i < parser.count; i++) self.set_private_mode(parser.get(i), c == 'h');
				case 'J':
					self.erase_display(parser.get(0));
				case 'K':
					self.erase_line(parser.get(0));
				case 'n':
					if (parser.get(0) == 6) self.reply.appendf("\x1b[?%d;%dR", self.cursor.y + 1, self.cursor.x + 1);
			}
		case '>':
			switch (c)
			{
				case 'c':
					// The version of xterm that programs expect for all mouse modes above.
					if (!parser.get(0)) self.reply.append_string("\x1b[>41;354;0c");
				case 'q':
					if (!parser.get(0)) self.reply.appendf("\x1bP>|%s\x1b\\", NAME);
			}
	}
}

// ---- Modes ----

excuse UNKNOWN_MODE;

<* Current state of a DEC private mode, for DECRQM. *>
fn bool? Terminal.private_mode(&self, int mode)
{
	Modes* modes = &self.modes;
	switch (mode)
	{
		case 1:    return modes.application_cursor;
		case 5:    return modes.reverse_screen;
		case 6:    return self.cursor.origin;
		case 7:    return !modes.no_autowrap;
		case 25:   return !modes.hide_cursor;
		case 47:
		case 1047:
		case 1049: return self.in_alternate();
		case 1000: return modes.mouse == BUTTONS;
		case 1002: return modes.mouse == DRAG;
		case 1003: return modes.mouse == MOTION;
		case 1004: return modes.focus_events;
		case 1006: return modes.sgr_mouse;
		case 1007: return !modes.no_alternate_scroll;
		case 2004: return modes.bracketed_paste;
		case 2026: return modes.synchronized;
		case 2027: return !modes.no_clusters;
		default:   return UNKNOWN_MODE~;
	}
}

fn void Terminal.set_private_mode(&self, int mode, bool on)
{
	Modes* modes = &self.modes;
	switch (mode)
	{
		case 1:
			modes.application_cursor = on;
		case 5:
			if (modes.reverse_screen == on) return;
			modes.reverse_screen = on;
			self.touch_all();
		case 6:
			self.cursor.origin = on;
			self.move_to(0, 0);
		case 7:
			modes.no_autowrap = !on;
			if (!on) self.cursor.wrap_pending = false;
		case 25:
			modes.hide_cursor = !on;
		case 47:
			self.set_alternate(on);
		case 1047:
			if (!on && self.in_alternate()) self.erase_rows(0, self.rows - 1);
			self.set_alternate(on);
		case 1048:
			if (on)
			{
				self.save_cursor();
			}
			else
			{
				self.restore_cursor();
			}
		case 1049:
			if (on == self.in_alternate()) return;
			if (on)
			{
				self.save_cursor();
				self.set_alternate(true);
				self.erase_rows(0, self.rows - 1);
				return;
			}
			self.set_alternate(false);
			self.restore_cursor();
		case 1000:
			modes.mouse = on ? MouseMode.BUTTONS : MouseMode.OFF;
		case 1002:
			modes.mouse = on ? MouseMode.DRAG : MouseMode.OFF;
		case 1003:
			modes.mouse = on ? MouseMode.MOTION : MouseMode.OFF;
		case 1004:
			modes.focus_events = on;
		case 1006:
			modes.sgr_mouse = on;
		case 1007:
			modes.no_alternate_scroll = !on;
		case 2004:
			modes.bracketed_paste = on;
		case 2026:
			modes.synchronized = on;
		case 2027:
			modes.no_clusters = !on;
	}
}

<* DECSTR *>
fn void Terminal.soft_reset(&self)
{
	self.modes.application_cursor = false;
	self.modes.application_keypad = false;
	self.modes.no_autowrap = false;
	self.modes.hide_cursor = false;
	self.modes.insert = false;
	self.cursor_shape = BLOCK;
	self.top = 0;
	self.bottom = self.rows - 1;
	self.cursor.pen = {};
	self.cursor.origin = false;
	self.cursor.graphics = {};
	self.cursor.charset = 0;
	self.saved[self.screen_index()] = {};
}

// ---- Erasing ----

fn void Terminal.erase_display(&self, int what)
{
	int x = self.cursor.x;
	int y = self.cursor.y;
	switch (what)
	{
		case 0:
			self.erase_cells(y, x, self.columns);
			self.erase_rows(y + 1, self.rows - 1);
		case 1:
			self.erase_rows(0, y - 1);
			self.erase_cells(y, 0, x + 1);
		case 2:
			self.erase_rows(0, self.rows - 1);
		case 3:
			self.grid.clear_history();
			self.view = 0;
			self.selection = {};
			self.touch_all();
			return;
		default:
			return;
	}
	self.cursor.wrap_pending = false;
}

fn void Terminal.erase_line(&self, int what)
{
	int x = self.cursor.x;
	switch (what)
	{
		case 0: self.erase_cells(self.cursor.y, x, self.columns);
		case 1: self.erase_cells(self.cursor.y, 0, x + 1);
		case 2: self.erase_cells(self.cursor.y, 0, self.columns);
		default: return;
	}
	self.cursor.wrap_pending = false;
}

<* IL, or DL if `count` is negative. Only works inside of the scrolling region. *>
fn void Terminal.insert_rows(&self, int count)
{
	int y = self.cursor.y;
	if (y < self.top || y > self.bottom) return;
	self.grid.rotate(y, self.bottom, -count, self.blank());
	for (int i = y; i <= self.bottom; i++) self.touch(i);
	self.cursor.x = 0;
	self.cursor.wrap_pending = false;
}

// ---- SGR ----

fn void Terminal.select_graphics(&self)
{
	Parser* parser = &self.parser;
	Cell* pen = &self.cursor.pen;
	for (int i = 0; i < parser.count; i++)
	{
		int value = parser.get(i);
		// Parameters after a colon belong to this one.
		int last = i;
		while (last + 1 < parser.count && parser.joined >> (last + 1) & 1) last++;
		switch (value)
		{
			case 0:        *pen = {};
			case 1:        pen.flags |= BOLD;
			case 2:        pen.flags |= DIM;
			case 3:        pen.flags |= ITALIC;
			case 4:
				pen.flags |= UNDERLINE;
				if (last > i && !parser.get(i + 1)) pen.flags &= ~UNDERLINE;
			case 7:        pen.flags |= REVERSE;
			case 8:        pen.flags |= HIDDEN;
			case 9:        pen.flags |= STRIKE;
			case 21:       pen.flags |= UNDERLINE;
			case 22:       pen.flags &= ~(BOLD | DIM);
			case 23:       pen.flags &= ~ITALIC;
			case 24:       pen.flags &= ~UNDERLINE;
			case 27:       pen.flags &= ~REVERSE;
			case 28:       pen.flags &= ~HIDDEN;
			case 29:       pen.flags &= ~STRIKE;
			case 30..37:   pen.foreground = COLOR_INDEXED | (uint)(value - 30);
			case 39:       pen.foreground = COLOR_DEFAULT;
			case 40..47:   pen.background = COLOR_INDEXED | (uint)(value - 40);
			case 49:       pen.background = COLOR_DEFAULT;
			case 90..97:   pen.foreground = COLOR_INDEXED | (uint)(value - 90 + 8);
			case 100..107: pen.background = COLOR_INDEXED | (uint)(value - 100 + 8);
			case 38:
			case 48:
			case 58:
				uint color;
				int used = self.extended_color(i, last, &color);
				if (!used) return;
				if (value == 38) pen.foreground = color;
				if (value == 48) pen.background = color;
				last = i + used;
		}
		i = last;
	}
}

<*
 Reads the color after 38, 48 or 58 at `index`: `5;N`, `2;R;G;B`, `5:N`, `2:R:G:B` or
 `2:space:R:G:B`. Returns the number of parameters that belong to it, or 0 if it is invalid.
*>
fn int Terminal.extended_color(&self, int index, int last, uint* color)
{
	Parser* parser = &self.parser;
	int first = index + 2;
	switch (parser.get(index + 1))
	{
		case 5:
			if (first >= parser.count) return 0;
			*color = COLOR_INDEXED | ((uint)parser.get(first) & 0xFF);
			return last > index ? last - index : 2;
		case 2:
			// With colons, a color space may come first.
			if (last - index >= 5) first++;
			if (first + 2 >= parser.count) return 0;
			uint red = (uint)parser.get(first) & 0xFF;
			uint green = (uint)parser.get(first + 1) & 0xFF;
			uint blue = (uint)parser.get(first + 2) & 0xFF;
			*color = COLOR_RGB | red << 16 | green << 8 | blue;
			return last > index ? last - index : 4;
		default:
			return last - index;
	}
}

// ---- OSC ----

fn void Terminal.finish_osc(&self, bool bell)
{
	Parser* parser = &self.parser;
	parser.state = GROUND;
	if (parser.string_length > MAX_STRING) return;
	String text = (String)parser.string[:parser.string_length];
	String terminator = bell ? "\a" : "\x1b\\";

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
		case "10":
			self.set_color(10, &self.palette.foreground, arguments, terminator);
		case "11":
			self.set_color(11, &self.palette.background, arguments, terminator);
		case "12":
			self.set_color(12, &self.palette.cursor, arguments, terminator);
		case "104":
			if (!arguments.len)
			{
				for (int i = 0; i < 256; i++) self.palette.colors[i] = initial_color(i);
			}
			else if (try index = arguments.to_int())
			{
				if (index >= 0 && index < 256) self.palette.colors[index] = initial_color(index);
			}
			self.touch_all();
		case "110":
			self.palette.foreground = DEFAULT_FOREGROUND;
			self.touch_all();
		case "111":
			self.palette.background = DEFAULT_BACKGROUND;
			self.touch_all();
		case "112":
			self.palette.cursor = DEFAULT_CURSOR;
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
