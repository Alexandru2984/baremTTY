module bt::tests::text_area @private;
import std::core::test;
import bt::demo;

<* The incremental layout has to match a computation from scratch. *>
fn void check_layout(TextArea* area)
{
	TextArea fresh;
	defer fresh.free();
	fresh.insert(area.text());
	fresh.layout(area.columns, (int)area.visible);
	test::eq(area.rows.len(), fresh.rows.len());
	for (sz i = 0; i < fresh.rows.len(); i++) test::eq(area.rows[i], fresh.rows[i]);
}

<* What Backspace does. *>
fn void erase(TextArea* area) => area.remove(area.previous(area.cursor), area.cursor);

module bt::tests::text_area @test;
import std::core::test;
import bt::demo, bt::tests::guarded;

fn void text_is_cleaned_up()
{
	TextArea area;
	defer area.free();
	test::eq(area.insert(""), false);
	test::eq(area.insert("\x1b\x07\x7f"), false);
	test::eq(area.insert("a\r\nb\rc\nd\te\x1b[0m\xff"), true);
	test::eq(area.text(), "a\nb\nc\nd    e[0m\uFFFD");
}

fn void erasing_removes_code_points()
{
	TextArea area;
	defer area.free();
	erase(&area);
	area.insert("aż\n€");
	erase(&area);
	test::eq(area.text(), "aż\n");
	erase(&area);
	test::eq(area.text(), "aż");
	erase(&area);
	test::eq(area.text(), "a");
	erase(&area);
	erase(&area);
	test::eq(area.text(), "");
}

fn void rows_wrap_and_break()
{
	TextArea area;
	defer area.free();
	area.layout(3, 2);
	test::eq(area.rows.len(), 1L);
	area.insert("ażcdef\n\ngh");
	area.layout(3, 2);
	test::eq(area.rows.len(), 4L);
	test::eq(area.row(0), "ażc");
	test::eq(area.row(1), "def");
	test::eq(area.row(2), "");
	test::eq(area.row(3), "gh");
	// A full last row is followed by an empty one for the cursor.
	area.insert("i");
	area.layout(3, 2);
	test::eq(area.rows.len(), 5L);
	test::eq(area.row(4), "");
	erase(&area);
	area.layout(3, 2);
	test::eq(area.rows.len(), 4L);
}

fn void incremental_layout_matches_a_full_one()
{
	TextArea area;
	defer area.free();
	Random random = { 7 };
	// Edits happen anywhere in the text, not only at its end.
	const String[*] PIECES = { "a", "ż", "€", "\n", "\n\n", "abcd", "abcdefghij", "ab\ncd" };
	for (int i = 0; i < 3000; i++)
	{
		uint choice = (uint)random.next();
		if (choice % 3)
		{
			area.insert(PIECES[(int)((choice >> 8) % (uint)PIECES.len)]);
		}
		else
		{
			erase(&area);
		}
		uint jump = (uint)random.next();
		if (jump % 4 == 0) area.click((sz)(jump >> 8) % 6, (sz)(jump >> 16) % 9);
		if (jump % 4 == 1) area.remove(area.cursor, area.next(area.cursor));
		if (jump % 64 == 2) area.set_cursor(0);
		if (jump % 64 == 3) area.set_cursor(area.text().len);
		int columns = i % 50 ? area.columns : 1 + (int)(choice >> 16) % 9;
		area.layout(columns ?: 4, 5);
		check_layout(&area);
		assert(area.cursor >= 0 && area.cursor <= area.text().len);
		if (area.cursor < area.text().len) assert(area.text()[area.cursor] & 0xC0 != 0x80, "inside of a character");
	}
}

fn void the_view_scrolls_within_the_text()
{
	TextArea area;
	defer area.free();
	for (int i = 0; i < 100; i++) area.insert("x\n");
	area.layout(10, 20);
	test::eq(area.rows.len(), 101L);
	test::eq(area.first_visible, 81L);
	area.scroll_by(-5);
	test::eq(area.first_visible, 76L);
	area.scroll_by(-1000);
	test::eq(area.first_visible, 0L);
	area.scroll_by(1000);
	test::eq(area.first_visible, 81L);
	area.scroll_to(sz::max);
	test::eq(area.first_visible, 81L);

	// The view stays where it is until the cursor is used.
	area.scroll_to(10);
	area.layout(10, 20);
	test::eq(area.first_visible, 10L);
	test::eq(area.cursor, 200L);
	area.insert("y");
	area.layout(10, 20);
	test::eq(area.first_visible, 81L);
}

fn void resizing_keeps_the_text_in_view()
{
	TextArea area;
	defer area.free();
	for (int i = 0; i < 50; i++) area.insert("0123456789\n");
	area.layout(10, 5);
	area.scroll_to(20);
	area.layout(5, 5);
	test::eq(area.rows.len(), 101L);
	test::eq(area.first_visible, 40L);
	area.layout(10, 5);
	test::eq(area.first_visible, 20L);
}

fn void the_thumb_shows_and_sets_the_position()
{
	TextArea area;
	defer area.free();
	area.layout(10, 20);
	test::eq(area.thumb(400).offset, 0);
	test::eq(area.thumb(400).length, 400);
	for (int i = 0; i < 99; i++) area.insert("x\n");
	area.layout(10, 20);
	test::eq(area.thumb(400).length, 80);
	test::eq(area.thumb(400).offset, 320);
	area.drag_thumb(400, -50);
	test::eq(area.first_visible, 0L);
	test::eq(area.thumb(400).offset, 0);
	area.drag_thumb(400, 160);
	test::eq(area.first_visible, 40L);
	test::eq(area.thumb(400).offset, 160);
	area.drag_thumb(400, 9999);
	test::eq(area.first_visible, 80L);
	// Long text keeps a thumb that can be grabbed, a tiny track does not overflow.
	for (int i = 0; i < 10000; i++) area.insert("x\n");
	area.layout(10, 20);
	test::eq(area.thumb(400).length, 24);
	test::eq(area.thumb(10).length, 10);
	area.drag_thumb(10, 5);
}

