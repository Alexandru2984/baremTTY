<* What is fuzzed: how inputs are made, how they are run and what has to hold afterwards. *>
module fuzz;
import std::io, std::math @norecurse;
import bt::term, bt::unicode, bt::input, bt::config, bt::ssh, bt::gfx, bt::cpu, bt::image, bt::tests::screen;

const Target[*] TARGETS = {
	{ "terminal", &run_terminal, &generate_operations },
	{ "split", &run_split, &generate_output },
	{ "utf8", &run_utf8, &generate_utf8 },
	{ "graphemes", &run_graphemes, &generate_bytes },
	{ "config", &run_config, &generate_config },
	{ "servers", &run_servers, &generate_servers },
	{ "ssh", &run_ssh, &generate_ssh },
	{ "keys", &run_keys, &generate_bytes },
	{ "clipboard", &run_clipboard, &generate_clipboard },
	{ "uris", &run_uris, &generate_uris },
	{ "canvas", &run_canvas, &generate_bytes },
	{ "pictures", &run_pictures, &generate_picture },
};

<* Reads numbers from an input, zeros after its end. *>
struct Reader
{
	char[] data;
	sz position;
}

fn char Reader.byte(&self) => self.position < self.data.len ? self.data[self.position++] : 0;
fn ushort Reader.word(&self) => (ushort)((uint)self.byte() << 8 | self.byte());
fn uint Reader.number(&self) => (uint)self.word() << 16 | self.word();
fn bool Reader.done(&self) => self.position >= self.data.len;
fn char[] Reader.bytes(&self, sz count)
{
	count = math::min(count, self.data.len - self.position);
	defer self.position += count;
	return self.data[self.position:count];
}

// ---- Terminal: output of a program mixed with everything the application does to the terminal ----

enum Operation : char
{
	FEED,
	RESIZE,
	SCROLL_VIEW,
	START_SELECTION,
	EXTEND_SELECTION,
	COPY,
	PASTE,
	MOUSE,
	KEY,
	SETTINGS,
	DRAWN,
	SEARCH,
}

<* An input is a size followed by operations: a kind, a length and that many bytes. *>
fn void run_terminal(char[] input)
{
	Reader reader = { .data = input };
	Terminal t;
	t.init(1 + reader.byte() % 100, 1 + reader.byte() % 40, reader.byte() % 60);
	defer t.free();
	// So little that images have to make room.
	t.images.max_bytes = 4000;
	DString out;
	out.init(mem);
	defer out.free();
	while (!reader.done())
	{
		Operation operation = Operation::from_ordinal(reader.byte() % Operation::len);
		sz length = reader.byte();
		Reader data = { .data = reader.bytes(length) };
		switch (operation)
		{
			case FEED:
				t.feed(data.data);
			case RESIZE:
				t.resize(1 + data.byte() % 120, 1 + data.byte() % 50);
			case SCROLL_VIEW:
				t.scroll_view((sz)(short)data.word());
			case START_SELECTION:
				t.start_selection(t.point_at(data.byte() % t.columns, data.byte() % t.rows), SelectionUnit::from_ordinal(data.byte() % 3));
			case EXTEND_SELECTION:
				t.extend_selection(t.point_at(data.byte() % t.columns, data.byte() % t.rows));
			case COPY:
				t.copy_selection(&out);
				t.distance_from_cursor(t.point_at(data.byte() % t.columns, data.byte() % t.rows));
				t.link_uri(t.link_at(data.byte() % t.columns, (sz)(data.byte() % t.rows) - t.view));
			case PASTE:
				t.encode_paste((String)data.data, &out);
			case MOUSE:
				t.encode_mouse(MouseAction::from_ordinal(data.byte() % MouseAction::len), data.byte() % 12, data.byte(), data.byte(), (Modifiers)data.byte(), &out);
			case KEY:
				KeyEvent event = key_event(&data);
				t.encode_key(&event, &out);
			case SETTINGS:
				char bits = data.byte();
				t.allow_clipboard = bits & 1 != 0;
				t.ambiguous_width = bits & 2 ? 2 : 1;
				t.set_cell_size(data.byte(), data.byte());
			case DRAWN:
				t.drawn();
			case SEARCH:
				search(&t, &data);
		}
		screen::check_invariants(&t);
		screen::check_images(&t);
		check_links(&t);
		assert(t.reply.len() < 1_000_000, "%d bytes of answers", t.reply.len());
		assert(t.clipboard.len() <= 1 << 20, "%d bytes for the clipboard", t.clipboard.len());
		t.reply.clear();
		out.clear();
	}
}

<* Every match has to be on existing lines, and what is found has to be found again from there. *>
fn void search(Terminal* t, Reader* data)
{
	char how = data.byte();
	Point from = { t.grid.pushed + (sz)(short)data.word(), data.byte() };
	Needle needle;
	needle.set((String)data.data[math::min(data.position, data.data.len)..]);
	Match match;
	if (t.find(&needle, from, how & 1 != 0, how & 2 != 0, &match))
	{
		assert(t.find_line(match.start.line) && t.find_line(match.end.line), "a match is on a line that does not exist");
		assert(!match.end.before(match.start) && match.end.x < t.columns);
		Match again;
		assert(t.find(&needle, match.start, true, true, &again));
		assert(again.start.line == match.start.line && again.start.x == match.start.x);
		if (how & 4) t.select_match(&match);
	}
	Match[20] visible;
	int count = t.visible_matches(&needle, &visible);
	foreach (&found : visible[:count])
	{
		assert(found.end.line >= t.grid.pushed - t.view && found.start.line < t.grid.pushed - t.view + t.rows);
	}
}

