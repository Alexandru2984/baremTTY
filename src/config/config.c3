<*
 The settings of the user: `$XDG_CONFIG_HOME/baremtty/config.toml`. The file is only read, never
 written, and nothing in it is run except for the shell it names.

 A mistake never keeps the terminal from starting. It is reported with its line, and the setting
 keeps its default value. docs/configuration.md describes all of them.
*>
module bt::config;
import std::core::log, std::io, std::math, std::os::env, libc;
import bt::term, bt::gfx;

const int MIN_FONT_SIZE = 6;
const int MAX_FONT_SIZE = 72;
const int DEFAULT_FONT_SIZE = 15;
const int MAX_SCROLLBACK = 1_000_000;
const int MAX_PADDING = 100;
const int MAX_COLUMNS = 1000;
const int MAX_FRAME_LIMIT = 1000;
const int MAX_PROBLEMS @private = 50;

struct Config
{
	String font_family;
	int font_size;
	String[] font_fallback;
	bool ligatures;
	bool color_emoji;

	uint foreground;
	uint background;
	uint cursor_color;
	uint selection;
	uint[16] palette;

	CursorShape cursor_shape;
	bool cursor_blink;

	int scrollback;
	int padding;
	int columns;
	int rows;

	<* Empty for the shell of the user. *>
	String shell;
	String[] shell_arguments;
	String term;

	bool input_method;
	bool wide_ambiguous;
	bool clipboard_write;
	bool image_files;
	bool open_links;

	<* Kernels are chosen by the features of the CPU unless a path is forced. *>
	bool force_cpu_path;
	CpuPath cpu_path;
	<* Frames per second, 0 for as many as the display shows. *>
	int frame_limit;

	bool diagnostics;
	String frame_log;

	<* The settings that were given, to find duplicates. *>
	String[MAX_SETTINGS] seen;
	int seen_count;
}

const int MAX_SETTINGS @private = 64;

fn Config defaults()
{
	Config config = {
		.font_family = "monospace",
		.font_size = DEFAULT_FONT_SIZE,
		.color_emoji = true,
		.input_method = true,
		.foreground = term::DEFAULT_FOREGROUND,
		.background = term::DEFAULT_BACKGROUND,
		.cursor_color = term::DEFAULT_CURSOR,
		.selection = 0x2F4C6E,
		.scrollback = 10_000,
		.padding = 8,
		.columns = 100,
		.rows = 30,
		.term = "xterm-256color",
		.open_links = true,
	};
	for (int i = 0; i < 16; i++) config.palette[i] = term::initial_color(i);
	return config;
}

<* Mistakes, one per line. *>
struct Problems
{
	DString text;
	int count;
}

<* @param line : "0 if it did not come from a file" *>
macro void Problems.add(&self, String name, int line, String format, args...)
{
	if (self.count++ < MAX_PROBLEMS)
	{
		if (line)
		{
			self.text.appendf("%s:%d: ", name, line);
		}
		else
		{
			self.text.appendf("%s: ", name);
		}
		self.text.appendf(format, ...args);
		self.text.append_char('\n');
	}
}

<*
 Reads settings from the text of a file. Strings of the result are allocated with the temp allocator.
 @param name : "Only used in messages"
*>
fn void Config.parse(&self, String text, String name, Problems* problems)
{
	if (text.starts_with("\xEF\xBB\xBF")) text = text[3..];
	for (sz i = 0; i < text.len;)
	{
		sz size = text.len - i;
		if (catch conv::utf8_to_char32(&text[i], &size))
		{
			problems.add(name, line_of(text, i), "not valid UTF-8, the file is ignored");
			return;
		}
		i += size;
	}
	Reader reader = { .text = text, .line = 1 };
	String table;
	bool known_table = true;
	while (!reader.at_end())
	{
		if (reader.finish_line())
		{
			reader.skip_line();
			continue;
		}
		int line = reader.line;
		if (reader.peek() == '[')
		{
			reader.position++;
			reader.skip_spaces();
			table = reader.key();
			reader.skip_spaces();
			bool closed = reader.peek() == ']';
			if (closed) reader.position++;
			known_table = closed && table.len && reader.finish_line();
			if (!known_table) problems.add(name, line, "expected a table like [font]");
			reader.skip_line();
			continue;
		}
		String key = reader.key();
		reader.skip_spaces();
		if (!key.len || reader.peek() != '=')
		{
			problems.add(name, line, "expected a setting like size = 15");
			reader.skip_line();
			continue;
		}
		reader.position++;
		reader.skip_spaces();
		Value? value = reader.value();
		if (catch value)
		{
			problems.add(name, reader.line, "%s.%s: %s", table, key, reader.problem);
			reader.skip_line();
			continue;
		}
		if (!reader.finish_line())
		{
			problems.add(name, reader.line, "%s.%s: unexpected text after the value", table, key);
			reader.skip_line();
			continue;
		}
		if (known_table) self.set(string::tformat("%s.%s", table, key), &value, name, line, problems, true);
		reader.skip_line();
	}
}

