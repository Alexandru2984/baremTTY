<* Questions of programs and their answers, links and the clipboard. *>
module bt::tests::protocol @private;
import std::core::test;
import bt::term;

fn void expect_reply(Terminal* t, String input, String expected, int line = $$LINE)
{
	t.reply.clear();
	t.feed(input);
	assert(t.reply.str_view() == expected, "line %d: '%s' instead of '%s'", line, t.reply.str_view(), expected);
}

module bt::tests::protocol @test;
import std::core::test, std::math;
import bt::term;

fn void modes_can_be_queried()
{
	Terminal t;
	t.init(10, 5, 0);
	defer t.free();
	const int[*] PRIVATE = { 1, 5, 6, 47, 1000, 1002, 1003, 1004, 1006, 1047, 1049, 2004, 2026 };
	foreach (mode : PRIVATE) @pool()
	{
		expect_reply(&t, string::tformat("\e[?%d$p", mode), string::tformat("\e[?%d;2$y", mode));
		expect_reply(&t, string::tformat("\e[?%dh\e[?%d$p", mode, mode), string::tformat("\e[?%d;1$y", mode));
		expect_reply(&t, string::tformat("\e[?%dl\e[?%d$p", mode, mode), string::tformat("\e[?%d;2$y", mode));
	};
	// Set from the start.
	const int[*] DEFAULTS = { 7, 25, 1007, 2027 };
	foreach (mode : DEFAULTS) @pool()
	{
		expect_reply(&t, string::tformat("\e[?%d$p", mode), string::tformat("\e[?%d;1$y", mode));
	};
	expect_reply(&t, "\e[4$p\e[4h\e[4$p\e[4l\e[20$p", "\e[4;2$y\e[4;1$y\e[20;2$y");
	expect_reply(&t, "\e[?9999$p\e[99$p", "\e[?9999;0$y\e[99;0$y");
	// The answers are true: a mode that was asked for has its effect.
	expect_reply(&t, "\e[?7l0123456789abc\e[6n", "\e[1;10R");
}

<* What `kitten icat` sends. It was found by a `top` that ran in the same tab later and lost a key among reports about the focus. *>
fn void a_program_puts_all_modes_back()
{
	Terminal t;
	t.init(10, 5, 0);
	defer t.free();
	t.feed("ab\e[?2004;1002;1006;25h\e[?7l");
	t.feed("\e[?s\e[*x\e[4l\e[?1l\e[?5l\e[?2004l\e[?1000l\e[?1002l\e[?1003l\e[?1005l\e[?1006l\e[?8h\e[?7h\e[?25h\e[?1004h\e[>29u");
	expect_reply(&t, "\e[?1004$p\e[?2004$p\e[?1002$p", "\e[?1004;1$y\e[?2004;2$y\e[?1002;2$y");
	t.feed("\e[<u\e7\e[?r\e8");
	expect_reply(&t, "\e[?1004$p\e[?2004$p\e[?1002$p\e[?1006$p", "\e[?1004;2$y\e[?2004;1$y\e[?1002;1$y\e[?1006;1$y");
	expect_reply(&t, "\e[?7$p\e[?25$p\e[?u\e[6n", "\e[?7;2$y\e[?25;1$y\e[?0u\e[1;3R");
}

