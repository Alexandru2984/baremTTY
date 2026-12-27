<* Characters that consist of several code points, in the cells of the terminal. *>
module bt::tests::clusters @private;
import bt::term;

<* More different clusters than the table holds, in 180 rows of 200. *>
fn void fill_table(Terminal* t)
{
	for (int i = 0; i < 36000; i++)
	{
		t.print('a');
		t.print(0x300 + (uint)i % 64);
		t.print(0x300 + (uint)i / 64 % 64);
		t.print(0x300 + (uint)i / 4096);
	}
}

module bt::tests::clusters @test;
import std::core::test, std::math;
import bt::term @public, bt::unicode, bt::tests::screen;

const String FAMILY = "\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466";

fn void marks_join_their_letter()
{
	Terminal t;
	t.init(10, 3, 5);
	defer t.free();
	t.feed("s\u0326i a\u0306\u0301!");
	screen::expect(&t, "s\u0326i a\u0306\u0301!");
	test::eq(t.cursor.x, 5);
	// Also if the color changes in between, or the kernel cuts the character.
	t.feed("\r\ne\e[31m\xCC");
	t.feed("\x81x\r\n世\u0301y");
	screen::expect(&t, "s\u0326i a\u0306\u0301!|e\u0301x|世\u0301y");
	test::eq(t.cursor.x, 3);
	screen::check_invariants(&t);
}

fn void every_script_keeps_its_clusters()
{
	const String[*] TEXTS = {
		"Bine\u0163i, s\u0326i a\u0302", "かか\u3099", "漢字", "\u1112\u1161\u11ABa", "بِسْمِ", "क्षि का", "நி", "กำ", FAMILY,
		"\U0001F44D\U0001F3FD", "\U0001F1F7\U0001F1F4\U0001F1EB\U0001F1F7", "1\uFE0F\u20E3", "\u2764\uFE0F", "\u2764\uFE0F\u200D\U0001F525",
	};
	const int[*] WIDTHS = { 12, 4, 4, 3, 3, 5, 2, 2, 2, 2, 4, 2, 2, 2 };
	foreach (i, text : TEXTS)
	{
		Terminal t;
		t.init(20, 2, 0);
		defer t.free();
		t.feed(text);
		screen::expect(&t, text);
		assert(t.cursor.x == WIDTHS[i], "'%s' takes %d cells instead of %d", text, t.cursor.x, WIDTHS[i]);
		screen::check_invariants(&t);
	}
}

fn void a_mark_without_a_letter()
{
	Terminal t;
	t.init(6, 3, 0);
	defer t.free();
	// At the start of a line it gets a cell of its own.
	t.feed("\u0301a\r\n");
	screen::expect(&t, "\u0301a");
	test::eq(t.grid.line(0).cells[1].codepoint, (uint)'a');
	// After a movement it goes to the character on the left.
	t.feed("xyz\e[2;3H\u0308");
	screen::expect(&t, "\u0301a|xy\u0308z");
	test::eq(t.cursor.x, 2);
	// Joiners and selectors alone cannot be seen and are dropped.
	t.feed("\r\n\u200D\uFE0F\u200B\u2060w");
	screen::expect(&t, "\u0301a|xy\u0308z|w");
	screen::check_invariants(&t);
}

fn void marks_after_the_last_column()
{
	Terminal t;
	t.init(3, 3, 0);
	defer t.free();
	t.feed("abc\u0301");
	screen::expect(&t, "abc\u0301");
	test::eq(t.cursor.wrap_pending, true);
	t.feed("d\u0301");
	screen::expect(&t, "abc\u0301|d\u0301");
	test::eq(t.grid.line(0).wrapped, true);
	screen::check_invariants(&t);
}