fn int line_of(String text, sz position) @private
{
	int line = 1;
	foreach (c : text[:position]) if (c == '\n') line++;
	return line;
}

<*
 A setting from the command line, `table.key=value`. In contrast to the file, strings need no
 quotation marks.
*>
fn void Config.override(&self, String argument, Problems* problems)
{
	const String NAME = "--set";
	sz? separator = argument.index_of_char('=');
	if (catch separator)
	{
		problems.add(NAME, 0, "expected table.key=value instead of '%s'", argument);
		return;
	}
	String key = argument[:separator].trim();
	String text = argument[separator + 1..].trim();
	Reader reader = { .text = text, .line = 1 };
	Value? value = reader.value();
	bool complete = @ok(value) && reader.finish_line() && reader.at_end();
	Value plain = { .kind = STRING, .text = text };
	if (!complete)
	{
		if (text.len && (text[0] == '"' || text[0] == '\'' || text[0] == '['))
		{
			problems.add(NAME, 0, "%s: %s", key, reader.problem.len ? reader.problem : "unexpected text after the value");
			return;
		}
		if (!text.len)
		{
			problems.add(NAME, 0, "%s: a value is missing", key);
			return;
		}
	}
	else
	{
		plain = value!!;
	}
	self.set(key, &plain, NAME, 0, problems, false);
}

<* Applies one setting if it is valid. *>
fn void Config.set(&self, String key, Value* value, String name, int line, Problems* problems, bool once)
{
	if (once)
	{
		foreach (seen : self.seen[:self.seen_count])
		{
			if (seen != key) continue;
			problems.add(name, line, "%s was already set, the first value counts", key);
			return;
		}
		if (self.seen_count < MAX_SETTINGS) self.seen[self.seen_count++] = key;
	}
	Setting setting = { .value = value, .key = key, .name = name, .line = line, .problems = problems };
	switch (key)
	{
		case "font.family":            setting.string(&self.font_family, 200);
		case "font.size":              setting.number(&self.font_size, MIN_FONT_SIZE, MAX_FONT_SIZE);
		case "font.fallback":          setting.list(&self.font_fallback);
		case "font.ligatures":         setting.boolean(&self.ligatures);
		case "font.color_emoji":       setting.boolean(&self.color_emoji);
		case "colors.foreground":      setting.color(&self.foreground);
		case "colors.background":      setting.color(&self.background);
		case "colors.cursor":          setting.color(&self.cursor_color);
		case "colors.selection":       setting.color(&self.selection);
		case "colors.palette":         setting.palette(&self.palette);
		case "cursor.style":
			int choice = setting.choice({ "block", "underline", "bar" });
			if (choice >= 0) self.cursor_shape = CursorShape::from_ordinal(choice);
		case "cursor.blink":           setting.boolean(&self.cursor_blink);
		case "scrollback.lines":       setting.number(&self.scrollback, 0, MAX_SCROLLBACK);
		case "window.padding":         setting.number(&self.padding, 0, MAX_PADDING);
		case "window.columns":         setting.number(&self.columns, 1, MAX_COLUMNS);
		case "window.rows":            setting.number(&self.rows, 1, MAX_COLUMNS);
		case "shell.program":          setting.string(&self.shell, 4096);
		case "shell.arguments":        setting.list(&self.shell_arguments);
		case "shell.term":
			String term = self.term;
			setting.string(&term, 64);
			// It becomes part of a path when it is looked up.
			foreach (c : term)
			{
				if (c.is_alnum() || c == '-' || c == '_' || c == '+' || c == '.') continue;
				setting.refuse("not the name of a terminal");
				return;
			}
			self.term = term;
		case "keyboard.input_method":  setting.boolean(&self.input_method);
		case "unicode.ambiguous_width":
			int choice = setting.choice({ "narrow", "wide" });
			if (choice >= 0) self.wide_ambiguous = choice == 1;
		case "security.clipboard_write": setting.boolean(&self.clipboard_write);
		case "security.image_files":   setting.boolean(&self.image_files);
		case "security.open_links":    setting.boolean(&self.open_links);
		case "renderer.backend":       setting.choice({ "software" });
		case "renderer.frame_limit":   setting.number(&self.frame_limit, 0, MAX_FRAME_LIMIT);
		case "renderer.cpu_path":
			int choice = setting.choice({ "auto", "c3", "sse2", "avx2" });
			if (choice < 0) return;
			self.force_cpu_path = choice > 0;
			if (choice) self.cpu_path = CpuPath::from_ordinal(choice - 1);
		case "diagnostics.enabled":    setting.boolean(&self.diagnostics);
		case "diagnostics.frame_log":  setting.string(&self.frame_log, 4096);
		default:
			problems.add(name, line, "there is no setting %s", key);
	}
}

