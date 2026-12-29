module bt::tests::terminal @test;
import std::core::test;
import bt::term @public, bt::tests::screen, bt::tests::guarded;

fn void text_wraps_and_scrolls()
{
	Terminal t;
	t.init(5, 3, 10);
	defer t.free();
	t.feed("abcde");
	test::eq(t.cursor.x, 4);
	test::eq(t.cursor.wrap_pending, true); // xterm wraps with the next character, not now
	t.feed("\r\nfgh");
	screen::expect(&t, "abcde|fgh");
	t.feed("ijk\r\nx\r\ny");
	screen::expect(&t, "k|x|y");
	test::eq(t.grid.history, 2L);
	screen::expect(&t, "abcde|fghij|k|x|y", -2);
	test::eq(t.grid.line(-1).wrapped, true);
	test::eq(t.grid.line(-2).wrapped, false);
}

fn void moving_cancels_a_pending_wrap()
{
	// Every one of these moves the cursor, so the next character must not go to one more row.
	const String[*] SEQUENCES = { "\eE", "\eD", "\eM", "\n", "\r", "\b", "\e[A", "\e[B", "\e[C", "\e[D", "\e[3G", "\e[2d", "\e[2;2H", "\t", "\e[Z" };
	foreach (sequence : SEQUENCES)
	{
		Terminal t;
		t.init(4, 4, 0);
		defer t.free();
		t.feed("\e[2;1Habcd");
		test::eq(t.cursor.wrap_pending, true);
		t.feed(sequence);
		assert(!t.cursor.wrap_pending, "after %s", sequence[1..]);
	}
	Terminal t;
	t.init(4, 4, 0);
	defer t.free();
	t.feed("abcd\eEx");
	screen::expect(&t, "abcd|x");
}

fn void history_is_bounded()
{
	Terminal t;
	t.init(4, 2, 3);
	defer t.free();
	for (int i = 0; i < 50; i++)
	{
		char[8] number;
		t.feed((char[])string::bformat(&number, "%d\r\n", i));
	}
	test::eq(t.grid.history, 3L);
	screen::expect(&t, "46|47|48|49", -3);
	screen::check_invariants(&t);
	t.feed("\e[3J");
	test::eq(t.grid.history, 0L);
	screen::expect(&t, "49");
}

fn void the_cursor_moves_within_the_screen()
{
	Terminal t;
	t.init(10, 5, 0);
	defer t.free();
	t.feed("\e[3;4Ha\e[Ab\e[2Dc\e[10Bd\e[99Ce\e[Hf\e[2;3f");
	test::eq(t.cursor.y, 1);
	test::eq(t.cursor.x, 2);
	screen::expect(&t, "f|   cb|   a||    d    e");
	t.feed("\e[H\t1\t2\e[Z\e[Z3\e[5G4\e[4d5\e[E6\e[2F7");
	screen::expect(&t, "3   4   12|   cb|7  a|     5|6   d    e");
}

fn void erasing_uses_the_background()
{
	Terminal t;
	t.init(6, 3, 0);
	defer t.free();
	t.feed("aaaaaa\r\nbbbbbb\r\ncccccc\e[2;3H\e[K\e[1;3H\e[1K\e[3;3H\e[44m\e[J");
	screen::expect(&t, "   aaa|bb|cc    ");
	test::eq(t.grid.line(2).cells[4].background, term::COLOR_INDEXED | 4);
	t.feed("\e[m\e[2J");
	screen::expect(&t, "");
	t.feed("\e[Habcdef\e[1;2H\e[2P\e[@\e[4G\e[X");
	screen::expect(&t, "a d f");
}