fn void single_modes_are_saved()
{
	Terminal t;
	t.init(10, 5, 0);
	defer t.free();
	// Nothing was saved.
	expect_reply(&t, "\e[?1004h\e[?r\e[?1004r\e[?1004$p", "\e[?1004;1$y");
	t.feed("\e[?1003h\e[?1003;2004;9999s\e[?1000h\e[?2004h\e[?1004l");
	expect_reply(&t, "\e[?1003r\e[?1003$p\e[?1000$p\e[?2004$p", "\e[?1003;1$y\e[?1000;2$y\e[?2004;1$y");
	// 1004 was not among those that were saved.
	expect_reply(&t, "\e[?r\e[?2004$p\e[?1004$p", "\e[?2004;2$y\e[?1004;2$y");
	// The number 0 is no mode, and neither the screens nor an unfinished frame come back.
	expect_reply(&t, "\e[?1004h\e[?0s\e[?1004l\e[?r\e[?1004$p", "\e[?1004;2$y");
	expect_reply(&t, "\e[?1049;2026h\e[?1049;2026s\e[?s\e[?1049;2026l\e[?1049;2026r\e[?r\e[?1049$p\e[?2026$p", "\e[?1049;2$y\e[?2026;2$y");
	// The cursor stays where it is, unless the mode that moves it has changed.
	expect_reply(&t, "\e[?s\e[3;4H\e[?r\e[6n", "\e[3;4R");
	// Neither is anything kept over a reset.
	expect_reply(&t, "\e[?1004h\e[?s\ec\e[?r\e[?1004$p", "\e[?1004;2$y");
}

fn void identity_is_honest()
{
	Terminal t;
	t.init(10, 5, 0);
	defer t.free();
	t.version = "1.2.3-dev";
	expect_reply(&t, "\e[c\e[0c\e[1c", "\e[?62;22c\e[?62;22c");
	expect_reply(&t, "\e[>c", "\e[>1;10203;0c");
	expect_reply(&t, "\e[>q", "\eP>|baremTTY(1.2.3-dev)\e\\");
	t.allow_clipboard = true;
	expect_reply(&t, "\e[c", "\e[?62;22;52c");
}

fn void sizes_can_be_queried()
{
	Terminal t;
	t.init(80, 24, 0);
	defer t.free();
	// Nothing is made up as long as there is no window.
	expect_reply(&t, "\e[14t\e[16t\e[18t", "\e[8;24;80t");
	t.cell_width = 9;
	t.cell_height = 18;
	expect_reply(&t, "\e[14t\e[16t\e[18t", "\e[4;432;720t\e[6;18;9t\e[8;24;80t");
	// The position on the screen and its size are unknown to a Wayland client.
	expect_reply(&t, "\e[13t\e[15t\e[19t\e[21t\e[1t\e[3;0;0t\e[8;10;10t", "");
	test::eq(t.columns, 80);
}

fn void settings_can_be_queried()
{
	Terminal t;
	t.init(80, 24, 0);
	defer t.free();
	expect_reply(&t, "\eP$qm\e\\", "\eP1$r0m\e\\");
	expect_reply(&t, "\e[1;3;4:3;31;48:2::1:2:3m\eP$qm\e\\", "\eP1$r0;1;3;4:3;38:5:1;48:2::1:2:3m\e\\");
	expect_reply(&t, "\e[m\e[4;9;94m\eP$qm\e\\", "\eP1$r0;9;4;38:5:12m\e\\");
	expect_reply(&t, "\e[5;10r\eP$qr\e\\", "\eP1$r5;10r\e\\");
	expect_reply(&t, "\e[5 q\eP$q q\e\\", "\eP1$r5 q\e\\");
	expect_reply(&t, "\eP$q\"p\e\\", "\eP0$r\e\\");
	// "Co", "TN", an unknown name and nonsense.
	expect_reply(&t, "\eP+q436f;544E;5858;7;zz\e\\", "\eP1+r436f=323536\e\\\eP1+r544E=787465726d2d626172656d747479\e\\\eP0+r5858\e\\");
	// What is reported can be sent back.
	expect_reply(&t, "\e[m\e[0;1;4:3;38:5:1;48:2::1:2:3m\eP$qm\e\\", "\eP1$r0;1;4:3;38:5:1;48:2::1:2:3m\e\\");
}

