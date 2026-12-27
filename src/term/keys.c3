<* Translates keys, mouse events and pasted text to what programs expect from an xterm. *>
module bt::term;
import std::core::string::conv;
import bt::input;

<* Appends the bytes for a key event to `out`, or nothing if the program has not asked for it. *>
fn void Terminal.encode_key(&self, KeyEvent* event, DString* out)
{
	char flags = self.key_settings().flags;
	if (flags)
	{
		self.encode_modern_key(event, flags, out);
		return;
	}
	if (event.pressed) self.encode_legacy_key(event, out);
}

<* Text that belongs to no single key. Control characters are left out. *>
fn void Terminal.encode_text(&self, String text, DString* out)
{
	char flags = self.key_settings().flags;
	bool as_numbers = flags & KEYS_ALL && flags & KEYS_TEXT;
	DString clean;
	clean.init(mem);
	defer clean.free();
	while (text.len)
	{
		sz size = text.len;
		Char32? c = conv::utf8_to_char32(text.ptr, &size);
		if (catch c) break;
		if (c >= ' ' && (c < 0x7F || c >= 0xA0)) clean.append_string(text[:size]);
		text = text[size..];
	}
	if (!clean.len()) return;
	if (!as_numbers)
	{
		out.append_string(clean.str_view());
		return;
	}
	out.append_string("\x1b[0;");
	append_code_points(clean.str_view(), out);
	out.append_char('u');
}

fn void Terminal.encode_legacy_key(&self, KeyEvent* event, DString* out)
{
	Modifiers held = event.modifiers;
	int modifiers = 1 + (held.shift ? 1 : 0) + (held.alt ? 2 : 0) + (held.ctrl ? 4 : 0);
	bool application = self.modes.application_cursor;
	switch (event.keysym)
	{
		case input::KEY_UP:
		case input::KEY_KP_UP:
			cursor_key(out, 'A', modifiers, application);
		case input::KEY_DOWN:
		case input::KEY_KP_DOWN:
			cursor_key(out, 'B', modifiers, application);
		case input::KEY_RIGHT:
		case input::KEY_KP_RIGHT:
			cursor_key(out, 'C', modifiers, application);
		case input::KEY_LEFT:
		case input::KEY_KP_LEFT:
			cursor_key(out, 'D', modifiers, application);
		case input::KEY_HOME:
		case input::KEY_KP_HOME:
			cursor_key(out, 'H', modifiers, application);
		case input::KEY_KP_BEGIN:
			cursor_key(out, 'E', modifiers, application);
		case input::KEY_END:
		case input::KEY_KP_END:
			cursor_key(out, 'F', modifiers, application);
		case input::KEY_INSERT:
		case input::KEY_KP_INSERT:
			tilde_key(out, 2, modifiers);
		case input::KEY_DELETE:
		case input::KEY_KP_DELETE:
			tilde_key(out, 3, modifiers);
		case input::KEY_PAGE_UP:
		case input::KEY_KP_PAGE_UP:
			tilde_key(out, 5, modifiers);
		case input::KEY_PAGE_DOWN:
		case input::KEY_KP_PAGE_DOWN:
			tilde_key(out, 6, modifiers);
		case input::KEY_F1..input::KEY_F4:
			// Like cursor keys that always use the application form.
			cursor_key(out, 'P' + (char)(event.keysym - input::KEY_F1), modifiers, true);
		case input::KEY_F5..input::KEY_F12:
			tilde_key(out, (int)F5_NUMBERS[event.keysym - input::KEY_F5], modifiers);
		case input::KEY_BACKSPACE:
			if (held.alt) out.append_char('\x1b');
			out.append_char(held.ctrl ? '\b' : '\x7f');
		case input::KEY_TAB:
		case input::KEY_BACK_TAB:
			if (event.keysym == input::KEY_BACK_TAB || held.shift)
			{
				out.append_string("\x1b[Z");
				return;
			}
			if (held.alt) out.append_char('\x1b');
			out.append_char('\t');
		case input::KEY_RETURN:
		case input::KEY_KP_ENTER:
			if (held.alt) out.append_char('\x1b');
			out.append_char('\r');
			if (self.modes.newline) out.append_char('\n');
		default:
			String text = event.text();
			// xkbcommon has no text for the character NUL.
			if (!text.len && held.ctrl && (event.keysym == ' ' || event.keysym == '@' || event.keysym == '2')) text = "\0";
			if (!text.len || held.logo) return;
			if (held.alt) out.append_char('\x1b');
			out.append_string(text);
	}
}

fn void cursor_key(DString* out, char final, int modifiers, bool application) @private
{
	if (modifiers > 1)
	{
		out.appendf("\x1b[1;%d%c", modifiers, final);
		return;
	}
	out.append_string(application ? "\x1bO" : "\x1b[");
	out.append_char(final);
}

fn void tilde_key(DString* out, int number, int modifiers) @private
{
	if (modifiers > 1)
	{
		out.appendf("\x1b[%d;%d~", number, modifiers);
		return;
	}
	out.appendf("\x1b[%d~", number);
}

// ---- Mouse ----

const int MOUSE_LEFT = 0;
const int MOUSE_MIDDLE = 1;
const int MOUSE_RIGHT = 2;
const int MOUSE_NONE = 3;
const int MOUSE_WHEEL_UP = 64;
const int MOUSE_WHEEL_DOWN = 65;

enum MouseAction
{
	PRESS,
	RELEASE,
	MOVE,
}

<* Appends a report if the program asked for this kind of event. Cells are counted from 0. *>
fn void Terminal.encode_mouse(&self, MouseAction action, int button, int x, int y, Modifiers held, DString* out)
{
	MouseMode mode = self.modes.mouse;
	if (mode == OFF) return;
	if (action == MOVE && (mode == BUTTONS || (mode == DRAG && button == MOUSE_NONE))) return;
	int code = button + (held.shift ? 4 : 0) + (held.alt ? 8 : 0) + (held.ctrl ? 16 : 0);
	if (action == MOVE) code += 32;
	if (self.modes.sgr_mouse)
	{
		out.appendf("\x1b[<%d;%d;%d%c", code, x + 1, y + 1, action == RELEASE ? 'm' : 'M');
		return;
	}
	// The old format has a single byte per number and does not tell which button was released.
	if (x > 222 || y > 222) return;
	if (action == RELEASE) code |= 3;
	out.append_string("\x1b[M");
	out.append_char((char)(32 + code));
	out.append_char((char)(33 + x));
	out.append_char((char)(33 + y));
}

// ---- Paste ----

<*
 Appends pasted text. Control characters are removed, above all ESC: otherwise the text could
 leave the bracketed paste mode and run commands.
*>
fn void Terminal.encode_paste(&self, String text, DString* out)
{
	if (self.modes.bracketed_paste) out.append_string("\x1b[200~");
	for (sz i = 0; i < text.len; i++)
	{
		char c = text[i];
		switch
		{
			case c == '\r' && i + 1 < text.len && text[i + 1] == '\n':
				continue;
			case c == '\n':
				out.append_char('\r');
			case (c < 0x20 && c != '\t' && c != '\r') || c == 0x7F:
				continue;
			case c == 0xC2 && i + 1 < text.len && text[i + 1] >= 0x80 && text[i + 1] < 0xA0:
				i++; // U+0080 to U+009F, the C1 control characters
			default:
				out.append_char(c);
		}
	}
	if (self.modes.bracketed_paste) out.append_string("\x1b[201~");
}