fn void scrolling_regions()
{
	Terminal t;
	t.init(3, 5, 10);
	defer t.free();
	t.feed("1\r\n2\r\n3\r\n4\r\n5\e[2;4r\e[4;1H\n");
	screen::expect(&t, "1|3|4||5");
	test::eq(t.grid.history, 0L);
	t.feed("\e[2;1H\eM");
	screen::expect(&t, "1||3|4|5");
	t.feed("\e[3;1H\e[Lx");
	screen::expect(&t, "1||x|3|5");
	t.feed("\r\e[M");
	screen::expect(&t, "1||3||5");
	t.feed("\e[r\e[S");
	screen::expect(&t, "|3||5");
	screen::expect(&t, "1||3||5", -1);
	// A region that starts at the top feeds the history, rows below stay. Used by apt and others.
	t.feed("\e[2J\e[3J\e[Ha\r\nb\r\nc\r\nd\r\nend\e[1;4r\e[4;1H\ne\nf");
	screen::expect(&t, "c|d|e| f|end");
	screen::expect(&t, "a|b|c|d|e| f|end", -2);
	screen::check_invariants(&t);
}

fn void origin_mode_is_relative_to_the_region()
{
	Terminal t;
	t.init(5, 6, 0);
	defer t.free();
	t.feed("\e[3;5r\e[?6h\e[1;1Ha\e[99;1Hb\e[6n");
	screen::expect(&t, "||a||b");
	test::eq(t.reply.str_view(), "\e[3;2R");
	t.feed("\e[?6l\e[1;1Hc");
	screen::expect(&t, "c||a||b");
}

fn void attributes_and_colors()
{
	Terminal t;
	t.init(20, 2, 0);
	defer t.free();
	t.feed("\e[1;3;4;31;102ma\e[22;23;24;39;49mb\e[38;5;200;48;2;1;2;3mc\e[38:2::9:8:7;4:3md\e[4:0;38:5:7me\e[mf\e[38;2;1mg\e[58;5;1;7mh");
	Cell[] c = t.grid.line(0).cells;
	test::eq(c[0].flags, term::BOLD | term::ITALIC | term::UNDERLINE);
	test::eq(c[0].foreground, term::COLOR_INDEXED | 1);
	test::eq(c[0].background, term::COLOR_INDEXED | 10);
	test::eq(c[1].flags, 0U);
	test::eq(c[1].foreground, 0U);
	test::eq(c[2].foreground, term::COLOR_INDEXED | 200);
	test::eq(c[2].background, term::COLOR_RGB | 0x010203);
	test::eq(c[3].foreground, term::COLOR_RGB | 0x090807);
	test::eq(c[3].flags, term::UNDERLINE | term::UNDERLINE_CURLY);
	test::eq(c[4].flags, 0U);
	test::eq(c[4].foreground, term::COLOR_INDEXED | 7);
	test::eq(c[5].background, 0U);
	test::eq(c[6].foreground, 0U); // incomplete
	test::eq(c[7].flags, term::REVERSE); // the underline color is skipped, not taken for attributes
}

fn void utf8_and_wide_characters()
{
	Terminal t;
	t.init(6, 3, 0);
	defer t.free();
	t.feed("aż€😀b");
	screen::expect(&t, "aż€😀b");
	test::eq(t.grid.line(0).cells[3].flags, term::WIDE);
	test::eq(t.cursor.wrap_pending, true);
	// Does not fit into the last column.
	t.feed("\r\n12345世");
	screen::expect(&t, "aż€😀b|12345|世");
	screen::check_invariants(&t);
	// Overwriting one half removes the other.
	t.feed("\e[1;5Hx\e[3;1Hy");
	screen::expect(&t, "aż€ xb|12345|y");
	screen::check_invariants(&t);
	// Malformed: a lone continuation byte, an overlong form, a cut character, a surrogate. Each
	// part that cannot belong to a character is replaced.
	t.feed("\e[2J\e[H\x80\xC0\xAFx\xE2\x82y\xED\xA0\x80");
	screen::expect(&t, "\uFFFD\uFFFD\uFFFDx\uFFFDy|\uFFFD\uFFFD\uFFFD");
}

fn void line_drawing_characters()
{
	Terminal t;
	t.init(10, 2, 0);
	defer t.free();
	t.feed("\e(0lqk\e(Bq\e)0\x0Ex\x0Fx");
	screen::expect(&t, "┌─┐q│x");
}

