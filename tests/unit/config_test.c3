module bt::tests::config @test;
import std::core::test;
import bt::config, bt::app, bt::term, bt::gfx, bt::platform;

fn void an_empty_file_gives_the_defaults()
{
	Loaded loaded = load("");
	test::eq(loaded.problems, "");
	test::eq(loaded.config.font_size, config::DEFAULT_FONT_SIZE);
	test::eq(loaded.config.foreground, term::DEFAULT_FOREGROUND);
	test::eq(loaded.config.palette[1], term::initial_color(1));
	assert(!loaded.config.clipboard_write, "programs may write to the clipboard by default");
}

fn void all_settings()
{
	Loaded loaded = load(`
# A comment
[font]
family = "JetBrains Mono"   # another one
size = 18
fallback = [ "Noto Sans CJK JP",
	'Noto Sans',  # the last comma is optional
]
ligatures = true
color_emoji = false

[colors]
foreground = "#ffffff"
background = "#000000"
cursor = "#00FF00"
selection = "#123456"
palette = ["#000000", "#000001", "#000002", "#000003", "#000004", "#000005", "#000006", "#000007",
           "#000008", "#000009", "#00000a", "#00000b", "#00000c", "#00000d", "#00000e", "#00000f"]

[cursor]
style = "bar"
blink = true

[scrollback]
lines = 50_000

[window]
padding = 0
columns = 80
rows = 24

[shell]
program = "/bin/sh"
arguments = ["-l"]
term = "xterm-baremtty"

[unicode]
ambiguous_width = "wide"

[security]
clipboard_write = true
open_links = false
image_files = true

[renderer]
backend = "software"
cpu_path = "sse2"
frame_limit = 60

[diagnostics]
enabled = true
frame_log = "/tmp/frames.csv"
`);
	test::eq(loaded.problems, "");
	Config* c = &loaded.config;
	test::eq(c.font_family, "JetBrains Mono");
	test::eq(c.font_size, 18);
	test::eq(c.font_fallback.len, 2L);
	test::eq(c.font_fallback[1], "Noto Sans");
	assert(c.ligatures && !c.color_emoji && c.cursor_blink && c.wide_ambiguous && c.clipboard_write && !c.open_links && c.image_files && c.diagnostics);
	test::eq(c.foreground, 0xFFFFFFu);
	test::eq(c.background, 0u);
	test::eq(c.cursor_color, 0x00FF00u);
	test::eq(c.selection, 0x123456u);
	test::eq(c.palette[15], 15u);
	test::eq(c.cursor_shape, CursorShape.BAR);
	test::eq(c.scrollback, 50_000);
	test::eq(c.padding, 0);
	test::eq(c.columns, 80);
	test::eq(c.rows, 24);
	test::eq(c.shell, "/bin/sh");
	test::eq(c.shell_arguments[0], "-l");
	test::eq(c.term, "xterm-baremtty");
	assert(c.force_cpu_path);
	test::eq(c.cpu_path, CpuPath.SSE2);
	test::eq(c.frame_limit, 60);
	test::eq(c.frame_log, "/tmp/frames.csv");
}

<* Every mistake is reported with its line, and everything else still counts. *>
fn void mistakes_are_reported_and_skipped()
{
	Loaded loaded = load(`[font]
size = 500
size = 20
colour = 1
family = Mono
ligatures = "yes"
family = "a
[colors]
foreground = "red"
background = "#12345"
palette = ["#000000"]
[cursor
style = "bar"
[cursor]
style = "round"
blink = true true
shape
[window]
padding = -1
rows = 1.5
columns = 99999999999999999999
[wrong]
[shell]
term = "../x"
program = ""
[font]
size = 21
`);
	String expected = `test:2: font.size: expected a number from 6 to 72
test:3: font.size was already set, the first value counts
test:4: there is no setting font.colour
test:5: font.family: strings need quotation marks
test:6: font.ligatures: expected true or false
test:7: font.family: the closing quotation mark is missing
test:9: colors.foreground: expected a color like "#4fc3f7"
test:10: colors.background: expected a color like "#4fc3f7"
test:11: colors.palette: expected 16 colors instead of 1
test:12: expected a table like [font]
test:15: cursor.style: expected one of: block, underline, bar
test:16: cursor.blink: unexpected text after the value
test:17: expected a setting like size = 15
test:19: window.padding: expected a number from 0 to 100
test:20: window.rows: only whole numbers are supported
test:21: window.columns: the number is too large
test:24: shell.term: not the name of a terminal
test:25: shell.program: the text is empty
test:27: font.size was already set, the first value counts
`;
	test::eq(loaded.problems, expected);
	test::eq(loaded.config.font_size, config::DEFAULT_FONT_SIZE);
	test::eq(loaded.config.foreground, term::DEFAULT_FOREGROUND);
	test::eq(loaded.config.term, "xterm-256color");
	test::eq(loaded.config.cursor_shape, CursorShape.BLOCK);
}

