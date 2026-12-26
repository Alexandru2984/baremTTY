module bt::tests::text_area @private;
import std::core::test;
import bt::app;

<* The incremental layout has to match a computation from scratch. *>
fn void check_layout(TextArea* area)
{
	TextArea fresh;
	defer fresh.free();
	fresh.append(area.text());
	fresh.layout(area.columns, (int)area.visible);
	test::eq(area.rows.len(), fresh.rows.len());
	for (sz i = 0; i < fresh.rows.len(); i++) test::eq(area.rows[i], fresh.rows[i]);
}

module bt::tests::text_area @test;
import std::core::test;
import bt::app, bt::tests::guarded;

fn void text_is_cleaned_up()
{
	TextArea area;
	defer area.free();
	test::eq(area.append(""), false);
	test::eq(area.append("\x1b\x07\x7f"), false);
	test::eq(area.append("a\r\nb\rc\nd\te\x1b[0m\xff"), true);
	test::eq(area.text(), "a\nb\nc\nd    e[0m\uFFFD");
}

fn void erasing_removes_code_points()
{
	TextArea area;
	defer area.free();
	area.erase();
	area.append("aż\n€");
	area.erase();
	test::eq(area.text(), "aż\n");
	area.erase();
	test::eq(area.text(), "aż");
	area.erase();
	test::eq(area.text(), "a");
	area.erase();
	area.erase();
	test::eq(area.text(), "");
}

fn void rows_wrap_and_break()
{
	TextArea area;
	defer area.free();
	area.layout(3, 2);
	test::eq(area.rows.len(), 1L);
	area.append("ażcdef\n\ngh");
	area.layout(3, 2);
	test::eq(area.rows.len(), 4L);
	test::eq(area.row(0), "ażc");
	test::eq(area.row(1), "def");
	test::eq(area.row(2), "");
	test::eq(area.row(3), "gh");
	// A full last row is followed by an empty one for the cursor.
	area.append("i");
	area.layout(3, 2);
	test::eq(area.rows.len(), 5L);
	test::eq(area.row(4), "");
	area.erase();
	area.layout(3, 2);
	test::eq(area.rows.len(), 4L);
}

fn void incremental_layout_matches_a_full_one()
{
	TextArea area;
	defer area.free();
	Random random = { 7 };
	const String[*] PIECES = { "a", "ż", "€", "\n", "\n\n", "abcd", "abcdefghij", "ab\ncd" };
	for (int i = 0; i < 3000; i++)
	{
		uint choice = (uint)random.next();
		if (choice % 3)
		{
			area.append(PIECES[(int)((choice >> 8) % (uint)PIECES.len)]);
		}
		else
		{
			area.erase();
		}
		int columns = i % 50 ? area.columns : 1 + (int)(choice >> 16) % 9;
		area.layout(columns ?: 4, 5);
		check_layout(&area);
	}
}

fn void the_view_scrolls_within_the_text()
{
	TextArea area;
	defer area.free();
	for (int i = 0; i < 100; i++) area.append("x\n");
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

	// The view stays where it is until something is typed.
	area.scroll_to(10);
	area.layout(10, 20);
	test::eq(area.first_visible, 10L);
	area.append("y");
	area.layout(10, 20);
	test::eq(area.first_visible, 81L);
}

fn void resizing_keeps_the_text_in_view()
{
	TextArea area;
	defer area.free();
	for (int i = 0; i < 50; i++) area.append("0123456789\n");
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
	for (int i = 0; i < 99; i++) area.append("x\n");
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
	for (int i = 0; i < 10000; i++) area.append("x\n");
	area.layout(10, 20);
	test::eq(area.thumb(400).length, 24);
	test::eq(area.thumb(10).length, 10);
	area.drag_thumb(10, 5);
}