fn void the_alternate_screen_keeps_the_primary_one()
{
	Terminal t;
	t.init(5, 3, 10);
	defer t.free();
	t.feed("one\r\ntwo\e[?1049h");
	screen::expect(&t, "");
	t.feed("\e[Hfull\r\n\n\n\n\n\n");
	test::eq(t.grid.history, 0L);
	t.feed("\e[?1049l!");
	screen::expect(&t, "one|two!");
}

fn void sequences_may_be_interrupted()
{
	Terminal t;
	t.init(12, 2, 0);
	defer t.free();
	t.feed("a\e[1\e[mb\e[3\x18c\e[1;2;3;4\e]0;x\x07d\e[?1;2$$xe");
	screen::expect(&t, "abcde");
	// Control characters work inside of a sequence.
	t.feed("\e[2J\e[Hab\e[\r1Cx");
	screen::expect(&t, "ax");
	// Strings are swallowed, however they end.
	t.feed("\e[2J\e[H\ePq#1\e\\1\e_G\x07zz\e\\2\e]8;;http://x\e\\3\e]unfinished\e[1m4");
	screen::expect(&t, "1234");
	test::eq(t.cursor.pen.flags & ~term::LINK_MASK, term::BOLD);
}

fn void queries_are_answered()
{
	Terminal t;
	t.init(80, 24, 0);
	defer t.free();
	t.feed("\e[5n\e[3;4H\e[6n\e[c\e[18t");
	test::eq(t.reply.str_view(), "\e[0n\e[3;4R\e[?62;22c\e[8;24;80t");
	t.reply.clear();
	t.feed("\e[?2004h\e[?2004$p\e[?25$p\e[?7$p\e[?9999$p");
	test::eq(t.reply.str_view(), "\e[?2004;1$y\e[?25;1$y\e[?7;1$y\e[?9999;0$y");
	t.reply.clear();
	t.feed("\e]11;#102030\a\e]11;?\a\e]4;1;rgb:f/80/0000\e\\\e]4;1;?\e\\");
	test::eq(t.reply.str_view(), "\e]11;rgb:1010/2020/3030\a\e]4;1;rgb:ffff/8080/0000\e\\");
	t.feed("\e]111\a\e]104\a");
	test::eq(t.palette.background, term::DEFAULT_BACKGROUND);
	test::eq(t.palette.colors[1], term::initial_color(1));
}

fn void titles_are_bounded()
{
	Terminal t;
	t.init(80, 24, 0);
	defer t.free();
	t.feed("\e]2;hello; world\a");
	test::eq(t.title(), "hello; world");
	t.feed("\e]0;");
	for (int i = 0; i < 200; i++) t.feed("ż");
	t.feed("\a");
	test::eq(t.title().len, 254L);
	t.feed("\e]0;");
	for (int i = 0; i < 5000; i++) t.feed("x");
	t.feed("\aok");
	test::eq(t.title().len, 254L); // too long, ignored
	screen::expect(&t, "ok");
}

fn void resizing_wraps_lines_again()
{
	Terminal t;
	t.init(10, 4, 100);
	defer t.free();
	t.feed("abcdefghijklmno\r\nshort\r\n$ ");
	t.resize(5, 4);
	screen::check_invariants(&t);
	screen::expect(&t, "abcde|fghij|klmno|short|$ ", -1);
	test::eq(t.cursor.x, 2);
	test::eq(t.cursor.y, 3);
	t.resize(20, 4);
	screen::check_invariants(&t);
	screen::expect(&t, "abcdefghijklmno|short|$ ", -t.grid.history);
	test::eq(t.grid.line(t.cursor.y).cells[0].codepoint, '$');
	test::eq(t.cursor.x, 2);
	// Wide characters move as a whole.
	t.feed("\e[2J\e[3J\e[Hab世界cd");
	t.resize(3, 4);
	screen::check_invariants(&t);
	screen::expect(&t, "ab|世|界c|d");
	t.resize(20, 4);
	screen::expect(&t, "ab世界cd");
}

