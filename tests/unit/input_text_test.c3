module bt::tests::input_text @test;
import std::core::test;
import bt::app @public;

fn void clusters_stay_together()
{
	InputText input;
	input.set("日e\u0301👨‍👩‍👧x\n", 3, 6, 1);
	test::eq(input.part_count, 4);
	int[4] widths = { 2, 1, 2, 1 };
	foreach (i, width : widths) test::eq(input.parts[i].width, width);
	test::eq(input.parts[1].count, 2);
	test::eq(input.caret, 1);
	assert(!input.parts[0].marked && input.parts[1].marked && !input.parts[2].marked);
	input.set("", 0, 0, 1);
	assert(!input.active());
}

fn void the_caret_can_be_anywhere()
{
	InputText input;
	input.set("にほん", 9, 9, 1);
	test::eq(input.caret, 3);
	input.set("にほん", 0, 0, 1);
	test::eq(input.caret, 0);
	// Hidden, inside of a character, and beyond the end.
	int[3] nowhere = { -1, 1, 100 };
	foreach (position : nowhere)
	{
		input.set("にほん", position, position, 1);
		test::eq(input.caret, -1);
	}
}

fn void it_moves_to_the_left_if_there_is_no_room()
{
	InputText input;
	input.set("にほん", 9, 9, 1);
	TextPlace place = input.place(5, 80);
	test::eq(place.column, 5);
	test::eq(place.caret, 11);
	place = input.place(79, 80);
	test::eq(place.column, 74);
	// Longer than the row: the beginning is left out, and there is a column for the caret.
	place = input.place(3, 4);
	test::eq(place.column, 0);
	test::eq(place.first, 2);
	test::eq(place.caret, 2);
	place = input.place(0, 1);
	test::eq(place.first, 3);
	test::eq(place.caret, 0);
}

fn void long_and_broken_inputis_harmless()
{
	InputText input;
	DString text;
	text.init(mem);
	defer text.free();
	for (int i = 0; i < 1000; i++) text.append_string("日");
	input.set(text.str_view(), 3000, 3000, 1);
	test::eq(input.part_count, app::MAX_INPUT_TEXT);
	assert(input.place(0, 80).first <= app::MAX_INPUT_TEXT);
	text.clear();
	for (int i = 0; i < 1000; i++) text.append_string("\u0301");
	input.set(text.str_view(), 0, 1, 1);
	test::eq(input.part_count, 1);
	input.set("a\xff\xfe", 0, 0, 1);
	test::eq(input.part_count, 1);
}