fn void check_links(Terminal* t)
{
	for (sz y = -t.grid.history; y < t.rows; y++)
	{
		Line* line = t.grid.line(y);
		foreach (&cell : line.cells[:line.used])
		{
			uint number = cell.flags >> term::LINK_SHIFT;
			if (number) assert(t.link_uri(number).len > 0, "a cell belongs to link %d, which does not exist", number);
		}
	}
}

fn void generate_operations(Random* random, DString* out)
{
	for (int i = 0; i < 3; i++) out.append_char((char)random.next());
	for (uint i = 0; i <= random.below(30); i++)
	{
		// Mostly output.
		Operation operation = random.below(3) ? Operation.FEED : Operation::from_ordinal(random.below(Operation::len));
		DString data;
		data.init(mem);
		defer data.free();
		if (operation == FEED)
		{
			generate_output(random, &data);
		}
		else
		{
			for (int j = 0; j < 12; j++) data.append_char((char)random.next());
			if (operation == SEARCH)
			{
				// Something that has a chance to be found.
				const String[*] COMMON = { "a", "b", " ", "0", "1", "e", "日", "\u0301", "A", "x" };
				data.chop(4);
				for (uint j = 0; j <= random.below(3); j++) data.append_string(COMMON[random.below(COMMON.len)]);
			}
		}
		sz length = math::min(data.len(), (sz)255);
		out.append_char((char)operation.ordinal);
		out.append_char((char)length);
		out.append_string(data.str_view()[:length]);
	}
}

const String[*] TEXTS = {
	"a", "hello world", "    ", "0123456789012345678901234567890123456789", "ăîșț", "e\u0301", "漢字", "한국어", "\u1112\u1161\u11ab",
	"👨‍👩‍👧‍👦", "🇷🇴", "🇷🇴🇫", "👋🏽", "❤️", "❤", "1️⃣", "क्षि", "\u200d", "\u0301\u0302", "\u200b", "\u00ad", "ﷺ", "─│┌█", "\ufe0f", "א ب",
	"\xC2", "\xE2\x82", "\xF0\x9F", "\x80", "\xFF", "\xED\xA0\x80", "\xF4\x90\x80\x80", "\xC0\xAF",
};
const String[*] CONTROLS = {
	"\n", "\r", "\r\n", "\t", "\b", "\a", "\x0B", "\x0C", "\x0E", "\x0F", "\x18", "\x1A", "\x00", "\x7F", "\e", "\e7", "\e8", "\eM", "\eD", "\eE", "\ec", "\eH",
	"\e=", "\e>", "\e(0", "\e(B", "\e)0", "\e#8", "\e#3", "\eP", "\e]", "\e_", "\eX", "\e^", "\e\\", "\e%G", "\e[", "\e[!p", "\e[?s", "\e[?r",
};
const String FINALS = "@ABCDEFGHIJKLMPSTXZ`abcdefghijklmnpqrstuvwxyz~";
const String[*] MODES = {
	"1", "5", "6", "7", "12", "25", "47", "1000", "1002", "1003", "1004", "1006", "1007", "1047", "1048", "1049", "2004", "2026", "2027", "4", "20", "3", "69",
};
const String[*] STRINGS = {
	"0;title", "2;ț\u0301", "4;1;?", "4;255;#ffffff;3;rgb:ff/00/1", "4;256;?", "10;?", "11;#123456", "12;rgb:ffff/0/1234", "104", "104;5", "110", "111", "112",
	"8;;https://example.org/a", "8;id=x;https://example.org/b", "8;;", "8;id=x:y=z;mailto:a@b", "8;;\xC8\x9B", "52;c;aGVsbG8=", "52;p;?", "52;cp;AAAA", "52;;!!!!",
	"$qm", "$qr", "$q q", "$q\"p", "+q544e", "+q436f;524742;zz", "+q", "133;A", "7;file://x/", "9;1;x",
};
const String[*] GRAPHICS = {
	"0", "1", "2", "3", "4", "4:3", "4:0", "4:9", "7", "9", "22", "24", "31", "38;5;196", "38;2;1;2;3", "38:2::1:2:3", "48:5:300", "58:2::1:2:3", "38;5", "38", "97", "107", "39;49", "",
};

const String[*] IMAGES = {
	"a=T,f=24,s=1,v=1;AAAA", "a=T,f=24,s=2,v=2,i=1,c=3,r=2;AAAAAAAAAAAAAAAA", "f=32,s=1,v=2,i=2;AAAAAAAAAAA=", "a=T,s=1,v=1,U=1,i=3,c=2,r=2;AAAAAA==", "f=24,s=30,v=1,i=1,m=1;AAAA",
	"m=1;AAAAAAAAAAAA", "m=0;AAAA", "a=p,i=1", "a=p,i=2,p=1,z=-1,C=1", "a=p,I=1,c=30,r=70", "a=d", "a=d,d=A", "a=d,d=I,i=1", "a=q,i=1,s=1,v=1,f=24;AAAA", "a=q,i=1,e=T,U=1",
	"f=24,s=2,v=2,o=z,i=4;eJxjZGJmhCEAAKAAGQ==", "f=100,i=5;iVBORw0KGgo=", "a=f,i=1",
};