fn void selectors_change_the_width()
{
	Terminal t;
	t.init(4, 3, 0);
	defer t.free();
	t.feed("\u2764\uFE0Fx");
	test::eq(t.cursor.x, 3);
	t.feed("\r\n\U0001F44D\uFE0Ex");
	test::eq(t.cursor.x, 2);
	screen::check_invariants(&t);
	// It becomes wide where there is no room for it.
	t.feed("\e[2J\e[Habc\u2764\uFE0F");
	screen::expect(&t, "abc|\u2764\uFE0F");
	test::eq(t.grid.line(0).cells[3].flags, term::FILLER);
	test::eq(t.grid.line(0).wrapped, true);
	test::eq(t.cursor.x, 2);
	screen::check_invariants(&t);
}

fn void clusters_can_be_turned_off()
{
	Terminal t;
	t.init(12, 2, 0);
	defer t.free();
	t.feed("\e[?2027l\e[?2027$p");
	test::eq(t.reply.str_view(), "\e[?2027;2$y");
	t.feed(FAMILY);
	test::eq(t.cursor.x, 8);
	t.feed("\re\u0301\u2764\uFE0F");
	test::eq(t.cursor.x, 2);
	screen::check_invariants(&t);
	t.reply.clear();
	t.feed("\e[?2027h\e[?2027$p");
	test::eq(t.reply.str_view(), "\e[?2027;1$y");
}

fn void ambiguous_characters_can_be_wide()
{
	Terminal t;
	t.init(12, 2, 0);
	defer t.free();
	t.ambiguous_width = 2;
	t.feed("€a─");
	test::eq(t.cursor.x, 5);
	screen::check_invariants(&t);
}

fn void clusters_survive_wrapping_and_the_history()
{
	Terminal t;
	t.init(8, 2, 20);
	defer t.free();
	const String LINE = "o\u0302 " +++ FAMILY +++ " \U0001F1F7\U0001F1F4 ș ț";
	t.feed(LINE);
	t.feed("\r\n1\r\n2\r\n3");
	foreach (width : (int[*]){ 3, 20, 5, 2, 8, 30 })
	{
		t.resize(width, 2);
		screen::check_invariants(&t);
	}
	screen::expect(&t, LINE +++ "|1|2|3", -t.grid.history);
}

fn void clusters_are_erased_and_moved_as_a_whole()
{
	Terminal t;
	t.init(8, 2, 0);
	defer t.free();
	t.feed("a" +++ FAMILY +++ "b\u0301c");
	// The second half of the emoji.
	t.feed("\e[1;3Hx");
	screen::expect(&t, "a xb\u0301c");
	t.feed("\e[1;1H\e[2@");
	screen::expect(&t, "  a xb\u0301c");
	t.feed("\e[3P");
	screen::expect(&t, " xb\u0301c");
	t.feed("\e[1;3H\e[X");
	screen::expect(&t, " x c");
	screen::check_invariants(&t);
}

fn void clusters_are_copied_completely()
{
	Terminal t;
	t.init(12, 2, 0);
	defer t.free();
	t.feed("s\u0326i " +++ FAMILY +++ " b");
	t.start_selection({ 0, 0 }, LINE);
	DString out;
	out.init(mem);
	defer out.free();
	t.copy_selection(&out);
	test::eq(out.str_view(), "s\u0326i " +++ FAMILY +++ " b");
	// Words end at spaces, not at accents.
	out.clear();
	t.start_selection({ 0, 0 }, WORD);
	t.copy_selection(&out);
	test::eq(out.str_view(), "s\u0326i");
}

fn void clusters_are_repeated()
{
	Terminal t;
	t.init(8, 1, 0);
	defer t.free();
	t.feed("e\u0301\e[2bx\e[3Db\e[2b");
	screen::expect(&t, "e\u0301bbb");
	t.feed("\r" +++ FAMILY +++ "\e[b\e[K");
	screen::expect(&t, FAMILY +++ FAMILY);
	screen::check_invariants(&t);
}

