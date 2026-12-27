module bt::tests::search @private;
import std::core::test;
import bt::term @public;

struct Searched
{
	Terminal t;
	Needle needle;
	Match match;
}

fn void Searched.open(&self, int columns, int rows, String output)
{
	self.t.init(columns, rows, 100);
	self.t.feed(output);
}

fn bool Searched.find(&self, String text, Point from, bool backwards = true, bool inclusive = true)
{
	self.needle.set(text);
	return self.t.find(&self.needle, from, backwards, inclusive, &self.match);
}

fn void Searched.expect(&self, sz line, int from, sz end_line, int to, int source = $$LINE)
{
	Match m = self.match;
	bool same = m.start.line == line && m.start.x == from && m.end.line == end_line && m.end.x == to;
	assert(same, "line %d: found %d,%d to %d,%d", source, m.start.line, m.start.x, m.end.line, m.end.x);
}

const Point END = { 1_000_000, 1000 };

module bt::tests::search @test;
import std::core::test;
import bt::term @public;

fn void small_letters_find_capital_ones()
{
	Searched s;
	s.open(40, 5, "Error: ȘTIRE Ünï ΑΒΓ Жук error");
	defer s.t.free();
	assert(s.find("error", END));
	s.expect(0, 25, 0, 29);
	assert(s.find("error", { 0, 24 }));
	s.expect(0, 0, 0, 4);
	assert(s.find("știre", END) && s.find("ünï", END) && s.find("αβγ", END) && s.find("жук", END));
	// A capital letter means what it says.
	assert(s.find("Error", END));
	s.expect(0, 0, 0, 4);
	assert(!s.find("ERROR", END) && !s.find("Știre", END));
}

fn void the_search_goes_round()
{
	Searched s;
	s.open(20, 3, "one two\r\ntwo\r\nthree\r\nfour\r\ntwo two");
	defer s.t.free();
	test::eq(s.t.grid.history, (sz)2);
	int[2][*] expected = { { 4, 4 }, { 4, 0 }, { 1, 0 }, { 0, 4 }, { 4, 4 } };
	assert(s.find("two", END));
	foreach (i, place : expected)
	{
		s.expect(place[0], place[1], place[0], place[1] + 2);
		assert(s.find("two", s.match.start, inclusive: false));
	}
	assert(s.find("two", { 4, 4 }, backwards: false, inclusive: false));
	s.expect(0, 4, 0, 6);
	// The only one is found again.
	assert(s.find("three", { 2, 0 }, inclusive: false));
	s.expect(2, 0, 2, 4);
	assert(!s.find("five", END) && !s.find("", END));
}

fn void wrapped_lines_and_wide_characters_are_no_obstacle()
{
	Searched s;
	s.open(5, 4, "abcdefgh\r\n12日本x\r\nend");
	defer s.t.free();
	assert(s.find("defg", END));
	s.expect(0, 3, 1, 1);
	assert(s.find("2日本x", END));
	s.expect(2, 1, 3, 2);
	assert(s.find("日", END));
	s.expect(2, 2, 2, 3);
	// Not from one line to another.
	assert(!s.find("gh1", END) && !s.find("xend", END));
}

fn void clusters_are_compared_by_their_characters()
{
	Searched s;
	s.open(40, 3, "cafe\u0301 👨‍👩‍👧 x");
	defer s.t.free();
	assert(s.find("e\u0301 👨‍👩‍👧", END));
	s.expect(0, 3, 0, 6);
	assert(s.find("cafe", END));
	assert(!s.find("cafe\u0300", END) && !s.find("👩", END));
}

fn void visible_matches_include_cut_ones()
{
	Searched s;
	s.open(4, 3, "ababab\r\nab\r\nx\r\nab");
	defer s.t.free();
	// The first row is in the history now: ab|ab, ab, x, ab
	Match[8] found;
	s.needle.set("ab");
	s.t.view = 0;
	int count = s.t.visible_matches(&s.needle, &found);
	test::eq(count, 2);
	test::eq(found[0].start.line, (sz)2);
	s.t.scroll_view(1);
	count = s.t.visible_matches(&s.needle, &found);
	test::eq(count, 2);
	s.needle.set("bab");
	count = s.t.visible_matches(&s.needle, &found);
	s.t.scroll_view(1);
	count = s.t.visible_matches(&s.needle, &found);
	test::eq(count, 1);
	count = s.t.visible_matches(&s.needle, found[:0]);
	test::eq(count, 0);
	s.needle.set("babab");
	s.t.scroll_view(-1);
	// It begins one row above the visible ones.
	count = s.t.visible_matches(&s.needle, &found);
	test::eq(count, 1);
	test::eq(found[0].start.line, (sz)0);
}

fn void a_match_can_be_copied()
{
	Searched s;
	s.open(6, 3, "say hello there");
	defer s.t.free();
	assert(s.find("HELLO".to_lower_copy(tmem), END));
	s.t.select_match(&s.match);
	DString out;
	out.init(mem);
	defer out.free();
	s.t.copy_selection(&out);
	test::eq(out.str_view(), "hello");
}