<* A value on its way to its place, with all that a message needs. *>
struct Setting @private
{
	Value* value;
	String key;
	String name;
	int line;
	Problems* problems;
}

fn void Setting.refuse(&self, String reason)
{
	self.problems.add(self.name, self.line, "%s: %s", self.key, reason);
}

fn bool Setting.expect(&self, ValueKind kind)
{
	if (self.value.kind == kind) return true;
	self.problems.add(self.name, self.line, "%s: expected %s", self.key, kind.label);
	return false;
}

fn void Setting.boolean(&self, bool* target)
{
	if (self.expect(BOOLEAN)) *target = self.value.flag;
}

fn void Setting.number(&self, int* target, int low, int high)
{
	if (!self.expect(INTEGER)) return;
	if (self.value.number < low || self.value.number > high)
	{
		self.problems.add(self.name, self.line, "%s: expected a number from %d to %d", self.key, low, high);
		return;
	}
	*target = (int)self.value.number;
}

fn void Setting.string(&self, String* target, sz limit)
{
	if (!self.expect(STRING)) return;
	if (!self.value.text.len || self.value.text.len > limit)
	{
		self.refuse(self.value.text.len ? "the text is too long" : "the text is empty");
		return;
	}
	*target = self.value.text;
}

fn void Setting.list(&self, String[]* target)
{
	if (self.expect(ARRAY)) *target = self.value.list;
}

<* The position of the value in `options`, or -1. *>
fn int Setting.choice(&self, String[] options)
{
	if (!self.expect(STRING)) return -1;
	foreach (int i, option : options) if (option == self.value.text) return i;
	self.problems.add(self.name, self.line, "%s: expected one of: %s", self.key, string::tjoin(options, ", "));
	return -1;
}

fn void Setting.color(&self, uint* target)
{
	if (!self.expect(STRING)) return;
	uint? color = read_color(self.value.text);
	if (catch color)
	{
		self.refuse("expected a color like \"#4fc3f7\"");
		return;
	}
	*target = color;
}

fn uint? read_color(String text) @private
{
	if (text.len != 7 || text[0] != '#') return SYNTAX_ERROR~;
	return term::parse_color(text);
}

fn void Setting.palette(&self, uint[16]* target)
{
	if (!self.expect(ARRAY)) return;
	uint[16] colors;
	if (self.value.list.len != 16)
	{
		self.problems.add(self.name, self.line, "%s: expected 16 colors instead of %d", self.key, self.value.list.len);
		return;
	}
	foreach (i, text : self.value.list)
	{
		uint? color = read_color(text);
		if (catch color)
		{
			self.problems.add(self.name, self.line, "%s: color %d is not like \"#4fc3f7\"", self.key, i);
			return;
		}
		colors[i] = color;
	}
	*target = colors;
}

// ---- The file ----

<* Where the file is expected, or an empty string without a home directory. *>
fn String default_path()
{
	ZString base = libc::getenv("XDG_CONFIG_HOME");
	// As the specification demands, a relative path is ignored.
	if (base && base.str_view().starts_with("/")) return string::tformat("%s/baremtty/config.toml", base);
	ZString home = libc::getenv("HOME");
	if (!home || !home.char_len()) return "";
	return string::tformat("%s/.config/baremtty/config.toml", home);
}

extern fn CInt open_file(ZString path, CInt flags) @cname("open") @private;
const CInt O_CLOEXEC @private = 0x80000;
const CInt O_NONBLOCK @private = 0x800;

<*
 Reads the configuration file.
 @param required : "Whether it is a mistake if there is none, because the user has named it"
 @return "Whether there is a file and it was read"
*>
fn bool Config.load(&self, String path, bool required, Problems* problems)
{
	if (!path.len) return false;
	// Without waiting, in case it is a pipe.
	CInt fd = open_file(path.zstr_tcopy(), O_CLOEXEC | O_NONBLOCK);
	if (fd < 0)
	{
		CInt error = libc::errno();
		if (required || error != Errno.ENOENT) problems.add(path, 0, "%s", (ZString)libc::strerror(error));
		return false;
	}
	defer libc::close(fd);
	char[] buffer = mem::temp_array(char, MAX_FILE + 1);
	sz length;
	while (length < buffer.len)
	{
		sz count = libc::read((Fd)fd, &buffer[length], (usz)(buffer.len - length));
		if (count < 0)
		{
			CInt error = libc::errno();
			if (error == Errno.EINTR) continue;
			problems.add(path, 0, "%s", (ZString)libc::strerror(error));
			return false;
		}
		if (!count) break;
		length += count;
	}
	if (length > MAX_FILE)
	{
		problems.add(path, 0, "larger than %d KiB, the file is ignored", MAX_FILE / 1024);
		return false;
	}
	self.parse((String)buffer[:length], path, problems);
	return true;
}