fn void strings()
{
	String[2][*] cases = {
		{ `"plain"`, "plain" },
		{ `"a\"b\\c\td"`, "a\"b\\c\td" },
		{ `'C:\path "x"'`, `C:\path "x"` },
		{ `"\u00e9\U0001F600"`, "é😀" },
		{ `"ăîșț 漢字"`, "ăîșț 漢字" },
	};
	foreach (c : cases)
	{
		Loaded loaded = load(string::tformat("font.x = 1\n[font]\nfamily = %s", c[0]));
		test::eq(loaded.config.font_family, c[1]);
	}
	String[*] bad = { `"a\n"`, `"a\x1b"`, `"\ud800"`, `"\u12"`, `"""a"""`, "\"a\x1b\"", `"a\`, `"\u001b"`, "[\"a\" \"b\"]", `["a"`, `[1]`, `2024-01-01`, "{}" };
	foreach (text : bad)
	{
		Loaded loaded = load(string::tformat("[font]\nfamily = %s", text));
		assert(loaded.problems.len > 0, "accepted: %s", text);
		test::eq(loaded.config.font_family, "monospace");
	}
}

fn void unreadable_files_are_ignored_as_a_whole()
{
	Loaded broken = load("[font]\nsize = 20\n# \xFF\n");
	test::eq(broken.problems, "test:3: not valid UTF-8, the file is ignored\n");
	test::eq(broken.config.font_size, config::DEFAULT_FONT_SIZE);
	test::eq(load("\xEF\xBB\xBF[font]\r\nsize = 20\r\n").config.font_size, 20);

	Problems problems;
	problems.text.init(tmem);
	Config config = config::defaults();
	assert(!config.load("/nonexistent/config.toml", false, &problems));
	test::eq(problems.count, 0);
	config.load("/nonexistent/config.toml", true, &problems);
	test::eq(problems.count, 1);
	// Never ends.
	config.load("/dev/zero", true, &problems);
	test::eq(problems.count, 2);
	assert(problems.text.str_view().contains("larger than 64 KiB"));
	config.load("/dev", true, &problems);
	test::eq(problems.count, 3);
}

<* Whatever is in the file, reading it ends and never fails an assertion. *>
fn void damaged_files_are_survived()
{
	const String SAMPLE = "[font]\nfamily = \"a\\u00e9\" # x\nfallback = ['a', \"b\"]\nsize = 1_0\n[colors]\ncursor=\"#ffffff\"\n";
	const String INSERTED = "\"'[]=#\\\n,-u9\t\r ";
	for (sz i = 0; i <= SAMPLE.len; i++) @pool()
	{
		load(SAMPLE[:i]);
		if (i == SAMPLE.len) break;
		load(string::tformat("%s%s", SAMPLE[:i], SAMPLE[i + 1..]));
		foreach (c : INSERTED) load(string::tformat("%s%c%s", SAMPLE[:i], c, SAMPLE[i..]));
	};
}

fn void the_command_line_has_the_last_word()
{
	String message;
	Options options = app::parse_options({ "--no-config", "--set=font.family=DejaVu Sans Mono", "--set=font.size=30", "--set=cursor.blink=true",
	                                       "--set=font.fallback=['a', 'b']", "--font-size=31" }, &message)!!;
	Problems problems;
	problems.text.init(tmem);
	options.load_config(&problems);
	test::eq(problems.count, 0);
	test::eq(options.config.font_family, "DejaVu Sans Mono");
	test::eq(options.config.font_size, 31);
	test::eq(options.config.cursor_blink, true);
	test::eq(options.config.font_fallback.len, 2L);

	String[*] bad = { "--set", "--set=", "--set=x", "--set=font.size", "--set=font.size=", "--set=font.size=0", "--set=a.b=1", "--set=font.fallback=[1]", "--config", "--no-config=1" };
	foreach (argument : bad)
	{
		message = "";
		test::@error(app::parse_options({ argument }, &message), app::INVALID_ARGUMENTS);
		assert(message.len > 0, "no message for %s", argument);
	}
}

fn void the_example_contains_the_defaults()
{
	Loaded loaded = load((String)$embed("../../docs/config.example.toml"));
	test::eq(loaded.problems, "");
	Config expected = config::defaults();
	Config* actual = &loaded.config;
	test::eq(actual.font_family, expected.font_family);
	test::eq(actual.font_size, expected.font_size);
	test::eq(actual.ligatures, expected.ligatures);
	test::eq(actual.color_emoji, expected.color_emoji);
	test::eq(actual.foreground, expected.foreground);
	test::eq(actual.background, expected.background);
	test::eq(actual.cursor_color, expected.cursor_color);
	test::eq(actual.selection, expected.selection);
	foreach (i, color : expected.palette) test::eq(actual.palette[i], color);
	test::eq(actual.cursor_shape, expected.cursor_shape);
	test::eq(actual.cursor_blink, expected.cursor_blink);
	test::eq(actual.scrollback, expected.scrollback);
	test::eq(actual.padding, expected.padding);
	test::eq(actual.columns, expected.columns);
	test::eq(actual.rows, expected.rows);
	test::eq(actual.term, expected.term);
	test::eq(actual.wide_ambiguous, expected.wide_ambiguous);
	test::eq(actual.clipboard_write, expected.clipboard_write);
	test::eq(actual.open_links, expected.open_links);
	test::eq(actual.force_cpu_path, expected.force_cpu_path);
	test::eq(actual.frame_limit, expected.frame_limit);
	test::eq(actual.diagnostics, expected.diagnostics);
}

fn void resets_return_to_the_configured_look()
{
	Terminal t;
	t.init(10, 2, 0);
	defer t.free();
	Defaults defaults = { .palette = term::initial_palette(), .cursor_shape = BAR, .cursor_blink = true };
	defaults.palette.background = 0x112233;
	defaults.palette.colors[3] = 0x445566;
	t.use_defaults(defaults);
	t.feed("\e[2 q\e]11;#ffffff\a\e]4;3;#ffffff\a");
	test::eq(t.cursor_shape, CursorShape.BLOCK);
	test::eq(t.cursor_blink, false);
	t.feed("\e[0 q\e]111\a\e]104;3\a");
	test::eq(t.cursor_shape, CursorShape.BAR);
	test::eq(t.cursor_blink, true);
	test::eq(t.palette.background, 0x112233u);
	test::eq(t.palette.colors[3], 0x445566u);
	t.feed("\e[4 q\e]11;#ffffff\a\ec");
	test::eq(t.cursor_shape, CursorShape.BAR);
	test::eq(t.palette.background, 0x112233u);
	t.feed("\e[3 q\eP$q q\e\\\e[?12$p\e[?12h\e[?12$p");
	test::eq(t.reply.str_view(), "\eP1$r3 q\e\\\e[?12;2$y\e[?12;1$y");
}

fn void scales_are_rounded_once()
{
	Scale scale = { 150 }; // 125%
	test::eq(scale.pixels(8), 10);
	test::eq(scale.pixels(1), 1);
	test::eq(scale.pixels(15), 19);
	test::eq(scale.ceiling(), 2);
	test::eq(platform::whole_scale(2).pixels(17), 34);
	test::eq(platform::whole_scale(3).ceiling(), 3);
	test::eq(scale.factor(), 1.25);
	test::eq((Scale){ 180 }.pixels(3), 5);
}

module bt::tests::config @private;
import bt::config;

struct Loaded
{
	Config config;
	String problems;
}

fn Loaded load(String text)
{
	Problems problems;
	problems.text.init(tmem);
	Loaded loaded = { .config = config::defaults() };
	loaded.config.parse(text, "test", &problems);
	loaded.problems = problems.text.str_view();
	return loaded;
}
