<* The list of servers and its form. Nothing here reads files of the user. *>
module bt::tests::servers @private;
import bt::app @public, bt::ssh;

fn void open(ServerPanel* panel, String filter, Server[] servers)
{
	panel.view = SERVERS;
	panel.filter.init(mem);
	panel.filter.append_string(filter);
	panel.message.init(mem);
	panel.book.servers = mem::new_array(Server, servers.len);
	foreach (i, &server : servers) panel.book.servers[i] = server.copy(mem);
	panel.found = mem::new_array(int, servers.len + 1);
	panel.find();
}

<* The names of all that can be chosen. *>
fn String found(ServerPanel* panel)
{
	DString all;
	all.tinit();
	for (int i = 0; i < panel.found_count; i++)
	{
		panel.select(i);
		Server server;
		assert(panel.chosen(&server));
		all.appendf(i ? " %s%s" : "%s%s", panel.found[i] == app::TYPED ? "=" : "", server.name);
	}
	return all.str_view();
}

fn void filter(ServerPanel* panel, String text)
{
	panel.filter.clear();
	panel.filter.append_string(text);
	panel.find();
}

fn void start_form(ServerPanel* panel, bool is_new, Server edited = {})
{
	panel.view = FORM;
	panel.is_new = is_new;
	panel.edited = edited.copy(mem);
	foreach (&text : panel.texts) text.init(mem);
}

fn void enter(ServerPanel* panel, FormField field, String text)
{
	DString* target = &panel.texts[field.ordinal];
	target.clear();
	target.append_string(text);
}

struct Wrong
{
	FormField field;
	String text;
	String good;
	String message;
}

const Server[*] SOME = {
	{ .name = "Prod web", .address = "203.0.113.7", .user = "root", .port = 2222, .color = 0xC94F4F, .colored = true, .own = true },
	{ .name = "db", .address = "db.example.org", .user = "deploy", .own = true },
	{ .name = "backup", .by_name = true },
};

module bt::tests::servers @test;
import std::core::test, std::io, std::time, std::thread;
import bt::app @public, bt::ssh, bt::pty, bt::term, bt::tests::screen;

fn void servers_are_found_by_words()
{
	ServerPanel panel;
	defer panel.free();
	open(&panel, "", &SOME);
	test::eq(found(&panel), "Prod web db backup");
	filter(&panel, "web prod");
	test::eq(found(&panel), "Prod web");
	filter(&panel, "DEPLOY");
	test::eq(found(&panel), "db =DEPLOY");
	filter(&panel, "root 113");
	test::eq(found(&panel), "Prod web");
	filter(&panel, "someone@192.0.2.8:22");
	test::eq(found(&panel), "=192.0.2.8");
	filter(&panel, "no such one");
	test::eq(found(&panel), "");
	Server none;
	test::@check(!panel.chosen(&none));
	panel.select(5);
	test::eq(panel.selected, 0);
}

fn void the_selection_stays_inside()
{
	ServerPanel panel;
	defer panel.free();
	open(&panel, "", &SOME);
	panel.select(-4);
	test::eq(panel.selected, 0);
	panel.select(100);
	test::eq(panel.selected, 2);
	filter(&panel, "db");
	test::eq(panel.selected, 0);
}

fn void a_closed_list_can_be_opened_again()
{
	ServerPanel panel;
	for (int i = 0; i < 3; i++)
	{
		open(&panel, "", &SOME);
		if (i == 1) start_form(&panel, true);
		panel.free();
		test::@check(!panel.active());
		panel.free();
	}
}

fn void a_form_makes_a_server() => @pool()
{
	ServerPanel panel;
	defer panel.free();
	open(&panel, "", &SOME);
	start_form(&panel, true);
	Server server;
	test::@check(!panel.entered(&server));
	test::eq(panel.message.str_view(), "The address is missing.");
	test::eq(panel.field, FormField.ADDRESS);

	enter(&panel, ADDRESS, " me@[2001:db8::1]:2200 ");
	test::@check(panel.entered(&server));
	test::eq(server.name, "2001:db8::1");
	test::eq(server.destination(), "me@[2001:db8::1]:2200");

	// What stands in its own field counts more.
	enter(&panel, USER, "root");
	enter(&panel, PORT, "22");
	enter(&panel, NAME, "new one");
	test::@check(panel.entered(&server));
	test::eq(server.user, "root");
	test::eq(server.port, 22);
	test::eq(server.name, "new one");
	test::@check(server.own && !server.by_name && !server.colored);
}

fn void a_form_says_what_is_wrong() => @pool()
{
	Wrong[*] all = {
		{ ADDRESS, "-oProxyCommand=x", "example.net", "This is not an address like example.org or 203.0.113.7." },
		{ USER, "-x", "me", "This cannot be the name of a user." },
		{ PORT, "65536", "1", "The port is a number from 1 to 65535." },
		{ KEY, "id_ed25519", "", "The key is given by its path, like ~/.ssh/id_ed25519." },
		{ KEY, "/etc/key.pub", "", "This is the public key. ssh needs the one without .pub." },
		{ KEY, "/nonexistent/key", "", "There is no such file." },
		{ NAME, "db", "other", "There already is a server with this name." },
	};
	ServerPanel panel;
	defer panel.free();
	open(&panel, "", &SOME);
	start_form(&panel, true);
	enter(&panel, ADDRESS, "example.org");
	Server server;
	foreach (&wrong : all)
	{
		enter(&panel, wrong.field, wrong.text);
		panel.field = COLOR;
		test::@check(!panel.entered(&server), "%s", wrong.text);
		test::eq(panel.message.str_view(), wrong.message);
		test::eq(panel.field, wrong.field);
		enter(&panel, wrong.field, wrong.good);
		test::@check(panel.entered(&server), "%s", wrong.good);
	}
	// Its own name is not taken.
	panel.close_form();
	start_form(&panel, false, SOME[1]);
	enter(&panel, NAME, "db");
	enter(&panel, ADDRESS, "db.example.org");
	test::@check(panel.entered(&server));
	enter(&panel, NAME, "backup");
	test::@check(!panel.entered(&server));
}