fn void long_clusters_are_cut()
{
	Terminal t;
	t.init(8, 1, 0);
	defer t.free();
	t.feed("a");
	for (int i = 0; i < 10000; i++) t.feed("\u0301");
	t.feed("b");
	uint[1] single;
	test::eq(t.text_of(t.grid.line(0).at(0), &single).len, (sz)term::MAX_CLUSTER_LENGTH);
	test::eq(t.cursor.x, 2);
}

fn void unused_clusters_make_room()
{
	Terminal t;
	t.init(4, 2, 3);
	defer t.free();
	// More different clusters than the table holds, of which only the last few are visible.
	char[16] buffer;
	int made;
	for (uint a = 0x300; a < 0x340; a++)
	{
		for (uint b = 0x300; b < 0x340; b++)
		{
			for (uint c = 'a'; c <= 'j'; c++)
			{
				t.print(c);
				t.print(a);
				t.print(b);
				made++;
			}
		}
	}
	assert(made > term::MAX_CLUSTERS, "the test makes too few clusters");
	assert(t.clusters.entries.len <= term::MAX_CLUSTERS, "the table has grown too much");
	screen::check_invariants(&t);
	uint[1] single;
	uint[] last = t.text_of(t.grid.line(1).at(t.cursor.wrap_pending ? 3 : t.cursor.x - 1), &single);
	test::eq(last.len, 3L);
	test::eq(last[2], 0x33Fu);
}

fn void a_full_table_keeps_the_letters()
{
	Terminal t;
	// Everything stays visible, so nothing can be dropped.
	t.init(200, 200, 0);
	defer t.free();
	fill_table(&t);
	test::eq(t.clusters.entries.len, (sz)term::MAX_CLUSTERS);
	test::eq(t.base_of(t.grid.line(179).at(100)), (uint)'a');
	screen::check_invariants(&t);
}

fn void cut_clusters_are_an_exception()
{
	// Fills the table with clusters that are all still needed, so that collecting them was in vain.
	Terminal t;
	t.init(200, 20, 180);
	defer t.free();
	uint[1] single;
	const String[*] EMPTYING = { "\e[2J\e[3J", "\ec\e[3J" };
	foreach (sequence : EMPTYING)
	{
		fill_table(&t);
		t.feed(sequence);
		t.feed("\e[H\U0001F44D\U0001F3FD");
		test::eq(t.text_of(t.grid.line(0).at(0), &single).len, 2L);
	}
	// Ordinary output pushes them out of the history. Long before all are gone there is room again.
	fill_table(&t);
	for (int i = 0; i < 100; i++) t.feed("\r\nplain");
	t.feed("\e[H\U0001F44D\U0001F3FC");
	test::eq(t.text_of(t.grid.line(0).at(0), &single).len, 2L);
	screen::check_invariants(&t);
}

fn void malformed_text_is_replaced_part_by_part()
{
	// The example of the Unicode Standard, table 3-8, and others.
	const String[*] INPUTS = {
		"\x61\xF1\x80\x80\xE1\x80\xC2\x62\x80\x63\x80\xBF\x64", "\xC0\xAF\xE0\x80\xBF\xF0\x81\x82\x41", "\xED\xA0\x80\xED\xBF\xBF\xED\xAF\x41",
		"\xF4\x91\x92\x93\xFF\x41\x80\xBF\x42", "\xE1\x80\xE2\xF0\x91\x92\xF1\xBF\x41",
	};
	const String[*] SCREENS = {
		"a\uFFFD\uFFFD\uFFFDb\uFFFDc\uFFFD\uFFFDd", "\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFDA", "\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFDA",
		"\uFFFD\uFFFD\uFFFD\uFFFD\uFFFDA\uFFFD\uFFFDB", "\uFFFD\uFFFD\uFFFD\uFFFDA",
	};
	foreach (i, input : INPUTS)
	{
		Terminal t;
		t.init(20, 1, 0);
		defer t.free();
		t.feed(input);
		screen::expect(&t, SCREENS[i]);
	}
}
