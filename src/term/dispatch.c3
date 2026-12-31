<* The effects of control characters and sequences. Unknown ones are ignored. *>
module bt::term;
import std::math, std::io;

const String NAME @private = "baremTTY";

<*
 Primary device attributes: a VT220 (62) with colors (22), and with access to the clipboard (52) if
 the user allows it. Programs only use this to find out that there is a terminal at all.
*>
fn void Terminal.report_attributes(&self)
{
	self.reply.append_string(self.allow_clipboard ? "\x1b[?62;22;52c" : "\x1b[?62;22c");
}

<*
 Secondary device attributes: a VT220 (1) and the version, 300 for 0.3.0. Vim uses the modern mouse
 protocol if it is at least 277, the version of xterm that introduced it.
*>
fn void Terminal.report_version(&self)
{
	int number;
	String rest = self.version;
	for (int i = 0; i < 3; i++)
	{
		String part = rest;
		if (try end = rest.index_of_char('.'))
		{
			part = rest[:end];
			rest = rest[end + 1..];
		}
		else
		{
			rest = "";
		}
		sz digits;
		while (digits < part.len && part[digits] >= '0' && part[digits] <= '9') digits++;
		number = number * 100 + (part[:digits].to_int() ?? 0) % 100;
	}
	self.reply.appendf("\x1b[>1;%d;0c", number);
}

fn void Terminal.control(&self, char c)
{
	if (c >= '\b' && c <= '\r') self.last.valid = false;
	switch (c)
	{
		case '\a':
			self.bell = true;
		case '\b':
			self.move_columns(-1);
		case '\t':
			self.tab(1);
		case '\n':
		case '\v':
		case '\f':
			self.newline();
		case '\r':
			self.carriage_return();
		case 0x0E:
			self.cursor.charset = 1;
		case 0x0F:
			self.cursor.charset = 0;
		default:
			break;
	}
}

fn void Terminal.newline(&self) @inline
{
	self.last.valid = false;
	self.linefeed();
	if (self.modes.newline) self.cursor.x = 0;
}

fn void Terminal.carriage_return(&self) @inline
{
	self.last.valid = false;
	self.cursor.x = 0;
	self.cursor.wrap_pending = false;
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
			if (!parser.get(0)) self.report_attributes();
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
			self.report_size(parser.get(0));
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
		self.cursor_blink = parser.get(0) % 2 == 1;
		switch (parser.get(0))
		{
			case 0:    self.reset_cursor();
			case 1..2: self.cursor_shape = BLOCK;
			case 3..4: self.cursor_shape = UNDERLINE;
			case 5..6: self.cursor_shape = BAR;
		}
		return;
	}
	if (parser.intermediate == '$' && c == 'p' && (parser.prefix == '?' || !parser.prefix))
	{
		// DECRQM: 0 is an unknown mode, 1 a set and 2 a reset one.
		int mode = parser.get(0);
		int state = 0;
		bool? enabled = parser.prefix ? self.private_mode(mode) : self.ansi_mode(mode);
		if (try enabled) state = enabled ? 1 : 2;
		self.reply.appendf(parser.prefix ? "\x1b[?%d;%d$y" : "\x1b[%d;%d$y", mode, state);
	}
}

<*
 The size of the text area in pixels (14) or cells (18), or of a cell in pixels (16). Pixels are those
 of the framebuffer, as in the window size of the pseudoterminal: with an output scale of 2 there
 are twice as many as logical ones. Wayland does not tell the position of a window or the size
 of the screen, so nothing else is answered.
