<* Goes through a file of tables with settings, and tells its mistakes. *>
module bt::config;
import std::core::string::conv;

enum EntryKind
{
	TABLE,
	SETTING,
	<* A line that says nothing. Its problem was told. *>
	MISTAKE,
}

struct Entries
{
	<* The file, only used in messages. *>
	String name;
	Problems* problems;
	<* Tables are named by the user: `["web.example.org"]` is one, too. *>
	bool free_names;

	// The present one. Strings are allocated with the temp allocator.
	EntryKind kind;
	<* Its first byte, and the first one of the next line. *>
	sz begin;
	sz end;
	String table;
	String key;
	Value value;
	int line;

	Reader reader;
	bool known_table;
}

<* Whether the text can be read at all. *>
fn bool Entries.start(&self, String text)
{
	if (text.starts_with("\xEF\xBB\xBF")) text = text[3..];
	for (sz i = 0; i < text.len;)
	{
		sz size = text.len - i;
		if (catch conv::utf8_to_char32(&text[i], &size))
		{
			self.problems.add(self.name, line_of(text, i), "not valid UTF-8, the file is ignored");
			return false;
		}
		i += size;
	}
	self.reader = { .text = text, .line = 1 };
	self.table = "";
	self.known_table = !self.free_names;
	return true;
}

<* Goes on to the next setting. Lines with a mistake are left out, and so is what follows after a table with one. *>
fn bool Entries.next(&self)
{
	while (self.step()) if (self.kind == SETTING && self.known_table) return true;
	return false;
}

<* Goes on to the next line that is neither empty nor a comment. *>
fn bool Entries.step(&self)
{
	Reader* reader = &self.reader;
	sz start = reader.position;
	while (!reader.at_end() && reader.finish_line())
	{
		reader.skip_line();
		start = reader.position;
	}
	if (reader.at_end()) return false;
	self.begin = start;
	self.line = reader.line;
	self.kind = MISTAKE;
	if (reader.peek() == '[')
	{
		self.known_table = @ok(self.read_table());
		if (self.known_table)
		{
			self.kind = TABLE;
		}
		else
		{
			self.complain(self.line, self.free_names ? "expected a name like [web] or [\"example.org\"]" : "expected a table like [font]");
		}
	}
	else
	{
		self.read_setting();
	}
	reader.skip_line();
	self.end = reader.position;
	return true;
}

fn void Entries.complain(&self, int line, String problem)
{
	if (self.problems) self.problems.add(self.name, line, "%s", problem);
}

fn void Entries.read_setting(&self)
{
	Reader* reader = &self.reader;
	self.key = reader.key();
	reader.skip_spaces();
	if (!self.key.len || reader.peek() != '=')
	{
		self.complain(self.line, string::tformat("expected a setting like %s", self.free_names ? "user = \"root\"" : "size = 15"));
		return;
	}
	reader.position++;
	reader.skip_spaces();
	Value? value = reader.value();
	if (catch value)
	{
		self.complain(reader.line, string::tformat("%s.%s: %s", self.table, self.key, reader.problem));
		return;
	}
	if (!reader.finish_line())
	{
		self.complain(reader.line, string::tformat("%s.%s: unexpected text after the value", self.table, self.key));
		return;
	}
	self.value = value;
	self.kind = SETTING;
}

fn void? Entries.read_table(&self)
{
	Reader* reader = &self.reader;
	reader.position++;
	reader.skip_spaces();
	bool quoted = self.free_names && (reader.peek() == '"' || reader.peek() == '\'');
	self.table = quoted ? reader.string()! : reader.key();
	reader.skip_spaces();
	if (!self.table.len || reader.peek() != ']') return SYNTAX_ERROR~;
	reader.position++;
	if (!reader.finish_line()) return SYNTAX_ERROR~;
}

<*
 The lines of a table, from its header to its last setting. What comes after that, like a comment about the next one, does not
 belong to it. `from` is where to look for it, at the beginning of a line, and later its first byte.
 @return "The first byte after it, 0 if there is no such table"
*>
fn sz find_table(String text, String name, sz* from) => @pool()
{
	Entries entries = { .free_names = true };
	sz end;
	String rest = text[*from..];
	if (!entries.start(rest)) return 0;
	// What was skipped at the beginning.
	sz offset = *from + rest.len - entries.reader.text.len;
	while (entries.step())
	{
		bool header = entries.kind == TABLE || !entries.known_table;
		if (header && end) return end;
		if (entries.kind == TABLE && entries.table == name)
		{
			*from = offset + entries.begin;
			end = offset + entries.end;
			continue;
		}
		if (end) end = offset + entries.end;
	}
	return end;
}

<* A string as it has to be written in a file. *>
fn String quote(String text)
{
	DString out;
	out.init(tmem);
	out.append_char('"');
	foreach (c : text)
	{
		if (c == '"' || c == '\\') out.append_char('\\');
		out.append_char(c);
	}
	out.append_char('"');
	return out.str_view();
}