<* A command for images, a sensible one or any keys. *>
fn void generate_image_command(Random* random, DString* out)
{
	out.append_string("\e_G");
	if (random.below(3))
	{
		out.append_string(random.pick(&IMAGES));
	}
	else
	{
		const String KEYS = "aCcdefhHIikmNOoPpQqrsStUuVvwXxYyzZ";
		for (uint i = 0; i <= random.below(6); i++)
		{
			char key = KEYS[(sz)random.below((uint)KEYS.len)];
			String value = random.pick({ "0", "1", "2", "3", "7", "24", "100", "2000", "65535", "4294967295", "-1", "-2147483648", "T", "p", "d", "z", "A", "I" });
			out.appendf("%s%c=%s", i ? "," : "", key, value);
		}
		out.append_string(random.pick({ "", ";", ";AAAA", ";AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", ";A", ";=" }));
	}
	out.append_string(random.pick({ "\e\\", "\e\\", "\e\\", "\e", "\x18", "" }));
}

<* Output with every kind of sequence, some cut off, some with absurd numbers. *>
fn void generate_output(Random* random, DString* out)
{
	const String[*] NUMBERS = { "", "0", "1", "2", "3", "5", "10", "39", "40", "79", "80", "255", "65535", "65536", "2147483648", "99999999999999999999" };
	for (uint i = 0; i <= random.below(12); i++)
	{
		sz start = out.len();
		switch (random.below(11))
		{
			case 0:
			case 1:
				for (uint j = 0; j <= random.below(6); j++) out.append_string(random.pick(&TEXTS));
			case 2:
				out.append_string(random.pick(&CONTROLS));
			case 3:
				out.appendf("\e[%s%s%s", random.pick({ "?", "", "?" }), random.pick(&MODES), random.pick({ "h", "l", "h", "l", "$p", "s", "r" }));
			case 4:
				out.append_string("\e[");
				for (uint j = 0; j <= random.below(4); j++) out.appendf("%s%s", j ? ";" : "", random.pick(&GRAPHICS));
				out.append_char('m');
			case 5:
				bool string_of_device = random.below(3) == 0;
				out.appendf("%s%s%s", string_of_device ? "\eP" : "\e]", random.pick(&STRINGS), random.pick({ "\a", "\e\\", "\e\\", "", "\x18", "\e" }));
			case 6:
				// Any number of any parameters.
				out.appendf("\e[%s", random.pick({ "", "", "", "?", ">", "<", "=" }));
				for (uint j = random.below(random.below(10) ? 4 : 40); j > 0; j--) out.appendf("%s%s", random.pick(&NUMBERS), random.pick({ ";", ";", ":" }));
				out.append_string(random.pick(&NUMBERS));
				out.append_string(random.pick({ "", "", "", "", " ", "!", "$", "\"", "$ " }));
				out.append_char(FINALS[(sz)random.below((uint)FINALS.len)]);
			case 8:
			case 9:
				generate_image_command(random, out);
			case 7:
				out.appendf("\e[%d;%d%c", random.below(60), random.below(130), FINALS[(sz)random.below((uint)FINALS.len)]);
			default:
				for (uint j = 0; j <= random.below(8); j++) out.append_char((char)random.next());
		}
		if (random.below(20) == 0) out.chop(start + (sz)random.below((uint)(out.len() - start) + 1));
	}
}

fn void generate_bytes(Random* random, DString* out)
{
	for (uint i = 0; i <= random.below(200); i++) out.append_char((char)random.next());
}

// ---- Dropped files: a shell must not find anything but arguments ----

fn void run_uris(char[] input)
{
	DString out;
	out.init(mem);
	defer out.free();
	int refused = term::append_uris((String)input, &out);
	String text = out.str_view();
	int entries;
	for (sz i = 0; i < text.len; i++)
	{
		char c = text[i];
		assert(c >= ' ' && c != 0x7F, "control character %d", c);
		assert(c != 0xC2 || i + 1 == text.len || text[i + 1] < 0x80 || text[i + 1] >= 0xA0, "C1 control character");
		if (c == '\\')
		{
			i++;
			assert(i < text.len && text[i] >= ' ' && text[i] < 0x7F && !text[i].is_alnum(), "nothing to escape");
			continue;
		}
		assert(!"!\"#$&'()*;<=>?[]^`{|}~".contains_char(c), "'%c' is not escaped", c);
		if (c == ' ') entries++;
	}
	int lines = 1;
	foreach (c : input) if (c == '\n') lines++;
	assert(entries + refused <= lines, "%d entries of %d lines", entries, lines);
}

fn void generate_uris(Random* random, DString* out)
{
	const String[*] PARTS = {
		"file://", "file:///", "localhost", "/", "%", "%0A", "%0d", "%1B", "%5C", "%27", "%C2", "%9b", "%E4%B8%96", "\r\n", "\n", "\r", "#", " ", "'", "\"", "\\", "$(", ")", ";", "a", "Z", "~", "https:", "\xC2", "\x85", "\x1b",
	};
	for (uint i = 0; i <= random.below(30); i++)
	{
		if (random.below(10))
		{
			out.append_string(PARTS[random.below(PARTS.len)]);
		}
		else
		{
			out.append_char((char)random.next());
		}
	}
}

// ---- The same output in pieces has the same result ----