fn void strings_end_in_every_way()
{
	Terminal t;
	t.init(20, 2, 0);
	defer t.free();
	expect_reply(&t, "\e]10;?\a", "\e]10;rgb:d7d7/dede/e8e8\a");
	expect_reply(&t, "\e]10;?\e\\", "\e]10;rgb:d7d7/dede/e8e8\e\\");
	// CAN and SUB cancel. BEL does not end a DCS string.
	expect_reply(&t, "\e]10;?\x18\eP$qm\x1a\eP$q\am\e\\", "\eP1$r0m\e\\");
	expect_reply(&t, "\eXstart\e\\\e^pm\e\\\e_apc\e\\", "");
	// A sequence that begins inside of a string ends it without an effect.
	expect_reply(&t, "\e]2;lost\e[6n", "\e[1;1R");
	assert(!t.title().len, "an unfinished title was set");
	// Too long.
	t.feed("\e]2;");
	for (int i = 0; i < 10_000; i++) t.feed("xxxxxxxxxx");
	t.feed("\a");
	assert(!t.title().len, "a title of 100000 bytes was set");
	assert(t.parser.string.len <= term::MAX_STRING, "%d bytes are kept", t.parser.string.len);
	t.feed("\e]2;ok\a");
	test::eq(t.title(), "ok");
}

fn void underlines_have_styles()
{
	Terminal t;
	t.init(20, 2, 0);
	defer t.free();
	t.feed("\e[4mA\e[4:2mB\e[4:3mC\e[4:4mD\e[4:5mE\e[4:0mF\e[21mG\e[4mH\e[24mI\e[4:9mJ");
	const uint[*] EXPECTED = {
		0, term::UNDERLINE_DOUBLE, term::UNDERLINE_CURLY, term::UNDERLINE_DOTTED, term::UNDERLINE_DASHED, uint::max, term::UNDERLINE_DOUBLE, 0, uint::max, 0,
	};
	foreach (int x, style : EXPECTED)
	{
		uint flags = t.grid.line(0).cells[x].flags;
		test::eq(flags & term::UNDERLINE != 0, style != uint::max);
		if (style != uint::max) test::eq(flags & term::UNDERLINE_STYLE, style);
	}
}

// ---- Links ----

fn void links_belong_to_cells()
{
	Terminal t;
	t.init(12, 3, 5);
	defer t.free();
	t.feed("a\e]8;;https://x.org/?a;b\e\\b\e[1;31mc\e[md\e]8;;\e\\e\e]8;id=1:x=y;https://x.org/?a;b\af\e]8;;\a");
	test::eq(t.link_uri(t.link_at(1, 0)), "https://x.org/?a;b");
	test::eq(t.link_at(3, 0), t.link_at(1, 0));
	assert(!t.link_at(0, 0) && !t.link_at(4, 0), "text outside of the link belongs to it");
	// The name makes it another link.
	assert(t.link_at(5, 0) && t.link_at(5, 0) != t.link_at(1, 0), "the id was ignored");
	test::eq(t.link_uri(t.link_at(5, 0)), "https://x.org/?a;b");
	// They move with the text, and erased cells have none.
	t.feed("\e[1;1H\e[P\e[1;2H\e[X\r\n\n\n");
	test::eq(t.link_uri(t.link_at(0, -1)), "https://x.org/?a;b");
	test::eq(t.link_at(1, -1), 0u);
}

fn void addresses_are_checked()
{
	Terminal t;
	t.init(12, 3, 0);
	defer t.free();
	// Only printable ASCII.
	const String[*] REFUSED = { "\e]8;;https://ex\u0430mple.org\a", "\e]8;;http://a b\a", "\e]8;http://no.parameters\a", "\e]8\a", "\e]8;;http://\x7f\a" };
	foreach (text : REFUSED)
	{
		t.feed("\e[H");
		t.feed(text);
		t.feed("x\e]8;;\a");
		test::eq(t.link_at(0, 0), 0u);
	}
	// Up to 2083 bytes.
	for (int length = 2083; length <= 2084; length++)
	{
		t.feed("\e[H\e]8;;http://");
		for (int i = 7; i < length; i++) t.feed("a");
		t.feed("\ax\e]8;;\a");
		test::eq(t.link_uri(t.link_at(0, 0)).len, length == 2083 ? 2083L : 0L);
	}
	test::eq(t.link_uri(5000), "");
}