fn void of_the_servers_of_ssh_only_the_color_changes() => @pool()
{
	ServerPanel panel;
	defer panel.free();
	open(&panel, "", &SOME);
	start_form(&panel, false, SOME[2]);
	panel.field = COLOR;
	panel.step_field(1);
	test::eq(panel.field, FormField.COLOR);
	panel.step_choice(1);
	Server server;
	test::@check(panel.entered(&server));
	test::@check(server.by_name && server.colored);
	test::eq(server.name, "backup");
	test::eq(server.address, "");
	test::eq(server.color, app::SERVER_COLORS[1].color);
}

fn void choices_go_around()
{
	ServerPanel panel;
	defer panel.free();
	open(&panel, "", &SOME);
	start_form(&panel, true);
	panel.keys = mem::new_array(String, 2);
	panel.keys[0] = "~/.ssh/a".copy(mem);
	panel.keys[1] = "~/.ssh/b".copy(mem);

	panel.field = NAME;
	panel.step_field(-1);
	test::eq(panel.field, FormField.COLOR);
	int count = app::SERVER_COLORS.len;
	for (int i = 1; i < count; i++)
	{
		panel.step_choice(1);
		test::@check(panel.colored && panel.color == app::SERVER_COLORS[i].color);
	}
	panel.step_choice(1);
	test::@check(!panel.colored);
	panel.step_choice(-1);
	test::eq(panel.color, app::SERVER_COLORS[count - 1].color);
	// One from the file that is not in the list.
	panel.color = 0x123456;
	panel.step_choice(1);
	test::eq(panel.color, app::SERVER_COLORS[1].color);

	panel.step_field(-1);
	test::eq(panel.field, FormField.KEY);
	foreach (expected : (String[]) { "~/.ssh/a", "~/.ssh/b", "", "~/.ssh/a" })
	{
		panel.step_choice(1);
		test::eq(panel.texts[FormField.KEY.ordinal].str_view(), expected);
	}
}

fn void only_accidents_can_be_undone()
{
	Pane pane;
	pane.pty.exit_status = 255;
	test::@check(!pane.is_lost());
	Connection connection;
	pane.connection = &connection;
	test::@check(pane.is_lost());
	pane.pty.exit_status = 0;
	test::@check(!pane.is_lost());
	// The shell on the other side was ended by a signal, which is not about the connection.
	pane.pty.exit_status = 128 + 9;
	test::@check(!pane.is_lost());
	pane.pty.ending_signal = 9;
	test::@check(pane.is_lost());
	pane.pty.ending_signal = 2;
	test::@check(!pane.is_lost());
}

fn void the_next_program_finds_a_clean_terminal()
{
	Terminal t;
	t.init(20, 5, 100);
	defer t.free();
	t.feed("first\r\n\e[31mred\e[?1049h\e[?1003;1006;2004h\e[>1u\e[2;3r\e[?25l\e]8;;https://example.org\ein alternate\e[12");
	t.prepare_next();
	test::@check(!t.in_alternate());
	Modes untouched;
	test::eq(t.modes.mouse, untouched.mouse);
	test::@check(!t.modes.bracketed_paste && !t.modes.sgr_mouse);
	test::eq(t.cursor.x, 0);
	t.feed("next\r\n3\r\n4\r\n5\r\n6");
	screen::expect(&t, "first|red|next|3|4|5|6", -t.grid.history);
}

fn void nothing_happens_without_a_program()
{
	Pty pty = pty::spawn({ "sh", "-c", "kill -KILL $$" }, 20, 5, "xterm-256color", "1.2")!!;
	Clock start = clock::now();
	while (!pty.ended() && (long)start.to_now() < 2_000_000_000) thread::sleep_ms(5);
	test::eq(pty.ending_signal, 9);
	test::eq(pty.exit_status, 128 + 9);
	pty.close();
	@pool()
	{
		test::@check(!pty.open() && !pty.in_foreground() && !pty.runs_something());
		test::eq(pty.program(tmem), "");
		test::eq(pty.directory(tmem), "");
		test::eq(pty.arguments(tmem).len, 0);
		test::@check(pty.write("into nothing"));
		test::@check(!pty.wants_to_write());
		pty.resize(10, 10);
	};
	pty.close();
}

fn void a_program_tells_its_arguments() => @pool()
{
	Pty pty = pty::spawn({ "sleep", "1000", "0" }, 20, 5, "xterm-256color", "1.2")!!;
	defer pty.close();
	Clock start = clock::now();
	while (pty.program(tmem) != "sleep" && (long)start.to_now() < 2_000_000_000) thread::sleep_ms(5);
	String[] arguments = pty.arguments(tmem);
	test::eq(arguments.len, 3);
	test::eq(arguments[1], "1000");
}