fn void run_split(char[] input)
{
	Terminal whole;
	Terminal pieces;
	whole.init(20, 6, 30);
	pieces.init(20, 6, 30);
	defer whole.free();
	defer pieces.free();
	whole.allow_clipboard = pieces.allow_clipboard = true;
	whole.feed(input);
	// The size of the pieces depends on the input, so it can be mutated too.
	for (sz i = 0; i < input.len;)
	{
		sz length = math::min(1 + (sz)(input[i] & 3), input.len - i);
		pieces.feed(input[i:length]);
		i += length;
	}
	screen::check_invariants(&whole);
	screen::expect_same_cells(&whole, &pieces);
	screen::expect_same_text(&whole, &pieces);
	assert(whole.cursor.x == pieces.cursor.x && whole.cursor.y == pieces.cursor.y, "the cursor is somewhere else");
	assert(whole.reply.str_view() == pieces.reply.str_view(), "other answers");
	assert(whole.clipboard.str_view() == pieces.clipboard.str_view(), "another clipboard");
	assert(whole.title() == pieces.title(), "another title");
	screen::check_images(&whole);
	assert(whole.images.images.len() == pieces.images.images.len() && whole.images.bytes == pieces.images.bytes, "other images");
	foreach (i, &placement : whole.images.placements)
	{
		Placement* other = &pieces.images.placements[i];
		assert(placement.line == other.line && placement.column == other.column && placement.z == other.z, "placement %d is somewhere else", i);
	}
}

// ---- UTF-8, compared with a decoder that follows table 3-7 of the Unicode Standard word by word ----

<* Length of the well-formed character at the start, or of the part that U+FFFD replaces, negative. *>
fn sz well_formed(char[] data)
{
	const char[5][*] TABLE = { // first bytes, range of the second, length
		{ 0x00, 0x7F, 0, 0, 1 }, { 0xC2, 0xDF, 0x80, 0xBF, 2 }, { 0xE0, 0xE0, 0xA0, 0xBF, 3 }, { 0xE1, 0xEC, 0x80, 0xBF, 3 }, { 0xED, 0xED, 0x80, 0x9F, 3 },
		{ 0xEE, 0xEF, 0x80, 0xBF, 3 }, { 0xF0, 0xF0, 0x90, 0xBF, 4 }, { 0xF1, 0xF3, 0x80, 0xBF, 4 }, { 0xF4, 0xF4, 0x80, 0x8F, 4 },
	};
	foreach (row : TABLE)
	{
		if (data[0] < row[0] || data[0] > row[1]) continue;
		for (sz i = 1; i < row[4]; i++)
		{
			if (i >= data.len) return -i;
			char low = i == 1 ? row[2] : 0x80;
			char high = i == 1 ? row[3] : 0xBF;
			if (data[i] < low || data[i] > high) return -i;
		}
		return row[4];
	}
	return -1;
}

fn void run_utf8(char[] input)
{
	DString raw;
	DString clean;
	raw.init(mem);
	clean.init(mem);
	defer raw.free();
	defer clean.free();
	foreach (c : input) if (c >= 0x20 && c != 0x7F) raw.append_char(c);
	// A character cut off by the end is still waiting for its rest, so end it.
	raw.append_char('.');
	char[] rest = raw.str_view();
	while (rest.len)
	{
		sz length = well_formed(rest);
		if (length > 0)
		{
			clean.append_string((String)rest[:length]);
			rest = rest[length..];
		}
		else
		{
			clean.append_string("\uFFFD");
			rest = rest[-length..];
		}
	}
	Terminal a;
	Terminal b;
	a.init(30, 40, 200);
	b.init(30, 40, 200);
	defer a.free();
	defer b.free();
	a.feed(raw.str_view());
	b.feed(clean.str_view());
	screen::check_invariants(&a);
	screen::expect_same_cells(&a, &b);
	screen::expect_same_text(&a, &b);
}

fn void generate_utf8(Random* random, DString* out)
{
	const char[*] BYTES = { 0x80, 0x8F, 0x90, 0x9F, 0xA0, 0xBF, 0xC0, 0xC1, 0xC2, 0xDF, 0xE0, 0xE1, 0xEC, 0xED, 0xEE, 0xEF, 0xF0, 0xF1, 0xF3, 0xF4, 0xF5, 0xFF, 'a' };
	for (uint i = 0; i <= random.below(60); i++)
	{
		switch (random.below(4))
		{
			case 0:  out.append_string(random.pick(&TEXTS));
			case 1:  out.append_char32((Char32)(random.below(2) ? 0x20 + random.below(0xD000) : 0x10000 + random.below(0x100000)));
			default: out.append_char(BYTES[random.below(BYTES.len)]);
		}
	}
}

// ---- Clusters, compared with the rules of UAX #29 applied to the whole text ----

fn bool extends(BreakClass c) => c == EXTEND || c == EXTEND_CONJUNCT || c == LINKER;