fn void text_is_edited_at_the_cursor()
{
	TextArea area;
	defer area.free();
	area.insert("ażc");
	area.set_cursor(area.previous(area.cursor));
	area.set_cursor(area.previous(area.cursor));
	test::eq(area.cursor, 1L);
	area.insert("€");
	test::eq(area.text(), "a€żc");
	area.remove(area.cursor, area.next(area.cursor));
	test::eq(area.text(), "a€c");
	erase(&area);
	test::eq(area.text(), "ac");
	test::eq(area.cursor, 1L);
	erase(&area);
	erase(&area);
	test::eq(area.text(), "c");
	area.set_cursor(area.next(area.next(0)));
	area.remove(area.cursor, area.next(area.cursor));
	test::eq(area.text(), "c");
}

fn void words_are_found()
{
	TextArea area;
	defer area.free();
	area.insert("ls  --all żółw/x_1\nend");
	sz[*] ends = { 2, 6, 9, 17, 18, 21, 25, 25 };
	sz offset;
	foreach (end : ends)
	{
		offset = area.word_after(offset);
		test::eq(offset, end);
	}
	sz[*] starts = { 22, 18, 17, 10, 6, 4, 0, 0 };
	foreach (start : starts)
	{
		offset = area.word_before(offset);
		test::eq(offset, start);
	}
}

fn void the_cursor_moves_between_rows()
{
	TextArea area;
	defer area.free();
	area.insert("abcdefgh\nż\nabcd");
	area.layout(5, 10);
	test::eq(area.rows.len(), 4L); // abcde fgh ż abcd
	area.set_cursor(4);
	test::eq(area.cursor_column(), 4L);
	area.move_rows(1);
	test::eq(area.cursor, 8L); // behind "fgh"
	area.move_rows(1);
	test::eq(area.cursor, 11L); // behind "ż"
	area.move_rows(1);
	test::eq(area.cursor, 16L); // the column from the start is kept
	area.move_rows(-100);
	test::eq(area.cursor, 4L);
	area.set_cursor(6);
	test::eq(area.cursor_row(), 1L);
	test::eq(area.line_start(6), 0L);
	test::eq(area.line_end(6), 8L);
	// The start of a wrapped row belongs to that row.
	area.set_cursor(5);
	test::eq(area.cursor_row(), 1L);
	test::eq(area.cursor_column(), 0L);
}

fn void clicks_find_the_character()
{
	TextArea area;
	defer area.free();
	area.insert("ażcdefgh\nxy");
	area.layout(5, 2);
	test::eq(area.first_visible, 1L);
	area.click(1, 1);
	test::eq(area.text()[area.cursor], 'y');
	area.click(0, 2);
	test::eq(area.text()[area.cursor], 'h');
	area.click(0, 50);
	test::eq(area.text()[area.cursor], '\n');
	area.click(9, 0);
	test::eq(area.cursor, area.text().len);
	area.scroll_to(0);
	area.click(0, 2);
	test::eq(area.text()[area.cursor], 'c');
	area.click(0, 50); // the last character of a row that goes on in the next one
	test::eq(area.text()[area.cursor], 'e');
	area.click(-3, -3);
	test::eq(area.cursor, 0L);
}

fn void the_view_follows_the_cursor()
{
	TextArea area;
	defer area.free();
	for (int i = 0; i < 100; i++) area.insert("x\n");
	area.layout(10, 20);
	area.move_rows(-19);
	area.layout(10, 20);
	test::eq(area.first_visible, 81L);
	area.move_rows(-1);
	area.layout(10, 20);
	test::eq(area.first_visible, 80L);
	area.set_cursor(0);
	area.layout(10, 20);
	test::eq(area.first_visible, 0L);
	area.scroll_to(50);
	area.move_rows(1);
	area.layout(10, 20);
	test::eq(area.first_visible, 1L);
	// A smaller view still contains it.
	area.move_rows(18);
	area.layout(10, 5);
	test::eq(area.first_visible, 15L);
}

<*
 Compares every edit with plain string concatenation. Inserting with DString.insert_chars_at()
 failed here only for some heap layouts, hence the many short runs with growing buffers.
*>
fn void edits_change_nothing_else()
{
	const String[*] PIECES = { "a", "żółw", "€", "\n", "0123456789012345678901234567890123456789" };
	Random random = { 11 };
	for (int run = 0; run < 100; run++)
	{
		TextArea area;
		defer area.free();
		for (int i = 0; i < 60; i++) @pool()
		{
			uint choice = (uint)random.next();
			area.layout(7, 5);
			area.click((sz)(choice >> 8) % 6, (sz)(choice >> 16) % 7);
			String before = area.text().tcopy();
			sz cursor = area.cursor;
			String expected;
			if (choice % 4)
			{
				String piece = PIECES[(int)((choice >> 24) % (uint)PIECES.len)];
				area.insert(piece);
				expected = string::tformat("%s%s%s", before[:cursor], piece, before[cursor..]);
			}
			else
			{
				sz end = area.word_after(cursor);
				area.remove(cursor, end);
				expected = string::tformat("%s%s", before[:cursor], before[end..]);
			}
			test::eq(area.text(), expected);
		};
	}
}
