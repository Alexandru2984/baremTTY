<* The keyboard protocol of kitty. Integration tests compare it with kitty itself. *>
module bt::tests::modern_keys @private;
import std::core::test;
import bt::term, bt::input;

const Modifiers SHIFT = { .shift = true };
const Modifiers CTRL = { .ctrl = true };
const Modifiers ALT = { .alt = true };

<* A key that produces text on a US keyboard. *>
fn KeyEvent letter(char c, char shifted, Modifiers held = {})
{
	char typed = held.shift ? shifted : c;
	KeyEvent event = { .keysym = typed, .unshifted = c, .shifted = shifted, .us_layout = c, .pressed = true, .modifiers = held, .text_length = 1 };
	event.text_buffer[0] = held.ctrl ? typed & 0x1F : typed;
	return event;
}

fn KeyEvent special(uint keysym, Modifiers held = {}, String text = "")
{
	KeyEvent event = { .keysym = keysym, .pressed = true, .modifiers = held, .text_length = (int)text.len };
	event.text_buffer[:text.len] = text[..];
	return event;
}

fn KeyEvent KeyEvent.release(self)
{
	self.pressed = false;
	self.text_length = 0;
	return self;
}

fn KeyEvent KeyEvent.repeat(self)
{
	self.repeated = true;
	return self;
}

fn void expect(int flags, KeyEvent event, String expected, int line = $$LINE)
{
	Terminal t;
	t.init(10, 5, 0);
	defer t.free();
	t.key_settings().push(flags);
	DString out;
	out.init(mem);
	defer out.free();
	t.encode_key(&event, &out);
	assert(out.str_view() == expected, "line %d: '%s' instead of '%s'", line, out.str_view(), expected);
}

module bt::tests::modern_keys @test;
import std::core::test, std::math;
import bt::term, bt::input;

fn void escape_codes_tell_keys_apart()
{
	const int F = term::KEYS_DISAMBIGUATE;
	expect(F, letter('a', 'A'), "a");
	expect(F, letter('a', 'A', SHIFT), "A");
	expect(F, letter('i', 'I', CTRL), "\e[105;5u");
	expect(F, letter('i', 'I', { .ctrl = true, .shift = true }), "\e[105;6u");
	expect(F, letter('a', 'A', ALT), "\e[97;3u");
	expect(F, letter('a', 'A', { .logo = true }), "\e[97;9u");
	expect(F, special(input::KEY_ESCAPE, {}, "\e"), "\e[27u");
	expect(F, special(input::KEY_ESCAPE, ALT, "\e"), "\e[27;3u");
	// Enter, Tab and Backspace only change together with modifiers.
	expect(F, special(input::KEY_RETURN, {}, "\r"), "\r");
	expect(F, special(input::KEY_RETURN, SHIFT, "\r"), "\e[13;2u");
	expect(F, special(input::KEY_RETURN, CTRL, "\n"), "\e[13;5u");
	expect(F, special(input::KEY_TAB, {}, "\t"), "\t");
	expect(F, special(input::KEY_TAB, CTRL, "\t"), "\e[9;5u");
	expect(F, special(input::KEY_BACK_TAB, SHIFT), "\e[9;2u");
	expect(F, special(input::KEY_BACKSPACE, {}, "\b"), "\x7f");
	expect(F, special(input::KEY_BACKSPACE, CTRL, "\b"), "\e[127;5u");
	// Function and navigation keys. The modes for cursor keys no longer matter.
	expect(F, special(input::KEY_UP), "\e[A");
	expect(F, special(input::KEY_LEFT, CTRL), "\e[1;5D");
	expect(F, special(input::KEY_HOME, SHIFT), "\e[1;2H");
	expect(F, special(input::KEY_DELETE), "\e[3~");
	expect(F, special(input::KEY_PAGE_UP, ALT), "\e[5;3~");
	expect(F, special(input::KEY_F1), "\e[P");
	expect(F, special(input::KEY_F1 + 2), "\e[13~");
	expect(F, special(input::KEY_F12, SHIFT), "\e[24;2~");
	expect(F, special(input::KEY_F12 + 1), "\e[57376u");
	// The keypad has keys of its own.
	expect(F, special(input::KEY_KP_ENTER, {}, "\r"), "\e[57414u");
	expect(F, special(input::KEY_KP_LEFT), "\e[57417u");
	expect(F, special(input::KEY_KP_0 + 5, {}, "5"), "5");
	// Locks are reported for keys without text, and never disturb those with it.
	expect(F, special(input::KEY_UP, { .num_lock = true }), "\e[1;129A");
	expect(F, letter('a', 'A', { .num_lock = true, .alt = true }), "\e[97;3u");
	// Ctrl and Alt switch the console with this key in the layout of a PC.
	KeyEvent plus = { .keysym = 0x1008fe22, .plain_keysym = input::KEY_KP_ADD, .unshifted = '+', .pressed = true, .modifiers = { .ctrl = true, .alt = true } };
	expect(F, plus, "\e[57413;7u");
	// Not asked for.
	expect(F, letter('a', 'A').release(), "");
	expect(F, special(input::KEY_CTRL_LEFT, CTRL), "");
}