<* Whether there is a boundary before position `i`, 0 < i < classes.len. *>
fn bool breaks_before(BreakClass[] classes, sz i)
{
	BreakClass a = classes[i - 1];
	BreakClass b = classes[i];
	if (a == CR && b == LF) return false;                                        // GB3
	if (a == CONTROL || a == CR || a == LF) return true;                         // GB4
	if (b == CONTROL || b == CR || b == LF) return true;                         // GB5
	if (a == HANGUL_L && (b == HANGUL_L || b == HANGUL_V || b == HANGUL_LV || b == HANGUL_LVT)) return false; // GB6
	if ((a == HANGUL_LV || a == HANGUL_V) && (b == HANGUL_V || b == HANGUL_T)) return false; // GB7
	if ((a == HANGUL_LVT || a == HANGUL_T) && b == HANGUL_T) return false;       // GB8
	if (extends(b) || b == ZWJ) return false;                                    // GB9
	if (b == SPACING || a == PREPEND) return false;                         // GB9a, GB9b
	if (b == CONSONANT)                                                          // GB9c
	{
		bool linked;
		sz j = i - 1;
		while (j >= 0 && (classes[j] == EXTEND_CONJUNCT || classes[j] == LINKER || classes[j] == ZWJ))
		{
			if (classes[j] == LINKER) linked = true;
			j--;
		}
		if (linked && j >= 0 && classes[j] == CONSONANT) return false;
	}
	if (a == ZWJ && b == PICTOGRAPHIC)                                           // GB11
	{
		sz j = i - 2;
		while (j >= 0 && extends(classes[j])) j--;
		if (j >= 0 && classes[j] == PICTOGRAPHIC) return false;
	}
	if (a == REGIONAL && b == REGIONAL)                                          // GB12, GB13
	{
		sz count;
		for (sz j = i - 1; j >= 0 && classes[j] == REGIONAL; j--) count++;
		if (count % 2 == 1) return false;
	}
	return true;                                                                 // GB999
}

fn void run_graphemes(char[] input)
{
	if (!input.len) return;
	BreakClass[] classes = mem::new_array(BreakClass, input.len);
	defer mem::free(classes);
	foreach (i, c : input) classes[i] = BreakClass::from_ordinal(c % BreakClass::len);
	Segmenter segmenter;
	segmenter.start(classes[0]);
	for (sz i = 1; i < classes.len; i++)
	{
		bool joins = segmenter.joins(classes[i]);
		assert(joins != breaks_before(classes, i), "wrong boundary at %d between %s and %s", i, classes[i - 1], classes[i]);
	}
}

// ---- Settings ----

fn void run_config(char[] input) => @pool()
{
	Problems problems;
	problems.text.init(tmem);
	Config config = config::defaults();
	config.parse((String)input, "fuzz", &problems);
	foreach (line : ((String)input).tsplit("\n")) config.override(line, &problems);
	assert(config.font_size >= config::MIN_FONT_SIZE && config.font_size <= config::MAX_FONT_SIZE);
	assert(config.scrollback >= 0 && config.scrollback <= config::MAX_SCROLLBACK);
	assert(config.padding >= 0 && config.padding <= config::MAX_PADDING);
	assert(config.columns >= 1 && config.columns <= config::MAX_COLUMNS && config.rows >= 1 && config.rows <= config::MAX_COLUMNS);
	assert(config.frame_limit >= 0 && config.frame_limit <= config::MAX_FRAME_LIMIT);
	assert(config.foreground <= 0xFFFFFF && config.background <= 0xFFFFFF);
	assert(config.term.len > 0 && config.font_family.len > 0);
	assert(!config.term.contains("/"));
}

fn void generate_config(Random* random, DString* out)
{
	const String[*] NAMES = {
		"family", "size", "fallback", "ligatures", "color_emoji", "foreground", "palette", "style", "blink", "lines", "padding", "columns", "rows",
		"program", "arguments", "term", "ambiguous_width", "input_method", "clipboard_write", "backend", "cpu_path", "frame_limit", "frame_log", "x",
	};
	const String[*] TABLES = { "font", "colors", "cursor", "scrollback", "window", "shell", "unicode", "keyboard", "security", "renderer", "diagnostics", "" };
	const String[*] VALUES = {
		"\"a\"", "'b'", "\"\\u00e9\"", "\"\\U0001F600\"", "\"\\", "\"", "\"\"\"", "1", "-1", "20", "1_000", "99999999999999999999", "+5", "1.5", "true", "false", "maybe",
		"[]", "[\"a\"]", "[\"a\", 'b',]", "[ # x\n \"a\"\n]", "[", "[1]", "\"#ffffff\"", "\"bar\"", "\"wide\"", "\"auto\"", "", "# x", "{ a = 1 }",
	};
	for (uint i = 0; i <= random.below(20); i++)
	{
		if (random.below(4) == 0) out.appendf("[%s]\n", random.pick(&TABLES));
		if (random.below(10) == 0) out.appendf("%s.", random.pick(&TABLES));
		out.appendf("%s = %s%s", random.pick(&NAMES), random.pick(&VALUES), random.pick({ "\n", "\n", "\n", "\r\n", " ", " # comment\n" }));
	}
}

// ---- Servers ----

fn Server[] read_servers(String text)
{
	Problems problems;
	problems.text.init(tmem);
	return ssh::parse_servers(text, "fuzz", &problems);
}

<* Nothing that `ssh` could take for an option, or a shell for a command. *>
fn void check_command(String[] command)
{
	assert(command[0] == "ssh" && command[^2] == "--" && command[^1].len > 0 && command[^1][0] != '-');
	foreach (word : command) foreach (c : word) assert(c >= ' ' && c != 0x7F, "control character %d", c);
	foreach (c : command[^1]) assert(!" '`\"$\\;&<>|(){}*?!".contains_char(c), "'%c' in an address", c);
}