<* The next character goes behind the text, also if this has just as many characters as a row. *>
fn void resizing_keeps_the_end_of_a_full_row()
{
	int[2][*] sizes = { { 5, 4 }, { 5, 2 }, { 10, 4 }, { 9, 4 }, { 1, 1 }, { 1, 30 }, { 10, 3 }, { 20, 4 } };
	foreach (first : sizes)
	{
		foreach (second : sizes)
		{
			Terminal t;
			t.init(10, 4, 100);
			defer t.free();
			t.feed("abcdefghij");
			t.resize(first[0], first[1]);
			screen::check_invariants(&t);
			t.resize(second[0], second[1]);
			screen::check_invariants(&t);
			t.feed("k");
			t.resize(20, 4);
			screen::check_invariants(&t);
			screen::expect(&t, "abcdefghijk", -t.grid.history);
			test::eq(t.cursor.x, 11);
		}
	}
	// In the other screen, where nothing is wrapped again.
	Terminal t;
	t.init(4, 3, 100);
	defer t.free();
	t.feed("\e[?1049h\e[Habcd");
	t.resize(4, 2);
	t.feed("e");
	screen::expect(&t, "abcd|e");
	// Without automatic wrapping the last cell is written again and again.
	t.feed("\e[?1049l\e[2J\e[H\e[?7labc");
	t.resize(3, 2);
	t.feed("d");
	screen::expect(&t, "abd");
}

fn void resizing_keeps_a_cleared_screen_at_the_top()
{
	Terminal t;
	t.init(10, 4, 100);
	defer t.free();
	for (int i = 0; i < 20; i++) t.feed("line\r\n");
	t.feed("\e[H\e[2J$ ");
	t.resize(8, 6);
	screen::expect(&t, "$ ");
	test::eq(t.cursor.y, 0);
	t.resize(8, 2);
	screen::expect(&t, "$ ");
	// A full screen shows more of the history when it grows.
	t.feed("\r\n1\r\n2\r\n3");
	t.resize(8, 4);
	test::eq(t.cursor.y, 3);
	screen::expect(&t, "$ |1|2|3");
}

fn void resizing_in_the_alternate_screen()
{
	Terminal t;
	t.init(10, 4, 100);
	defer t.free();
	t.feed("0123456789abc\r\n$ \e[?1049h\e[Hfull");
	t.resize(5, 4);
	screen::expect(&t, "full");
	t.feed("\e[?1049l>");
	screen::expect(&t, "01234|56789|abc|$ >");
}

fn void selections_follow_the_text()
{
	Terminal t;
	t.init(10, 4, 100);
	defer t.free();
	t.feed("foo bar/x baz qux\r\nlast 世界!");
	DString copied;
	copied.init(mem);
	defer copied.free();

	t.start_selection(t.point_at(5, 0), WORD);
	t.copy_selection(&copied);
	test::eq(copied.str_view(), "bar/x");
	// Scrolling moves it along with the text.
	t.feed("\r\n\n\n\n");
	copied.clear();
	t.copy_selection(&copied);
	test::eq(copied.str_view(), "bar/x");

	t.scroll_view(10);
	t.start_selection(t.point_at(2, 1), LINE);
	copied.clear();
	t.copy_selection(&copied);
	test::eq(copied.str_view(), "foo bar/x baz qux"); // both rows of the wrapped line
	t.start_selection(t.point_at(6, 2), CELL);
	test::eq(t.selection.active, false);
	t.extend_selection(t.point_at(8, 0));
	copied.clear();
	t.copy_selection(&copied);
	test::eq(copied.str_view(), "x baz qux\nlast 世");

	// Overwritten text is no longer selected.
	t.scroll_view(-10);
	t.start_selection(t.point_at(0, 3), LINE);
	t.feed("\e[1;1Hx");
	test::eq(t.selection.active, true);
	t.feed("\e[4;1Hx");
	test::eq(t.selection.active, false);
}

