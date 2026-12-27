module bt::tests::dropped @private;
import std::core::test;
import bt::term @public, bt::pty @public;

fn void expect(String list, String arguments, int refused = 0, int source = $$LINE)
{
	DString out;
	out.init(mem);
	defer out.free();
	int count = term::append_uris(list, &out);
	assert(out.str_view() == arguments && count == refused, "line %d: %d refused, '%s'", source, count, out.str_view());
}

module bt::tests::dropped @test;
import std::core::test;
import bt::term @public, bt::pty @public, bt::tests::pty @public;

fn void files_become_paths()
{
	expect("file:///home/me/a.txt\r\n", "/home/me/a.txt ");
	expect("# a comment\r\nfile:///a\r\nfile://localhost/b\n\nfile:///c", "/a /b /c ");
	expect("file:///tmp/m%C4%83r%20%28ro%C8%99u%29.png", "/tmp/măr\\ \\(roșu\\).png ");
	expect("file:///100%25", "/100% ");
	// Files of other computers and addresses are not paths here.
	expect("file://server/a%20b\r\nhttps://example.org/?a=1&b=%20", "file://server/a%20b https://example.org/\\?a\\=1\\&b\\=%20 ");
	expect("", "");
}

fn void names_cannot_do_harm()
{
	expect("file:///a%0Areboot", "", 1);
	expect("file:///a%1B%5B201~\r\nfile:///b", "/b ", 1);
	expect("file:///a%00b\r\nfile:///%7F\r\nfile:///%C2%9B", "", 3);
	expect("file:///a%\r\nfile:///a%4\r\nfile:///a%zz", "", 3);
	// In Fish a backslash can end the quotes of others.
	expect("file:///a%5C\r\nfile:///%27;reboot;%27", "/a\\\\ /\\'\\;reboot\\;\\' ");
	expect("file:///$(reboot)`reboot`!!%22*?[a]{b,c}~<>|&", "/\\$\\(reboot\\)\\`reboot\\`\\!\\!\\\"\\*\\?\\[a\\]\\{b,c\\}\\~\\<\\>\\|\\& ");
	expect("\x1b[201~\r\nhttps://a\tb", "", 2);
}

<* Every ASCII character that is allowed, read by a real shell. *>
fn void a_shell_gets_the_same_name()
{
	DString list, name, command, out;
	foreach (text : (DString*[4]) { &list, &name, &command, &out }) text.init(mem);
	defer foreach (text : (DString*[4]) { &list, &name, &command, &out }) text.free();
	list.append_string("file:///x");
	name.append_string("</x");
	for (char c = ' '; c < 0x7F; c++)
	{
		list.appendf("%%%02X", c);
		name.append_char(c);
	}
	command.append_string("printf '<%s>' ");
	test::eq(term::append_uris(list.str_view(), &command), 0);
	command.append_string("; echo end");
	Pty pty = pty::spawn({ "sh", "-c", command.str_view() }, 200, 24, "xterm-256color", "1")!!;
	defer pty.close();
	bt::tests::pty::read_until(&pty, &out, "end");
	name.append_string(">");
	assert(out.str_view().contains(name.str_view()), "%s", out.str_view());
}
