module bt::tests::unicode @test;
import std::core::test;
import bt::unicode @public;

fn void widths_of_characters()
{
	foreach (c : (uint[*]){ 'a', 0xE9, 0xAD, 0x20AC, 0xE0B0, 0x1F1E6, 0x0600, 0x2500 }) test::eq(unicode::width(c), 1);
	foreach (c : (uint[*]){ 0x4E16, 0xAC00, 0x1100, 0x1F600, 0xFF21, 0x3000, 0x2FFFD }) test::eq(unicode::width(c), 2);
	foreach (c : (uint[*]){ 0x0301, 0x200D, 0x200B, 0xFE0F, 0x20E3, 0x1160, 0x11A8, 0xE0067 }) test::eq(unicode::width(c), 0);
	// Wide in East Asian fonts only.
	test::eq(unicode::width_of(unicode::properties(0x20AC), 2), 2);
	test::eq(unicode::width_of(unicode::properties('a'), 2), 1);
}

fn void variations_apply_to_some_characters()
{
	foreach (c : (uint[*]){ '#', '1', 0x2764, 0x263A, 0x1F44D }) test::eq(unicode::has_variations(c), true);
	foreach (c : (uint[*]){ 'a', 0x4E16, 0x1F600 }) test::eq(unicode::has_variations(c), false);
}

fn void numbers_beyond_unicode_are_harmless()
{
	test::eq(unicode::properties(uint::max), unicode::properties(0x10FFFF));
}

const char[] BREAK_TEST = $embed("../data/GraphemeBreakTest.txt");

fn void the_official_break_test_passes() => @pool()
{
	int count;
	foreach (line : ((String)BREAK_TEST).split(tmem, "\n"))
	{
		if (try comment = line.index_of_char('#')) line = line[:comment];
		line = line.trim();
		if (!line.len) continue;
		assert(check_line(line), "wrong boundaries in: %s", line);
		count++;
	}
	test::eq(count, 1093);
}

<*
 Runs through all states that texts of up to four characters lead to. The table must not rule out a
 pair that the rules join, and should not list one that they never join.
*>
fn void the_table_agrees_with_the_rules()
{
	const N = BreakClass::len;
	uint[N] joined;
	for (int text = 0; text < N * N * N * N; text++)
	{
		Segmenter s;
		s.start(BreakClass::from_ordinal(text % N));
		for (int rest = text / N; rest; rest /= N)
		{
			BreakClass next = BreakClass::from_ordinal(rest % N);
			if (s.has_no_break(next)) joined[s.previous.ordinal] |= 1u << next.ordinal;
			s.joins(next);
		}
	}
	const uint ALL = (1u << N) - 1;
	foreach (i, set : joined) assert(set == unicode::MAY_JOIN[i] & ALL, "%d: %x %x", i, set, unicode::MAY_JOIN[i] & ALL);
}

<* Found by tests/fuzz, the official test has nothing like them. *>
fn void rare_boundaries()
{
	// The first half of a flag after a Prepend character still waits for the second one.
	Segmenter s;
	s.start(PREPEND);
	assert(s.joins(REGIONAL) && s.joins(REGIONAL) && !s.joins(REGIONAL) && s.joins(REGIONAL));
	// Two ZWJ do not connect emoji, and neither does one with something behind it.
	s.start(PICTOGRAPHIC);
	assert(s.joins(ZWJ) && s.joins(ZWJ) && !s.joins(PICTOGRAPHIC));
	s.start(PICTOGRAPHIC);
	assert(s.joins(ZWJ) && s.joins(EXTEND) && !s.joins(PICTOGRAPHIC));
	s.start(PICTOGRAPHIC);
	assert(s.joins(EXTEND) && s.joins(ZWJ) && s.joins(PICTOGRAPHIC));
}

fn void clusters_are_what_a_reader_sees()
{
	const String[*] SINGLE = {
		"e\u0301", "a\u0306\u0301", "각", "\u1100\u1161\u11A8", "क्षि", "நி", "\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466",
		"\U0001F44D\U0001F3FD", "\U0001F1F7\U0001F1F4", "1\uFE0F\u20E3", "\u2764\uFE0F", "بِ",
		"\U0001F3F4\U000E0067\U000E0062\U000E0065\U000E006E\U000E0067\U000E007F",
	};
	foreach (text : SINGLE) test::eq(count(text), 1);
	test::eq(count("ăîșț"), 4);
	test::eq(count("\U0001F1F7\U0001F1F4\U0001F1EB\U0001F1F7"), 2);
	test::eq(count("日本語"), 3);
	test::eq(count("한국어"), 3);
}

<* Counts the clusters of a text. *>
module bt::tests::unicode @private;
import std::core::string, std::core::string::conv;
import bt::unicode;

fn int count(String text)
{
	Segmenter segmenter = { .previous = CONTROL };
	int clusters;
	Char32[] codepoints = text.to_utf32(mem)!!;
	defer mem::free(codepoints.ptr);
	foreach (c : codepoints) if (!segmenter.joins(unicode::class_of(unicode::properties(c)))) clusters++;
	return clusters;
}

<* A line of the official test: code points separated by whether there is a boundary. *>
fn bool check_line(String line)
{
	Segmenter segmenter = { .previous = CONTROL };
	bool boundary;
	bool first = true;
	foreach (item : line.split(tmem, " "))
	{
		item = item.trim("\t\r ");
		switch (item)
		{
			case "":  continue;
			case "÷": boundary = true;
			case "×": boundary = false;
			default:
				uint c = item.to_uint(16)!!;
				bool joins = segmenter.joins(unicode::class_of(unicode::properties(c)));
				if (!first && joins == boundary) return false;
				first = false;
		}
	}
	return !first;
}