fn void clicks_translate_to_cursor_movements()
{
	Terminal t;
	t.init(10, 4, 100);
	defer t.free();
	t.feed("output\r\n$ ab世d ef ghijk"); // the prompt continues in the next row
	screen::expect(&t, "output|$ ab世d ef| ghijk");
	test::eq(t.distance_from_cursor(t.point_at(6, 2)), 0);
	test::eq(t.distance_from_cursor(t.point_at(5, 2)), -1);
	test::eq(t.distance_from_cursor(t.point_at(1, 2)), -5);
	test::eq(t.distance_from_cursor(t.point_at(4, 1)), -11); // the wide character counts once
	test::eq(t.distance_from_cursor(t.point_at(2, 1)), -13);
	test::eq(t.distance_from_cursor(t.point_at(2, 0)), 0);   // other text
	test::eq(t.distance_from_cursor(t.point_at(9, 3)), 0);
	t.feed("\e[2;3H");
	test::eq(t.distance_from_cursor(t.point_at(5, 1)), 2);
	test::eq(t.distance_from_cursor(t.point_at(9, 2)), 13); // no further than the text
}

fn void a_synchronized_update_is_a_mode()
{
	Terminal t;
	t.init(10, 4, 0);
	defer t.free();
	t.feed("\e[?2026$p\e[?2026h");
	test::eq(t.modes.synchronized, true);
	t.feed("\e[?2026l");
	test::eq(t.modes.synchronized, false);
	test::eq(t.reply.str_view(), "\e[?2026;2$y");
}

fn void changes_are_tracked_per_row()
{
	Terminal t;
	t.init(10, 4, 0);
	defer t.free();
	test::eq(t.changed_since(0, 0), true);
	ulong first = t.drawn();
	for (int y = 0; y < 4; y++) test::eq(t.changed_since(y, first), false);
	t.feed("\e[2;1Hx");
	test::eq(t.changed_since(0, first), false);
	test::eq(t.changed_since(1, first), true);
	ulong second = t.drawn();
	t.feed("\e[3;1Hx");
	test::eq(t.changed_since(1, second), false);
	test::eq(t.changed_since(1, first), true);
	test::eq(t.changed_since(2, second), true);
	t.feed("\e[4;1H\n");
	test::eq(t.changed_since(0, second), true);
}

fn void the_view_stays_on_old_lines()
{
	Terminal t;
	t.init(5, 2, 4);
	defer t.free();
	t.feed("1\r\n2\r\n3\r\n4");
	t.scroll_view(1);
	test::eq(t.view, 1L);
	t.feed("\r\n5");
	test::eq(t.view, 2L);
	t.scroll_view(100);
	test::eq(t.view, 3L);
	for (int i = 0; i < 10; i++) t.feed("\r\nx");
	test::eq(t.view, 4L);
	t.scroll_view(-100);
	test::eq(t.view, 0L);
}

fn void runs_of_plain_text_are_found()
{
	// Every byte at every position, with and without others after it.
	char[24] data;
	for (sz length = 0; length <= data.len; length++)
	{
		for (sz position = 0; position < length; position++)
		{
			for (int value = 0; value < 256; value++)
			{
				foreach (&c : data) *c = '~';
				data[position] = (char)value;
				bool plain = value >= ' ' && value <= '~';
				test::eq(term::printable_length(data[:length]), plain ? length : position);
			}
		}
	}
}