<* Every server can be changed or removed, and the others stay as they are. *>
fn void run_servers(char[] input) => @pool()
{
	String text = (String)input;
	Server[] servers = read_servers(text);
	foreach (&server : servers[:math::min(servers.len, (sz)20)])
	{
		check_command(server.command(true));
		assert(ssh::valid_name(server.name));
		Server[] same = read_servers(server.table());
		// Without any setting there is nothing to write.
		assert(same.len == (server.by_name && !server.colored ? 0 : 1), "it cannot be written");
		if (same.len) check_same(server, &same[0]);
		Server changed = *server;
		changed.port = 77;
		changed.address = "changed";
		changed.by_name = false;
		foreach (table : (String[]) { changed.table(), "" })
		{
			Server[] after = read_servers(ssh::replace_table(text, server.name, table));
			assert(after.len == servers.len - (table.len ? 0 : 1), "%d servers have become %d", servers.len, after.len);
			foreach (&other : servers)
			{
				int index = ssh::find(after, other.name);
				if (other == server)
				{
					assert((index < 0) == !table.len);
					if (index >= 0) check_same(&changed, &after[index]);
					continue;
				}
				assert(index >= 0, "another server is gone");
				check_same(other, &after[index]);
			}
		}
	}
}

fn void check_same(Server* a, Server* b)
{
	assert(a.name == b.name && a.address == b.address && a.user == b.user && a.port == b.port && a.key == b.key && a.colored == b.colored && a.color == b.color && a.by_name == b.by_name);
}

fn void generate_servers(Random* random, DString* out)
{
	const String[*] TABLES = { "[a]", "[b]", "[\"a\"]", "[ 'b' ]", "[\"c d\"]", "[\"\\\"\"]", "[\"ü\"]", "[a", "[]", "[-x]", "[\"-x\"]", "[\"\\u0001\"]", "[a] x", "[a] # x" };
	const String[*] NAMES = { "address", "address", "address", "user", "port", "key", "color", "x" };
	const String[*] VALUES = {
		"\"web\"", "\"::1\"", "\"203.0.113.7\"", "\"-x\"", "\"a b\"", "\"root\"", "22", "0", "65535", "65536", "\"/key\"", "'~/\"key\"'", "\"key\"", "\"#ff0000\"", "\"#ff\"", "\"\"", "true", "\"",
		"[\n[a]\n]", "[\"a\",\n[b]", "[\n\"[a]\"\n]",
	};
	if (random.below(20) == 0) out.append_string("\xEF\xBB\xBF");
	for (uint i = 0; i <= random.below(25); i++)
	{
		if (random.below(4) == 0) out.appendf("%s%s", random.pick(&TABLES), random.pick({ "\n", "\n", "\r\n" }));
		if (random.below(10) == 0) out.append_string(random.pick({ "\n", "# x\n", "  ", "=", "\r" }));
		out.appendf("%s = %s%s", random.pick(&NAMES), random.pick(&VALUES), random.pick({ "\n", "\n", "\n", "\r\n", " ", " # comment\n", "" }));
	}
}

<* The configuration of `ssh` and, line by line, what somebody could have typed. *>
fn void run_ssh(char[] input) => @pool()
{
	String text = (String)input;
	SshConfig config;
	config.init();
	// Includes are left alone, because they would read files.
	config.parse(text, "/nowhere", ssh::MAX_DEPTH);
	foreach (name : config.names)
	{
		Server server = config.describe(name);
		check_command(server.command(false));
		assert(!server.address.len || ssh::valid_address(server.address));
	}
	foreach (line : text.tsplit("\n"))
	{
		Server server;
		if (ssh::parse_destination(line, &server))
		{
			check_command(server.command(true));
			Server again;
			assert(ssh::parse_destination(server.destination(), &again), "%s is not understood", server.destination());
			assert(again.address == server.address && again.user == server.user && (again.port ?: 22) == (server.port ?: 22));
		}
		Login login;
		if (!ssh::read_login(line.tsplit(" "), &login)) continue;
		// The same again has to be the same.
		Login second;
		assert(ssh::read_login(login.command, &second) && second.command.len == login.command.len);
		foreach (i, word : login.command) assert(word == second.command[i]);
	}
}

fn void generate_ssh(Random* random, DString* out)
{
	const String[*] WORDS = {
		"Host", "host", "HostName", "User", "Port", "Match", "ServerAliveInterval", "ssh", "ssh", "=", "*", "?", "!web", "web", "web", "db", "%h", "%h.example.org", "root@web", "web:22", "ssh://web/", "[::1]:2222", "::1", "2222", "\"a b\"", "\"", "#",
		"-p", "-p22", "-l", "-vA", "-i", "-o", "-oUser=x", "RemoteCommand=x", "-L", "-N", "--", "-", "-t", "x", "",
	};
	for (uint i = 0; i <= random.below(60); i++)
	{
		out.append_string(random.pick(&WORDS));
		out.append_string(random.pick({ " ", " ", " ", " ", "\n", "\n  ", "\t", "=", "" }));
	}
}

// ---- Keys ----