*>
fn void Terminal.report_size(&self, int what)
{
	bool known = self.cell_width && self.cell_height;
	switch (what)
	{
		case 14:
			if (known) self.reply.appendf("\x1b[4;%d;%dt", self.rows * self.cell_height, self.columns * self.cell_width);
		case 16:
			if (known) self.reply.appendf("\x1b[6;%d;%dt", self.cell_height, self.cell_width);
		case 18:
			self.reply.appendf("\x1b[8;%d;%dt", self.rows, self.columns);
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
				case 'r':
					self.restore_modes();
				case 's':
					self.save_modes();
				case 'u':
					self.reply.appendf("\x1b[?%du", self.key_settings().flags);
			}
		case '=':
			if (c == 'u') self.key_settings().change(parser.get(0), parser.get(1, 1));
		case '<':
			if (c == 'u') self.key_settings().pop(parser.repeat());
		case '>':
			switch (c)
			{
				case 'c':
					if (!parser.get(0)) self.report_version();
				case 'q':
					if (!parser.get(0)) self.reply.appendf("\x1bP>|%s(%s)\x1b\\", NAME, self.version);
				case 'u':
					self.key_settings().push(parser.get(0));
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
		case 12:   return modes.blink_cursor;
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

fn bool? Terminal.ansi_mode(&self, int mode)
{
	switch (mode)
	{
		case 4:  return self.modes.insert;
		case 20: return self.modes.newline;
		default: return UNKNOWN_MODE~;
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
		case 12:
			modes.blink_cursor = on;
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
				self.remove_alternate_images();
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

<* What XTSAVE and XTRESTORE apply to. Neither the screens, whose text would change with them, nor synchronized output, which has to end soon. *>
const int[*] KEPT_MODES @private = { 1, 5, 6, 7, 12, 25, 1000, 1002, 1003, 1004, 1006, 1007, 2004, 2027 };

<* Whether the sequence is about this mode. Without any number it is about all of them, as in kitty, whose tools rely on this. *>
fn bool Parser.means_mode(&self, int mode)
{
	if (!self.present) return true;
	for (int i = 0; i < self.count; i++) if (self.get(i) == mode) return true;
	return false;
}

<* XTSAVE *>
fn void Terminal.save_modes(&self)
{
	foreach (i, mode : KEPT_MODES)
	{
		if (!self.parser.means_mode(mode)) continue;
		uint bit = 1u << i;
		self.kept_modes.known |= bit;
		if (self.private_mode(mode) ?? false)
		{
			self.kept_modes.on |= bit;
		}
		else
		{
			self.kept_modes.on &= ~bit;
		}
	}
}

<* XTRESTORE. Modes that were never saved stay as they are. *>
fn void Terminal.restore_modes(&self)
{
	foreach (i, mode : KEPT_MODES)
	{
		uint bit = 1u << i;
		if (!(self.kept_modes.known & bit) || !self.parser.means_mode(mode)) continue;
		bool on = self.kept_modes.on & bit != 0;
		// Setting one again would move the cursor (6) or draw everything (5).
		if ((self.private_mode(mode) ?? false) != on) self.set_private_mode(mode, on);
	}
}

<* DECSTR *>
fn void Terminal.soft_reset(&self)
{
	self.modes.application_cursor = false;
	self.modes.application_keypad = false;
	self.modes.no_autowrap = false;
	self.modes.hide_cursor = false;
	self.modes.blink_cursor = false;
	self.modes.insert = false;
	self.reset_cursor();
	self.top = 0;
	self.bottom = self.rows - 1;
	self.cursor.pen = {};
	*self.key_settings() = {};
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
			self.remove_visible_images();
			self.expect_room();
		case 3:
			self.grid.clear_history();
			self.remove_history_images();
			self.expect_room();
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
			case 0:        *pen = { .flags = pen.flags & LINK_MASK };
			case 1:        pen.flags |= BOLD;
			case 2:        pen.flags |= DIM;
			case 3:        pen.flags |= ITALIC;
			case 4:
				pen.flags = (pen.flags & ~UNDERLINE_STYLE) | UNDERLINE;
				if (last == i) break;
				// 4:0 none, 4:1 single, 4:2 double, 4:3 curly, 4:4 dotted, 4:5 dashed
				int style = parser.get(i + 1);
				if (!style) pen.flags &= ~UNDERLINE;
				if (style > 1 && style <= 5) pen.flags |= (uint)(style - 1) << UNDERLINE_STYLE_SHIFT;
			case 7:        pen.flags |= REVERSE;
			case 8:        pen.flags |= HIDDEN;
			case 9:        pen.flags |= STRIKE;
			case 21:       pen.flags = (pen.flags & ~UNDERLINE_STYLE) | UNDERLINE | UNDERLINE_DOUBLE;
			case 22:       pen.flags &= ~(BOLD | DIM);
			case 23:       pen.flags &= ~ITALIC;
			case 24:       pen.flags &= ~(UNDERLINE | UNDERLINE_STYLE);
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