fn void random_input_keeps_the_state_valid()
{
	// Pieces of sequences are more likely to reach interesting states than random bytes.
	const String[*] PIECES = {
		"\e[", "\e", "\e]", "\eP", "\e\\", ";", ":", "?", ">", "!", "$", "0", "1", "2", "3", "7", "12", "99999999999",
		"A", "B", "C", "D", "H", "J", "K", "L", "M", "P", "S", "T", "X", "@", "b", "h", "l", "m", "r", "p", "d", "\t", "\n", "\r", "\b",
		"\e[?1049h", "\e[?1049l", "\e[?6h", "\e[?7l", "\e[?7h", "\e[4h", "\e[2;5r", "\e[r", "\e7", "\e8", "\eM", "\eD", "\ec",
		"世", "😀", "ż", "hello world", "x", "\xE4", "\xB8", "\x9B", "\x18", "\e(0", "\e[4l", "\e[38;5", "\e[3J", "\e[#8",
		"0123456789abcdefghi", "abcdefg\x7F", "1234567\n89", "1234567é89", "\x7F", "\xC2", "\x80", "\xC2\x85", "\xC2\xA0", "e\xCC\x81",
		"\xED\xA0\x80", "\xF4\x90\x80\x80", "\xE0\x80\xAF", "язык", "日本語", "\e(B", "\e[1;31m", "\e[48;2;1;2;3m", "\u0301", "\u200D", "\uFE0F", "\uFE0E", "\u2764", "\U0001F468", "\U0001F1F7", "\U0001F3FD", "क", "्", "\u1112", "\u1161", "\u0600",
		"\e]8;;http://a/\e\\", "\e]8;;\a", "\eP$qm\e\\", "\e[>5u", "\e[<u", "\e[?u", "\e[?2027l", "\e[?2027h", "\e[b", "\e[2b", "\xE2\x9D", "\xF0\x9F", "\e[4:3m", "\e[m", "\e[1\nm",
		"\e[1;2;3;4;5;6;7;8;9;1;2;3;4;5;6;7;8;9;1;2;3;4;5;6;7;8;9;1;2;3;4;5;6;7;8;9m",
	};
	Random random = { 42 };
	for (int run = 0; run < 150; run++)
	{
		Terminal t;
		int columns = 1 + (int)(random.next() % 12);
		int rows = 1 + (int)(random.next() % 7);
		t.init(columns, rows, (sz)(random.next() % 9));
		Terminal whole;
		whole.init(columns, rows, t.primary.limit);
		DString all;
		all.init(mem);
		defer
		{
			t.free();
			whole.free();
			all.free();
		}
		for (int i = 0; i < 200; i++)
		{
			ulong choice = random.next();
			String piece = PIECES[(int)(choice % (ulong)PIECES.len)];
			all.append_string(piece);
			// Byte by byte must have the same effect as everything at once.
			foreach (&c : piece) t.feed(((char*)c)[:1]);
			if (i % 20 == 0) screen::check_invariants(&t);
		}
		whole.feed((char[])all.str_view());
		screen::check_invariants(&whole);
		String left = screen::text(&t, -t.grid.history);
		String right = screen::text(&whole, -whole.grid.history);
		test::eq(left, right);
		screen::expect_same_cells(&t, &whole);
		test::eq(t.cursor.x, whole.cursor.x);
		test::eq(t.cursor.y, whole.cursor.y);
		assert(screen::same_cell(t.cursor.pen, whole.cursor.pen), "different attributes in run %d", run);
		test::eq(t.reply.str_view(), whole.reply.str_view());
		left.free(mem);
		right.free(mem);

		for (int i = 0; i < 6; i++)
		{
			t.resize(1 + (int)(random.next() % 15), 1 + (int)(random.next() % 9));
			screen::check_invariants(&t);
			t.start_selection(t.point_at((int)(random.next() % 15), (int)(random.next() % 9)), WORD);
			t.extend_selection(t.point_at((int)(random.next() % 15), (int)(random.next() % 9)));
			all.clear();
			t.copy_selection(&all);
			t.feed("\r\nab世c");
			screen::check_invariants(&t);
		}
	}
}

fn void the_history_takes_what_was_written()
{
	const sz BLOCK = 65536;
	Terminal t;
	t.init(200, 30, 10_000);
	defer t.free();
	for (int i = 0; i < 25_000; i++) t.feed("123456\r\n");
	sz needed = 10_000 * 6 * Cell::size;
	assert(t.grid.store.bytes >= needed && t.grid.store.bytes < needed + 3 * BLOCK, "%d bytes", t.grid.store.bytes);
	screen::check_invariants(&t);
	// The width does not matter, and neither does how often it changes.
	int[*] widths = { 10, 1000, 7, 200, 5000, 60 };
	foreach (width : widths)
	{
		t.resize(width, 20 + width % 30);
		assert(t.grid.store.bytes < needed + 4 * BLOCK, "%d bytes with %d columns", t.grid.store.bytes, width);
		// A higher screen takes some lines back.
		assert(t.grid.history + t.rows > 10_000, "%d lines", t.grid.history);
	}
	screen::check_invariants(&t);
	for (sz y = -t.grid.history; y < 0; y++) assert(t.grid.line(y).used == 6 && t.grid.line(y).at(5).codepoint == '6', "line %d", y);
	t.feed("\e[3J");
	test::eq(t.grid.store.bytes, 0L);
	screen::check_invariants(&t);
	t.feed("a\r\n\r\n");
	screen::check_invariants(&t);
}