fn KeyEvent key_event(Reader* reader)
{
	const uint[*] KEYSYMS = {
		'a', 'A', '1', '!', ' ', 0x1b1 /* ą */, 0x1000219, input::KEY_RETURN, input::KEY_TAB, input::KEY_BACK_TAB, input::KEY_BACKSPACE, input::KEY_ESCAPE,
		input::KEY_UP, input::KEY_HOME, input::KEY_DELETE, input::KEY_F1, input::KEY_F5, input::KEY_F12, input::KEY_F35, input::KEY_SHIFT_LEFT, input::KEY_CAPS_LOCK,
		input::KEY_NUM_LOCK, 0xffab /* KP_Add */, 0xffb5 /* KP_5 */, 0xff9d /* KP_Begin */, 0xfe03 /* ISO_Level3_Shift */, 0,
	};
	const uint[*] CHARACTERS = { 0, 'a', 'A', '1', 'i', '[', 0x103, 0x4e00, 0x1F600, 0x10FFFF };
	KeyEvent event = {
		.keysym = reader.byte() & 0x80 ? reader.word() : KEYSYMS[reader.byte() % KEYSYMS.len],
		.code = reader.byte(),
		.plain_keysym = KEYSYMS[reader.byte() % KEYSYMS.len],
		.unshifted = CHARACTERS[reader.byte() % CHARACTERS.len],
		.shifted = CHARACTERS[reader.byte() % CHARACTERS.len],
		.us_layout = CHARACTERS[reader.byte() % CHARACTERS.len],
		.modifiers = (Modifiers)(char)(reader.byte() & 0x3F),
	};
	char bits = reader.byte();
	event.pressed = bits & 1 != 0;
	event.repeated = event.pressed && bits & 2;
	if (bits & 4)
	{
		String text = TEXTS[reader.byte() % 13];
		event.text_length = (int)math::min(text.len, (sz)input::KEY_TEXT_CAPACITY);
		event.text_buffer[:event.text_length] = text[:event.text_length];
	}
	return event;
}

fn void run_keys(char[] input)
{
	Reader reader = { .data = input };
	Terminal t;
	t.init(10, 3, 0);
	defer t.free();
	DString out;
	out.init(mem);
	defer out.free();
	while (!reader.done())
	{
		@pool()
		{
			switch (reader.byte() % 8)
			{
				case 0: t.feed(string::tformat("\e[>%du", reader.byte()));
				case 1: t.feed(string::tformat("\e[<%du", reader.byte()));
				case 2: t.feed(string::tformat("\e[=%d;%du", reader.byte(), reader.byte() % 5));
				case 3: t.feed(string::tformat("\e[?%d%s", reader.byte() % 2 ? 1049 : 1, reader.byte() % 2 ? "h" : "l"));
				default: break;
			}
		};
		KeySettings* settings = t.key_settings();
		assert(settings.flags < 32, "unknown flags %d", settings.flags);
		KeyEvent event = key_event(&reader);
		out.clear();
		t.encode_key(&event, &out);
		assert(out.len() < 200, "%d bytes for a key", out.len());
		if (!event.pressed && !(settings.flags & 2)) assert(!out.len(), "a release without being asked for");
		t.reply.clear();
	}
}

// ---- Clipboard: whatever is sent, only text reaches the clipboard ----

fn void run_clipboard(char[] input)
{
	Terminal t;
	t.init(10, 3, 0);
	defer t.free();
	t.feed("\e]52;c;");
	t.feed(input);
	t.feed("\a\e]52;c;?\a");
	assert(!t.wants_clipboard && !t.wants_primary && !t.clipboard.len(), "written without permission");
	t.allow_clipboard = true;
	t.feed("\e]52;c;");
	t.feed(input);
	t.feed("\a");
	String text = t.clipboard.str_view();
	for (sz i = 0; i < text.len;)
	{
		assert(text[i] != 0, "NUL in the clipboard");
		sz length = well_formed(((char[])text)[i..]);
		assert(length > 0, "malformed UTF-8 in the clipboard");
		i += length;
	}
	// Pasted text cannot end the paste early.
	DString out;
	out.init(mem);
	defer out.free();
	t.feed("\e[?2004h");
	t.encode_paste((String)input, &out);
	String pasted = out.str_view();
	foreach (c : pasted[6..^7]) assert(c >= ' ' || c == '\t' || c == '\r', "control character %02x was pasted", c);
}

fn void generate_clipboard(Random* random, DString* out)
{
	const String ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
	const String[*] SAMPLES = { "aGVsbG8=", "yJvE", "AA==", "/w==", "aGVsbG8", "=", "====", "\e[201~", "\n", "\x9b", "a\r\nb" };
	for (uint i = 0; i <= random.below(6); i++)
	{
		if (random.below(3)) out.append_string(random.pick(&SAMPLES));
		for (uint j = random.below(40); j > 0; j--) out.append_char(ALPHABET[(sz)random.below((uint)ALPHABET.len)]);
	}
}

// ---- Drawing: all kernels agree with plain arithmetic, and nothing is written outside ----

fn int coordinate(Reader* reader)
{
	const int[*] EXTREMES = { int::min, int::min + 1, int::max, int::max - 1, -1, 0, 1, 1 << 30, -(1 << 30) };
	char kind = reader.byte();
	if (kind < 40) return EXTREMES[kind % EXTREMES.len];
	return (int)reader.byte() - 100;
}