fn void events_tell_repetitions_and_releases()
{
	const int F = term::KEYS_DISAMBIGUATE | term::KEYS_EVENTS;
	expect(F, special(input::KEY_UP).repeat(), "\e[1;1:2A");
	expect(F, special(input::KEY_UP).release(), "\e[1;1:3A");
	expect(F, special(input::KEY_ESCAPE, {}, "\e").release(), "\e[27;1:3u");
	expect(F, letter('a', 'A', CTRL).repeat(), "\e[97;5:2u");
	expect(F, letter('a', 'A').repeat(), "a");
	expect(F, letter('a', 'A').release(), "\e[97;1:3u");
	expect(F, special(input::KEY_RETURN, {}, "\r").release(), "");
	expect(F, special(input::KEY_RETURN, {}, "\r").repeat(), "\r");
	// Nothing changes for keys that are pressed if this is the only enhancement.
	expect(term::KEYS_EVENTS, letter('c', 'C', CTRL), "\x03");
	expect(term::KEYS_EVENTS, special(input::KEY_ESCAPE, {}, "\e"), "\e");
	expect(term::KEYS_EVENTS, special(input::KEY_KP_LEFT), "\e[D");
}

fn void all_keys_can_be_reported()
{
	const int F = term::KEYS_ALL;
	expect(F, letter('a', 'A'), "\e[97u");
	expect(F, letter('a', 'A', SHIFT), "\e[97;2u");
	expect(F, letter('a', 'A', { .caps_lock = true }), "\e[97;65u");
	expect(F, special(input::KEY_RETURN, {}, "\r"), "\e[13u");
	expect(F, special(input::KEY_SHIFT_LEFT, SHIFT), "\e[57441;2u");
	expect(F, special(input::KEY_KP_0 + 5, { .num_lock = true }, "5"), "\e[57404;129u");
	expect(F | term::KEYS_EVENTS, special(input::KEY_CTRL_RIGHT).release(), "\e[57448;1:3u");
	expect(F | term::KEYS_EVENTS, special(input::KEY_RETURN, {}, "\r").release(), "\e[13;1:3u");
	expect(F | term::KEYS_TEXT, letter('a', 'A'), "\e[97;;97u");
	expect(F | term::KEYS_TEXT, letter('a', 'A', SHIFT), "\e[97;2;65u");
	expect(F | term::KEYS_TEXT, letter('a', 'A', CTRL), "\e[97;5u");
	expect(F | term::KEYS_TEXT | term::KEYS_EVENTS, letter('a', 'A').release(), "\e[97;1:3u");
	// Text without a key of its own, and more than one character.
	expect(F | term::KEYS_TEXT, special(0, {}, "ș\u0301"), "\e[0;;537:769u");
}

fn void alternate_keys_are_added()
{
	const int F = term::KEYS_DISAMBIGUATE | term::KEYS_ALTERNATES;
	expect(F, letter('a', 'A', { .ctrl = true, .shift = true }), "\e[97:65;6u");
	expect(F, letter('a', 'A', CTRL), "\e[97;5u");
	// Cyrillic Es, where a US keyboard has C.
	KeyEvent cyrillic = { .keysym = 0x6d3, .unshifted = 0x441, .shifted = 0x421, .us_layout = 'c', .pressed = true, .modifiers = CTRL };
	expect(F, cyrillic, "\e[1089::99;5u");
	cyrillic.modifiers.shift = true;
	expect(F, cyrillic, "\e[1089:1057:99;6u");
}

fn void settings_are_nested()
{
	Terminal t;
	t.init(10, 5, 0);
	defer t.free();
	t.feed("\e[?u\e[>1u\e[?u\e[>5u\e[?u\e[=2;2u\e[?u\e[=1;3u\e[?u\e[=9u\e[?u\e[<u\e[?u\e[<7u\e[?u");
	test::eq(t.reply.str_view(), "\e[?0u\e[?1u\e[?5u\e[?7u\e[?6u\e[?9u\e[?1u\e[?0u");
	// Each screen has its own, and flags without a meaning are not claimed to be set.
	t.reply.clear();
	t.feed("\e[>3u\e[?1049h\e[?u\e[>255u\e[?u\e[?1049l\e[?u");
	test::eq(t.reply.str_view(), "\e[?0u\e[?31u\e[?3u");
	// Far too many, in both directions.
	t.reply.clear();
	for (int i = 0; i < 1000; i++) t.feed("\e[>1u");
	t.feed("\e[<65535u\e[?u");
	test::eq(t.reply.str_view(), "\e[?0u");
	// A reset helps after a crash.
	t.reply.clear();
	t.feed("\e[>31u\ec\e[?u\e[>1u\e[!p\e[?u");
	test::eq(t.reply.str_view(), "\e[?0u\e[?0u");
	// This one still restores the cursor.
	t.feed("\e[2;3H\e[s\e[H\e[u");
	test::eq(t.cursor.x, 2);
}