fn void lines_can_be_longer_than_a_block()
{
	Terminal t;
	t.init(9000, 2, 50);
	defer t.free();
	for (int i = 0; i < 120; i++)
	{
		char[32] buffer;
		t.feed((char[])string::bformat(&buffer, "%d\e[%dGend\r\n", i, i % 7 ? 20 : 8990));
	}
	screen::check_invariants(&t);
	test::eq(t.grid.history, 50L);
	test::eq(t.grid.line(-1).used, 22);
	t.resize(3000, 3);
	screen::check_invariants(&t);
	t.resize(9000, 1);
	screen::check_invariants(&t);
	screen::expect(&t, "", 0);
	t.feed("\e[3J");
	test::eq(t.grid.store.bytes, 0L);
}

<* What is too far below the cursor to be shown is lost, and must not take the place of what is shown. *>
fn void narrow_screens_show_the_cursor()
{
	int[*] limits = { 0, 1, 3, 100 };
	foreach (limit : limits)
	{
		Terminal t;
		t.init(8, 4, limit);
		defer t.free();
		t.feed("aaaabbbb\r\nccccdddd\r\neeeeffff\r\ngggghhhh\e[1;3H");
		t.resize(2, 4);
		screen::check_invariants(&t);
		// The cursor is at the start of the second half of "aaaa".
		test::eq(t.grid.line(t.cursor.y).at(0).codepoint, (uint)'a');
		test::eq(t.cursor.x, 0);
		screen::expect(&t, "aa|bb|bb|cc", 0);
	}
}

fn void resizing_loses_no_text()
{
	Random random = { 5 };
	for (int run = 0; run < 60; run++)
	{
		Terminal t;
		t.init(8, 4, 500);
		defer t.free();
		for (int i = 0; i < 30; i++)
		{
			// Every line is marked, so joined or lost ones would show.
			char[64] buffer;
			t.feed((char[])string::bformat(&buffer, "%d:%s\r\n", i, "abcdefghijklmnopqrstuvwxyz"[:(sz)(random.next() % 26)]));
		}
		t.resize(200, 40);
		String before = screen::text(&t, -t.grid.history);
		for (int i = 0; i < 5; i++) t.resize(2 + (int)(random.next() % 30), 1 + (int)(random.next() % 20));
		t.resize(200, 40);
		String after = screen::text(&t, -t.grid.history);
		test::eq(after, before);
		before.free(mem);
		after.free(mem);
	}
}

fn void the_bell_is_remembered()
{
	Terminal t;
	t.init(8, 2, 0);
	defer t.free();
	// This one only ends a title.
	t.feed("a\e]2;title\a");
	test::eq(t.bell, false);
	t.feed("b\ac");
	test::eq(t.bell, true);
	test::eq(t.cursor.x, 3);
}

fn void a_terminal_continues_the_frames_of_another()
{
	Terminal a, b;
	a.init(4, 2, 0);
	defer a.free();
	b.init(4, 2, 0);
	defer b.free();
	ulong drawn;
	for (int i = 0; i < 5; i++) drawn = a.drawn();
	b.drawn();
	test::eq(b.changed_since(0, drawn), false);
	b.continue_from(a.frame);
	for (int row = 0; row < 2; row++) test::eq(b.changed_since(row, drawn), true);
	drawn = b.drawn();
	test::eq(b.changed_since(0, drawn), false);
	// Back in the first one, whose own number is lower now.
	a.continue_from(b.frame);
	test::eq(a.changed_since(1, drawn), true);
}