fn void run_canvas(char[] input)
{
	const int MARGIN = 64;
	const uint GUARD = 0x5AA55AA5;
	Reader reader = { .data = input };
	int width = 1 + reader.byte() % 90;
	int height = 1 + reader.byte() % 40;
	int stride = width + reader.byte() % 20;
	int size = stride * height;
	uint features = cpu::detect();
	uint[][3] pixels;
	Framebuffer[3] targets;
	Canvas[3] canvases;
	int count;
	foreach (path : CpuPath::values)
	{
		KernelSet? kernels = gfx::kernels_for(path, features);
		if (catch kernels) continue;
		pixels[count] = mem::new_array(uint, (sz)size + 2 * MARGIN);
		foreach (&pixel : pixels[count]) *pixel = GUARD;
		char[] bytes = ((char*)pixels[count].ptr)[MARGIN * 4 : size * 4];
		targets[count] = gfx::wrap(bytes, width, height, stride * 4)!!;
		canvases[count] = { &targets[count], kernels };
		count++;
	}
	defer foreach (buffer : pixels[:count]) mem::free(buffer);
	char[] mask = mem::new_array(char, 40 * 40);
	uint[] image = mem::new_array(uint, 40 * 40);
	defer mem::free(mask);
	defer mem::free(image);
	foreach (i, &c : mask) *c = (char)(i * 37);
	// Premultiplied: no channel exceeds alpha.
	foreach (i, &c : image) *c = (uint)(i * 53 & 0xFF) << 24 | (uint)(i * 53 & 0xFF) >> 1;

	while (!reader.done())
	{
		int operation = reader.byte() % 5;
		Rect rect = { coordinate(&reader), coordinate(&reader), coordinate(&reader), coordinate(&reader) };
		uint color = reader.number();
		int thickness = reader.byte() % 5;
		int side = reader.byte() % 41;
		foreach (&canvas : canvases[:count])
		{
			switch (operation)
			{
				case 0:  canvas.fill_rect(rect, color);
				case 1:  canvas.blend_rect(rect, color);
				case 2:  canvas.outline(rect, color, thickness);
				case 3:  canvas.draw_mask(rect.x, rect.y, mask, side, 40, color);
				default: canvas.draw_image(rect.x, rect.y, image, side, 40, (char)color);
			}
		}
		for (int i = 1; i < count; i++) assert(pixels[0] == pixels[i], "%s draws something else", canvases[i].kernels.name);
	}
	foreach (i, pixel : pixels[0])
	{
		sz inside = (sz)i - MARGIN;
		bool visible = inside >= 0 && inside < size && inside % stride < width;
		if (!visible) assert(pixel == GUARD, "written outside at %d", inside);
	}
}

// ---- Pictures from programs: any bytes are refused or become pixels, which can be scaled ----

const char[*] PNG_FILE = b64"iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAGElEQVR4nGP4z8DwHwwZ/gNJIGAAsxgaAKT1DHVCtaJWAAAAAElFTkSuQmCC";

fn void run_pictures(char[] input)
{
	Reader reader = { .data = input };
	char kind = reader.byte();
	int width = 1 + reader.byte() % 60;
	int height = 1 + reader.byte() % 60;
	int columns = 1 + reader.byte() % width;
	Bitmap? bitmap;
	switch (kind % 3)
	{
		case 0:
			bitmap = image::from_png(input[math::min(reader.position, input.len)..], 1 << 20);
		case 1:
			bitmap = image::from_bytes(input[math::min(reader.position, input.len)..], reader.byte(), reader.byte(), kind & 4 ? 3 : 4);
		default:
			char[]? data = image::inflate(input[math::min(reader.position, input.len)..], 1 + (sz)reader.word());
			if (try data) mem::free(data.ptr);
			return;
	}
	if (catch bitmap) return;
	defer bitmap.free();
	foreach (pixel : bitmap.pixels)
	{
		uint alpha = pixel >> 24;
		assert((pixel >> 16 & 0xFF) <= alpha && (pixel >> 8 & 0xFF) <= alpha && (pixel & 0xFF) <= alpha, "%x is not premultiplied", pixel);
		assert(!bitmap.opaque || alpha == 255);
	}
	Picture picture = { bitmap.pixels.ptr, bitmap.width, bitmap.height, bitmap.width };
	uint[] scaled = mem::new_array(uint, (sz)columns * height);
	defer mem::free(scaled.ptr);
	gfx::scale_rows(scaled, columns, picture, width, height, 0, kind & 8 != 0);
	// One row on its own is the same.
	int row = kind % height;
	uint[] alone = mem::new_array(uint, columns);
	defer mem::free(alone.ptr);
	gfx::scale_rows(alone, columns, picture, width, height, row, kind & 8 != 0);
	foreach (x, pixel : alone) assert(pixel == scaled[(sz)row * columns + x], "another pixel in row %d", row);
	foreach (pixel : scaled) assert(!bitmap.opaque || pixel >> 24 == 255, "%x has a hole", pixel);
}

<* A PNG file, mostly with something changed, or just bytes. *>
fn void generate_picture(Random* random, DString* out)
{
	char kind = (char)random.next();
	out.append_char(kind);
	for (int i = 0; i < 3; i++) out.append_char((char)random.next());
	if (kind % 3)
	{
		if (kind % 3 == 1)
		{
			out.append_char((char)random.below(9));
			out.append_char((char)random.below(9));
		}
		generate_bytes(random, out);
		return;
	}
	char[PNG_FILE.len] data = PNG_FILE;
	for (uint i = random.below(3); i > 0; i--) data[random.below(data.len)] = (char)random.next();
	out.append_string((String)&data);
}
