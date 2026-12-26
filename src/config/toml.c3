<*
 Reads the part of TOML that a configuration of plain settings needs: tables, bare keys, strings on
 one line, integers, booleans and arrays of strings, which may span lines. Dates, floating point
 numbers, inline tables, dotted and quoted keys are refused with a message, not misunderstood.
*>
module bt::config;
import std::math;

<* A larger file is no configuration written by hand. *>
const sz MAX_FILE = 64 * 1024;
const int MAX_ARRAY @private = 64;

excuse SYNTAX_ERROR @private;

enum ValueKind : (String label)
{
	STRING { "a string" },
	INTEGER { "a number" },
	BOOLEAN { "true or false" },
	ARRAY { "a list of strings" },
}

<* Strings are allocated with the temp allocator. *>
struct Value
{
	ValueKind kind;
	String text;
	long number;
	bool flag;
	String[] list;
}

struct Reader @private
{
	String text;
	sz position;
	int line;
	<* Why reading a value failed. *>
	String problem;
}

fn char Reader.peek(&self) => self.position < self.text.len ? self.text[self.position] : 0;

fn void Reader.skip_spaces(&self)
{
	while (self.peek() == ' ' || self.peek() == '\t') self.position++;
}

fn bool Reader.at_end(&self) => self.position >= self.text.len;

fn bool Reader.at_line_end(&self)
{
	if (self.at_end() || self.peek() == '\n') return true;
	return self.peek() == '\r' && self.position + 1 < self.text.len && self.text[self.position + 1] == '\n';
}

fn void Reader.skip_line(&self)
{
	while (!self.at_end() && self.peek() != '\n') self.position++;
	if (!self.at_end()) self.position++;
	self.line++;
}

<* Skips spaces and a comment. Whether nothing else is left on the line. *>
fn bool Reader.finish_line(&self)
{
	self.skip_spaces();
	if (self.peek() == '#') while (!self.at_line_end()) self.position++;
	return self.at_line_end();
}

fn fault Reader.fail(&self, String problem)
{
	self.problem = problem;
	return SYNTAX_ERROR;
}

<* Letters, digits, `_` and `-`. *>
fn String Reader.key(&self)
{
	sz start = self.position;
	while (self.peek().is_alnum() || self.peek() == '_' || self.peek() == '-') self.position++;
	return self.text[start:self.position - start];
}

fn Value? Reader.value(&self)
{
	switch (self.peek())
	{
		case '"':
		case '\'':
			return { .kind = STRING, .text = self.string()! };
		case '[':
			return { .kind = ARRAY, .list = self.array()! };
		case '0'..'9':
		case '+':
		case '-':
			return { .kind = INTEGER, .number = self.integer()! };
		default:
			String word = self.key();
			if (word == "true" || word == "false") return { .kind = BOOLEAN, .flag = word == "true" };
			return self.fail(word.len ? "strings need quotation marks" : "a value is missing")~;
	}
}

fn long? Reader.integer(&self)
{
	sz start = self.position;
	if (self.peek() == '+' || self.peek() == '-') self.position++;
	sz digits;
	while (self.peek().is_digit() || self.peek() == '_')
	{
		if (self.peek() != '_') digits++;
		self.position++;
	}
	if (self.peek().is_alnum() || self.peek() == '.' || self.peek() == ':' || !digits) return self.fail("only whole numbers are supported")~;
	if (digits > 15) return self.fail("the number is too large")~;
	long value;
	foreach (c : self.text[start:self.position - start]) if (c.is_digit()) value = value * 10 + (long)(c - '0');
	return self.text[start] == '-' ? -value : value;
}

fn String? Reader.string(&self)
{
	char quote = self.text[self.position++];
	if (self.peek() == quote && self.position + 1 < self.text.len && self.text[self.position + 1] == quote)
	{
		return self.fail("strings of several lines are not supported")~;
	}
	DString out;
	out.init(tmem);
	while (true)
	{
		if (self.at_line_end()) return self.fail("the closing quotation mark is missing")~;
		char c = self.text[self.position++];
		if (c == quote) return out.str_view();
		if ((c < ' ' && c != '\t') || c == 0x7F) return self.fail("control characters are not allowed")~;
		if (c != '\\' || quote == '\'')
		{
			out.append_char(c);
			continue;
		}
		if (self.at_line_end()) return self.fail("the closing quotation mark is missing")~;
		c = self.text[self.position++];
		switch (c)
		{
			case '"':
			case '\\': out.append_char(c);
			case 't':  out.append_char('\t');
			case 'u':  out.append_char32(self.unicode_escape(4)!);
			case 'U':  out.append_char32(self.unicode_escape(8)!);
			// Others exist in TOML, but no setting may contain them.
			default:   return self.fail("unknown escape sequence")~;
		}
	}
}

fn Char32? Reader.unicode_escape(&self, int digits)
{
	uint value;
	for (int i = 0; i < digits; i++)
	{
		char c = self.peek();
		if (!c.is_xdigit()) return self.fail("not enough hexadecimal digits")~;
		value = value << 4 | (c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10);
		self.position++;
	}
	if (value < ' ' || value == 0x7F || value > 0x10FFFF || (value >= 0xD800 && value < 0xE000)) return self.fail("not a character")~;
	return (Char32)value;
}

fn String[]? Reader.array(&self)
{
	self.position++;
	String[] list = mem::temp_array(String, MAX_ARRAY);
	sz count;
	bool needs_comma;
	while (true)
	{
		while (self.finish_line())
		{
			if (self.at_end()) return self.fail("the closing bracket is missing")~;
			self.skip_line();
		}
		char c = self.peek();
		if (c == ']')
		{
			self.position++;
			return list[:count];
		}
		if (c == ',' && needs_comma)
		{
			self.position++;
			needs_comma = false;
			continue;
		}
		if (needs_comma) return self.fail("a comma is missing")~;
		if (c != '"' && c != '\'') return self.fail("lists can only contain strings")~;
		if (count == MAX_ARRAY) return self.fail("the list is too long")~;
		list[count++] = self.string()!;
		needs_comma = true;
	}
}
