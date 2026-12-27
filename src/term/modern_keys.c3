<*
 The keyboard protocol of kitty (https://sw.kovidgoyal.net/kitty/keyboard-protocol/): programs that
 ask for it can tell apart keys that look the same to all others, and see releases and repetitions.
 Without such a request keys.c3 is in charge.
*>
module bt::term;
import std::math;
import bt::input;

<* Esc and combinations with Ctrl or Alt become escape codes. *>
const char KEYS_DISAMBIGUATE = 1;
<* Also report repetitions and releases. *>
const char KEYS_EVENTS       = 2;
<* Add the shifted key and the one at the same place on a US keyboard. *>
const char KEYS_ALTERNATES   = 4;
<* Keys that produce text become escape codes too, and modifiers are reported. *>
const char KEYS_ALL          = 8;
<* Add the text to these escape codes. *>
const char KEYS_TEXT         = 16;
const char KEYS_KNOWN @private = 31;

<* Programs nest their settings. Beyond this the oldest ones are forgotten. *>
const int MAX_KEY_SETTINGS = 16;

<* What the programs on one screen have asked for. *>
struct KeySettings
{
	char flags;
	char[MAX_KEY_SETTINGS] saved;
	int count;
}

fn void KeySettings.push(&self, int flags)
{
	if (self.count == MAX_KEY_SETTINGS)
	{
		for (int i = 1; i < MAX_KEY_SETTINGS; i++) self.saved[i - 1] = self.saved[i];
		self.count--;
	}
	self.saved[self.count++] = self.flags;
	self.flags = (char)flags & KEYS_KNOWN;
}

fn void KeySettings.pop(&self, int number)
{
	for (int i = 0; i < math::min(number, MAX_KEY_SETTINGS + 1); i++)
	{
		self.flags = self.count ? self.saved[--self.count] : (char)0;
	}
}

<* @param mode : "1 replaces all flags, 2 adds and 3 removes some" *>
fn void KeySettings.change(&self, int flags, int mode)
{
	char known = (char)flags & KEYS_KNOWN;
	switch (mode)
	{
		case 1: self.flags = known;
		case 2: self.flags |= known;
		case 3: self.flags &= ~known;
	}
}

fn KeySettings* Terminal.key_settings(&self) => &self.keys[self.screen_index()];

<* Number and final character of an escape code. *>
struct KeyCode @private
{
	uint number;
	char final;
}

fn KeyCode functional_key(uint keysym) @private
{
	switch (keysym)
	{
		case input::KEY_ESCAPE:       return { 27, 'u' };
		case input::KEY_RETURN:       return { 13, 'u' };
		case input::KEY_TAB:
		case input::KEY_BACK_TAB:     return { 9, 'u' };
		case input::KEY_BACKSPACE:    return { 127, 'u' };
		case input::KEY_INSERT:       return { 2, '~' };
		case input::KEY_DELETE:       return { 3, '~' };
		case input::KEY_PAGE_UP:      return { 5, '~' };
		case input::KEY_PAGE_DOWN:    return { 6, '~' };
		case input::KEY_UP:           return { 1, 'A' };
		case input::KEY_DOWN:         return { 1, 'B' };
		case input::KEY_RIGHT:        return { 1, 'C' };
		case input::KEY_LEFT:         return { 1, 'D' };
		case input::KEY_KP_BEGIN:     return { 1, 'E' };
		case input::KEY_END:          return { 1, 'F' };
		case input::KEY_HOME:         return { 1, 'H' };
		case input::KEY_F1:           return { 1, 'P' };
		case input::KEY_F1 + 1:       return { 1, 'Q' };
		// Not R, which would look like a report of the cursor position.
		case input::KEY_F1 + 2:       return { 13, '~' };
		case input::KEY_F4:           return { 1, 'S' };
		case input::KEY_F5..input::KEY_F12:
			return { F5_NUMBERS[keysym - input::KEY_F5], '~' };
		case input::KEY_F12 + 1..input::KEY_F35:
			return { 57376 + keysym - input::KEY_F12 - 1, 'u' };
		case input::KEY_KP_0..input::KEY_KP_0 + 9:
			return { 57399 + keysym - input::KEY_KP_0, 'u' };
	}
	foreach (&entry : NAMED_KEYS) if (entry.keysym == keysym) return { entry.number, 'u' };
	return {};
}

const uint[8] F5_NUMBERS @private = { 15, 17, 18, 19, 20, 21, 23, 24 };

struct NamedKey @private
{
	uint keysym;
	uint number;
}

<* Keysyms from X11/keysymdef.h and XF86keysym.h with the numbers of the protocol. *>
const NamedKey[*] NAMED_KEYS @private = {
	{ input::KEY_CAPS_LOCK, 57358 }, { 0xff14, 57359 }, { input::KEY_NUM_LOCK, 57360 }, // Scroll_Lock is between them
	{ 0xff61, 57361 }, { 0xff13, 57362 }, { 0xff67, 57363 }, // Print, Pause, Menu
	{ 0xffae, 57409 }, { 0xffaf, 57410 }, { 0xffaa, 57411 }, // keypad: decimal, divide, multiply
	{ input::KEY_KP_SUBTRACT, 57412 }, { input::KEY_KP_ADD, 57413 }, { input::KEY_KP_ENTER, 57414 },
	{ 0xffbd, 57415 }, { 0xffac, 57416 }, // keypad: equal, separator
	{ input::KEY_KP_LEFT, 57417 }, { input::KEY_KP_RIGHT, 57418 }, { input::KEY_KP_UP, 57419 }, { input::KEY_KP_DOWN, 57420 },
	{ input::KEY_KP_PAGE_UP, 57421 }, { input::KEY_KP_PAGE_DOWN, 57422 }, { input::KEY_KP_HOME, 57423 },
	{ input::KEY_KP_END, 57424 }, { input::KEY_KP_INSERT, 57425 }, { input::KEY_KP_DELETE, 57426 },
	{ 0x1008ff14, 57428 }, { 0x1008ff31, 57429 }, { 0x1008ff15, 57432 }, // play, pause, stop
	{ 0x1008ff17, 57435 }, { 0x1008ff16, 57436 }, { 0x1008ff1c, 57437 }, // next, previous, record
	{ 0x1008ff11, 57438 }, { 0x1008ff13, 57439 }, { 0x1008ff12, 57440 }, // lower, raise, mute
	{ input::KEY_SHIFT_LEFT, 57441 }, { input::KEY_CTRL_LEFT, 57442 }, { input::KEY_ALT_LEFT, 57443 },
	{ input::KEY_LOGO_LEFT, 57444 }, { 0xffed, 57445 }, { 0xffe7, 57446 }, // Hyper_L, Meta_L
	{ input::KEY_SHIFT_RIGHT, 57447 }, { input::KEY_CTRL_RIGHT, 57448 }, { input::KEY_ALT_RIGHT, 57449 },
	{ input::KEY_LOGO_RIGHT, 57450 }, { 0xffee, 57451 }, { 0xffe8, 57452 }, // Hyper_R, Meta_R
	{ 0xfe03, 57453 }, { 0xfe11, 57454 }, // ISO_Level3_Shift, ISO_Level5_Shift
};

<* The key of the main block that a key of the keypad stands for. *>
fn uint without_keypad(uint keysym) @private
{
	switch (keysym)
	{
		case input::KEY_KP_ENTER:     return input::KEY_RETURN;
		case input::KEY_KP_HOME:      return input::KEY_HOME;
		case input::KEY_KP_LEFT:      return input::KEY_LEFT;
		case input::KEY_KP_UP:        return input::KEY_UP;
		case input::KEY_KP_RIGHT:     return input::KEY_RIGHT;
		case input::KEY_KP_DOWN:      return input::KEY_DOWN;
		case input::KEY_KP_PAGE_UP:   return input::KEY_PAGE_UP;
		case input::KEY_KP_PAGE_DOWN: return input::KEY_PAGE_DOWN;
		case input::KEY_KP_END:       return input::KEY_END;
		case input::KEY_KP_INSERT:    return input::KEY_INSERT;
		case input::KEY_KP_DELETE:    return input::KEY_DELETE;
		case 0xffaa..0xffb9:          return keysym - 0xff80; // the ASCII character, from * to 9
		default:                      return keysym;
	}
}

fn void Terminal.encode_modern_key(&self, KeyEvent* event, char flags, DString* out)
{
	bool all = flags & KEYS_ALL != 0;
	bool disambiguate = all || flags & KEYS_DISAMBIGUATE;
	if (!event.pressed && !(flags & KEYS_EVENTS)) return;
	if (event.is_modifier() && !all) return;

	Modifiers held = event.modifiers;
	bool combined = held.ctrl || held.alt || held.logo;
	uint keysym = disambiguate ? event.keysym : without_keypad(event.keysym);
	String text = event.text();
	if (text.len && (text[0] < ' ' || text[0] == 0x7F)) text = "";
	if (!all)
	{
		if (keysym == input::KEY_RETURN || keysym == input::KEY_TAB || keysym == input::KEY_BACKSPACE)
		{
			// After a program crashed it must still be possible to type `reset`.
			if (!event.pressed) return;
			if (!combined && !held.shift)
			{
				self.encode_legacy_key(event, out);
				return;
			}
		}
		if (event.pressed && ((text.len && !combined) || (!disambiguate && self.is_legacy(event, keysym))))
		{
			self.encode_legacy_key(event, out);
			return;
		}
	}

	KeyCode code = functional_key(keysym);
	// Some layouts give keys another meaning together with Ctrl and Alt, like switching the console.
	bool is_character = (event.unshifted && event.plain_keysym < 0xff00) || keysym < 0x7F;
	if (!code.number && !is_character) code = functional_key(event.plain_keysym);
	bool functional = code.number != 0;
	if (!functional) code = { event.unshifted ?: (keysym < 0x7F ? keysym : 0), 'u' };
	bool with_text = all && flags & KEYS_TEXT && event.pressed && text.len && !combined;
	if (!code.number && !with_text) return;

	int modifiers = (held.shift ? 1 : 0) + (held.alt ? 2 : 0) + (held.ctrl ? 4 : 0) + (held.logo ? 8 : 0);
	// Without KEYS_ALL, programs should not have to care about locks when they read text.
	if (all || functional) modifiers += (held.caps_lock ? 64 : 0) + (held.num_lock ? 128 : 0);
	int action = !event.pressed ? 3 : event.repeated ? 2 : 1;
	if (!(flags & KEYS_EVENTS)) action = 1;

	out.append_string("\x1b[");
	bool more = modifiers || action > 1;
	if (code.number != 1 || more || with_text) out.appendf("%d", code.number);
	if (flags & KEYS_ALTERNATES && !functional)
	{
		uint shifted = held.shift && event.shifted != code.number ? event.shifted : 0;
		uint base = event.us_layout != code.number ? event.us_layout : 0;
		if (shifted) out.appendf(":%d", shifted);
		if (base) out.appendf(shifted ? ":%d" : "::%d", base);
	}
	if (more || with_text) out.append_char(';');
	if (more) out.appendf("%d", modifiers + 1);
	if (action > 1) out.appendf(":%d", action);
	if (with_text) append_code_points(text, out);
	out.append_char(code.final);
}

<* The third field of an escape code. *>
fn void append_code_points(String text, DString* out) @private
{
	char separator = ';';
	while (text.len)
	{
		sz size = text.len;
		Char32? c = conv::utf8_to_char32(text.ptr, &size);
		if (catch c) break;
		out.appendf("%c%d", separator, (uint)c);
		separator = ':';
		text = text[size..];
	}
}

<* Whether the old encoding is kept for a key as long as only other enhancements are in use. *>
fn bool Terminal.is_legacy(&self, KeyEvent* event, uint keysym)
{
	return keysym == input::KEY_ESCAPE || !functional_key(keysym).number;
}