fn void unused_links_make_room() => @pool()
{
	Terminal t;
	t.init(12, 3, 10);
	defer t.free();
	for (int i = 0; i < 3 * term::MAX_LINKS; i++) @pool()
	{
		t.feed(string::tformat("\e]8;;http://%d/\ax", i));
	};
	assert(t.links.used <= term::MAX_LINKS && t.links.entries.len <= term::MAX_LINKS, "%d links", t.links.used);
	// All that are left are found again. Under pressure, some text stays without a link.
	int found;
	for (sz y = -t.grid.history; y < t.rows; y++)
	{
		for (int x = 0; x < t.columns; x++) if (t.link_uri(t.link_at(x, y)).len) found++;
	}
	assert(found > 100, "only %d links are left", found);
}

fn void links_return_when_there_is_room() => @pool()
{
	Terminal t;
	t.init(100, 10, 100);
	defer t.free();
	// All of them are visible, so nothing can be dropped, and the last ones are not stored.
	for (int i = 0; i < term::MAX_LINKS + 20; i++) t.feed(string::tformat("\e]8;;http://%d/\ax", i));
	assert(!t.link_uri(t.link_at(t.cursor.x - 1, t.cursor.y)).len, "the table holds more than its maximum");
	t.feed("\e]8;;\a\e[2J\e[3J\e[H\e]8;;http://new/\ax");
	test::eq(t.link_uri(t.link_at(0, 0)), "http://new/");
}

// ---- Clipboard ----

fn void the_clipboard_is_protected()
{
	Terminal t;
	t.init(12, 3, 0);
	defer t.free();
	// Off by default, and never readable.
	expect_reply(&t, "\e]52;c;aGVsbG8=\a\e]52;c;?\a", "");
	assert(!t.wants_clipboard, "the clipboard was changed without permission");
	t.allow_clipboard = true;
	expect_reply(&t, "\e]52;c;?\a", "");
	assert(!t.wants_clipboard, "a question has changed the clipboard");

	t.feed("\e]52;c;aGVsbG8=\a");
	assert(t.wants_clipboard && !t.wants_primary, "wrong target");
	test::eq(t.clipboard.str_view(), "hello");
	t.wants_clipboard = false;
	t.feed("\e]52;ps;yJnImw\e\\");
	assert(!t.wants_clipboard && t.wants_primary, "wrong target");
	test::eq(t.clipboard.str_view(), "\u0219\u021B");
	t.wants_primary = false;
	// Malformed base64, malformed text, NUL, nothing.
	const String[*] REFUSED = {
		"\e]52;c;a\a", "\e]52;c;aGVs*G8=\a", "\e]52;c;/////w==\a", "\e]52;c;AGE=\a", "\e]52;c;\a", "\e]52;c;=\a", "\e]52;c\a", "\e]52;x;aGVsbG8=\a", "\e]52;c;aGV sbG8=\a",
	};
	foreach (text : REFUSED)
	{
		t.feed(text);
		assert(!t.wants_clipboard && !t.wants_primary, "'%s' was accepted", text);
	}
}

fn void the_clipboard_is_bounded()
{
	Terminal t;
	t.init(12, 3, 0);
	defer t.free();
	t.allow_clipboard = true;
	// "aaa" is "YWFh".
	foreach (size : (sz[*]){ 600_000, 1_048_575, 1_048_578, 8_000_000 })
	{
		t.feed("\e]52;c;");
		for (sz i = 0; i < size / 3; i++) t.feed("YWFh");
		t.feed("\a");
		test::eq(t.wants_clipboard, size <= term::MAX_CLIPBOARD);
		if (t.wants_clipboard) test::eq(t.clipboard.len(), size);
		t.wants_clipboard = false;
		assert(t.parser.string.len <= term::MAX_STRING, "%d bytes are kept", t.parser.string.len);
	}
}
