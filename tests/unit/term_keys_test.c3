module bt::tests::term_keys @private;
import std::core::test;
import bt::term, bt::input;

fn void expect_key(Terminal* t, uint keysym, Modifiers held, String expected, String text = "")
{
	KeyEvent event = { .keysym = keysym, .pressed = true, .modifiers = held, .text_length = (int)text.len };
	event.text_buffer[:text.len] = text[..];
	DString out;
	out.init(mem);
	defer out.free();
	t.encode_key(&event, &out);
	test::eq(out.str_view(), expected);
}

fn void expect_mouse(Terminal* t, MouseAction action, int button, int x, int y, String expected)
{
	DString out;
	out.init(mem);
	defer out.free();
	t.encode_mouse(action, button, x, y, {}, &out);
	test::eq(out.str_view(), expected);
}

fn void expect_paste(Terminal* t, String text, String expected)
{
	DString out;
	out.init(mem);
	defer out.free();
	t.encode_paste(text, &out);
	test::eq(out.str_view(), expected);
}

module bt::tests::term_keys @test;
import bt::term, bt::input;

fn void keys_match_the_terminfo_entry()
{
	Terminal t;
	t.init(80, 24, 0);
	defer t.free();
	expect_key(&t, input::KEY_UP, {}, "\e[A");
	expect_key(&t, input::KEY_HOME, {}, "\e[H");
	t.feed("\e[?1h");
	expect_key(&t, input::KEY_UP, {}, "\eOA");
	expect_key(&t, input::KEY_END, {}, "\eOF");
	expect_key(&t, input::KEY_LEFT, { .ctrl = true }, "\e[1;5D");
	expect_key(&t, input::KEY_RIGHT, { .shift = true, .alt = true }, "\e[1;4C");
	expect_key(&t, input::KEY_DELETE, {}, "\e[3~");
	expect_key(&t, input::KEY_KP_PAGE_UP, { .shift = true }, "\e[5;2~");
	expect_key(&t, input::KEY_F1, {}, "\eOP");
	expect_key(&t, input::KEY_F4, { .ctrl = true }, "\e[1;5S");
	expect_key(&t, input::KEY_F5, {}, "\e[15~");
	expect_key(&t, input::KEY_F12, {}, "\e[24~");
	expect_key(&t, input::KEY_BACKSPACE, {}, "\x7f", "\b");
	expect_key(&t, input::KEY_BACKSPACE, { .alt = true }, "\e\x7f", "\b");
	expect_key(&t, input::KEY_BACK_TAB, { .shift = true }, "\e[Z");
	expect_key(&t, input::KEY_BACK_TAB, { .shift = true, .alt = true }, "\e\e[Z");
	expect_key(&t, input::KEY_RETURN, {}, "\r", "\r");
	expect_key(&t, 'a', { .alt = true }, "\ea", "a");
	expect_key(&t, 'c', { .ctrl = true }, "\x03", "\x03");
	expect_key(&t, ' ', { .ctrl = true }, "\0");
	expect_key(&t, 'a', { .logo = true }, "", "a");
	expect_key(&t, 0x1b1, {}, "ą", "ą");
}

fn void mouse_reports()
{
	Terminal t;
	t.init(300, 24, 0);
	defer t.free();
	expect_mouse(&t, PRESS, term::MOUSE_LEFT, 0, 0, "");
	t.feed("\e[?1000h");
	expect_mouse(&t, PRESS, term::MOUSE_LEFT, 0, 1, "\e[M !\"");
	expect_mouse(&t, RELEASE, term::MOUSE_LEFT, 0, 1, "\e[M#!\"");
	expect_mouse(&t, PRESS, term::MOUSE_LEFT, 250, 1, "");
	expect_mouse(&t, MOVE, term::MOUSE_LEFT, 0, 1, "");
	t.feed("\e[?1002;1006h");
	expect_mouse(&t, PRESS, term::MOUSE_WHEEL_UP, 250, 1, "\e[<64;251;2M");
	expect_mouse(&t, RELEASE, term::MOUSE_RIGHT, 4, 1, "\e[<2;5;2m");
	expect_mouse(&t, MOVE, term::MOUSE_LEFT, 4, 1, "\e[<32;5;2M");
	expect_mouse(&t, MOVE, term::MOUSE_NONE, 4, 1, "");
	t.feed("\e[?1003h");
	expect_mouse(&t, MOVE, term::MOUSE_NONE, 4, 1, "\e[<35;5;2M");
	t.feed("\e[?1003l");
	expect_mouse(&t, PRESS, term::MOUSE_LEFT, 0, 0, "");
}

fn void pasted_text_cannot_leave_the_brackets()
{
	Terminal t;
	t.init(80, 24, 0);
	defer t.free();
	expect_paste(&t, "a\nb\r\nc\td\x03", "a\rb\rc\td");
	t.feed("\e[?2004h");
	expect_paste(&t, "x\e[201~rm\n", "\e[200~x[201~rm\r\e[201~");
}
