module bt::tests::preedit @test;
import std::core::test;
import bt::app @public;

fn void clusters_stay_together()
{
	Preedit preedit;
	preedit.set("日e\u0301👨‍👩‍👧x\n", 3, 6, 1);
	test::eq(preedit.part_count, 4);
	int[4] widths = { 2, 1, 2, 1 };
	foreach (i, width : widths) test::eq(preedit.parts[i].width, width);
	test::eq(preedit.parts[1].count, 2);
	test::eq(preedit.caret, 1);
	assert(!preedit.parts[0].marked && preedit.parts[1].marked && !preedit.parts[2].marked);
	preedit.set("", 0, 0, 1);
	assert(!preedit.active());
}

fn void the_caret_can_be_anywhere()
{
	Preedit preedit;
	preedit.set("にほん", 9, 9, 1);
	test::eq(preedit.caret, 3);
	preedit.set("にほん", 0, 0, 1);
	test::eq(preedit.caret, 0);
	// Hidden, inside of a character, and beyond the end.
	int[3] nowhere = { -1, 1, 100 };
	foreach (position : nowhere)
	{
		preedit.set("にほん", position, position, 1);
		test::eq(preedit.caret, -1);
	}
}

fn void it_moves_to_the_left_if_there_is_no_room()
{
	Preedit preedit;
	preedit.set("にほん", 9, 9, 1);
	PreeditPlace place = preedit.place(5, 80);
	test::eq(place.column, 5);
	test::eq(place.caret, 11);
	place = preedit.place(79, 80);
	test::eq(place.column, 74);
	// Longer than the row: the beginning is left out, and there is a column for the caret.
	place = preedit.place(3, 4);
	test::eq(place.column, 0);
	test::eq(place.first, 2);
	test::eq(place.caret, 2);
	place = preedit.place(0, 1);
	test::eq(place.first, 3);
	test::eq(place.caret, 0);
}

fn void long_and_broken_text_is_harmless()
{
	Preedit preedit;
	DString text;
	text.init(mem);
	defer text.free();
	for (int i = 0; i < 1000; i++) text.append_string("日");
	preedit.set(text.str_view(), 3000, 3000, 1);
	test::eq(preedit.part_count, app::MAX_PREEDIT);
	assert(preedit.place(0, 80).first <= app::MAX_PREEDIT);
	text.clear();
	for (int i = 0; i < 1000; i++) text.append_string("\u0301");
	preedit.set(text.str_view(), 0, 1, 1);
	test::eq(preedit.part_count, 1);
	preedit.set("a\xff\xfe", 0, 0, 1);
	test::eq(preedit.part_count, 1);
}
