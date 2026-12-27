<* Files and addresses dragged into the terminal, as text for a command line. *>
module bt::term;

<*
 Appends the entries of a `text/uri-list` as arguments: paths for local files, other addresses as they are.
 Every character that means something to a shell gets a backslash. Unlike quotes, this is the same in Bash,
 Zsh, Fish and others. Names with control characters are left out, since there is no such common way for them,
 and a line break could run a command.

 @return "How many entries were left out"
*>
fn int append_uris(String list, DString* out)
{
	int refused;
	while (list.len)
	{
		sz end;
		while (end < list.len && list[end] != '\n') end++;
		String uri = list[:end];
		list = end < list.len ? list[end + 1..] : "";
		if (uri.len && uri[^1] == '\r') uri = uri[:uri.len - 1];
		if (!uri.len || uri[0] == '#') continue;
		sz before = out.len();
		if (append_uri(uri, out))
		{
			out.append_char(' ');
			continue;
		}
		out.chop(before);
		refused++;
	}
	return refused;
}

fn bool append_uri(String uri, DString* out) @private
{
	bool is_path;
	foreach (prefix : (String[2]) { "file://", "file://localhost" })
	{
		if (uri.len > prefix.len && uri.starts_with(prefix) && uri[prefix.len] == '/')
		{
			uri = uri[prefix.len..];
			is_path = true;
			break;
		}
	}
	for (sz i = 0; i < uri.len; i++)
	{
		char c = uri[i];
		if (is_path && c == '%')
		{
			if (i + 2 >= uri.len || !uri[i + 1].is_xdigit() || !uri[i + 2].is_xdigit()) return false;
			c = hex_digit(uri[i + 1]) << 4 | hex_digit(uri[i + 2]);
			i += 2;
		}
		if (c < ' ' || c == 0x7F) return false;
		if (c < 0x80 && !c.is_alnum() && !"/._-+,:@%".contains_char(c)) out.append_char('\\');
		out.append_char(c);
	}
	return !has_c1_control(out.str_view());
}

<* U+0080 to U+009F, which would be removed from the text later on. *>
fn bool has_c1_control(String text) @private
{
	for (sz i = 1; i < text.len; i++) if (text[i - 1] == 0xC2 && text[i] >= 0x80 && text[i] < 0xA0) return true;
	return false;
}

fn char hex_digit(char c) @private => c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10;
