<* Servers: the configuration of ssh, the file of the terminal, and the commands. *>
module bt::tests::ssh @private;
import bt::ssh, bt::config;

struct Parsed
{
	Server[] servers;
	String problems;
}

fn Parsed parse(String text)
{
	Problems problems;
	problems.text.init(tmem);
	Server[] servers = ssh::parse_servers(text, "test", &problems);
	return { servers, problems.text.str_view() };
}

fn SshConfig config_of(String text)
{
	SshConfig config;
	config.init();
	config.parse(text, "/nowhere", 0);
	return config;
}

fn String joined(String[] words) => string::tjoin(words, "|");

<* What would be started again for a line that somebody has typed, or "no". *>
fn String again(String line)
{
	Login login;
	return ssh::read_login(line.tsplit(" "), &login) ? joined(login.command) : "no";
}

fn String destination(String text)
{
	Server server;
	return ssh::parse_destination(text, &server) ? string::tformat("%s|%s|%d", server.user, server.address, server.port) : "no";
}

module bt::tests::ssh @test;
import std::core::test, std::math::random;
import bt::ssh, bt::config;

fn void destinations()
{
	test::eq(destination("example.org"), "|example.org|0");
	test::eq(destination(" root@203.0.113.7:2222 "), "root|203.0.113.7|2222");
	test::eq(destination("ssh://me@web/"), "me|web|0");
	test::eq(destination("::1"), "|::1|0");
	test::eq(destination("root@[2001:db8::1]:22"), "root|2001:db8::1|22");
	test::eq(destination("name@domain@web"), "name@domain|web|0");
	foreach (wrong : (String[]) { "", "@web", "root@", "-oProxyCommand=x", "a b", "web:", "web:0", "web:70000", "web:x", "web:-1", "[web]", "[::1", "[::1]22", "[:1]", "web;id", "$(id)", "root;x@web", "-l@web", "wéb", "web/x" })
	{
		test::eq(destination(wrong), "no");
	}
}

fn void a_destination_that_makes_no_sense_changes_nothing()
{
	Server server = { .address = "old", .port = 5 };
	test::eq(ssh::parse_destination("root@web:99999", &server), false);
	test::eq(server.address, "old");
	test::eq(server.user, "");
	test::eq(server.port, 5);
}

fn void commands()
{
	Server server = { .name = "web server", .address = "203.0.113.7" };
	test::eq(joined(server.command(false)), "ssh|--|203.0.113.7");
	test::eq(joined(server.command(true)), "ssh|-o|ServerAliveInterval=15|--|203.0.113.7");
	server.user = "root";
	server.port = 2222;
	server.key = "/keys/web";
	test::eq(joined(server.command(false)), "ssh|-p|2222|-l|root|-i|/keys/web|-o|IdentitiesOnly=yes|--|203.0.113.7");
	test::eq(server.destination(), "root@203.0.113.7:2222");
	// What ssh knows by its name is left to it.
	server.by_name = true;
	server.name = "web";
	test::eq(joined(server.command(false)), "ssh|--|web");
	Server six = { .address = "::1", .port = 2222 };
	test::eq(six.destination(), "[::1]:2222");
}

fn void the_configuration_of_ssh()
{
	SshConfig config = config_of(`
User everybody
# Host commented
Host web  "quoted name" db *.example.org !secret # Host no
	HostName 203.0.113.7
	Port=2222
HOST = jump
  hostname = %h.example.org
  User first
  User second
Host web
	User late
	Port 23
Match host web exec "touch /tmp/never"
	HostName 192.0.2.1
Host last -option $(id)
	HostName "a b"`);
	test::eq(joined(config.names.array_view()), "web|db|jump|last");
	// The first value counts, wherever it is.
	test::eq(config.describe("web").destination(), "everybody@203.0.113.7:2222");
	test::eq(config.describe("jump").destination(), "everybody@jump.example.org");
	test::eq(config.describe("a.example.org").address, "203.0.113.7");
	test::eq(config.describe("other").destination(), "everybody@other");
	test::eq(config.describe("last").destination(), "");
	assert(!config.sets_alive);
	assert(config_of("host *\n serverAliveInterval 0").sets_alive);
}

fn void patterns()
{
	assert(ssh::matches("*", ""));
	assert(ssh::matches("a*b?d", "aXbbcd"));
	assert(ssh::matches("*.example.org", "a.b.example.org"));
	assert(!ssh::matches("*.example.org", "example.org"));
	assert(!ssh::matches("a", "ab"));
	assert(!ssh::matches("", "a"));
	// A name that one pattern refuses does not get the rest.
	SshConfig config = config_of("Host * !web\nUser x");
	test::eq(config.describe("web").user, "");
	test::eq(config.describe("db").user, "x");
	// This takes forever if every star is tried with every length.
	assert(!ssh::matches("*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"));
}

fn void the_file_of_the_terminal()
{
	Parsed parsed = parse(`
# Mine
[web]
address = "203.0.113.7"
user = "root"
port = 2222
key = "~/.ssh/web"
color = "#ff0000"

["Büro \"alt\""]
address = "::1"   # another comment
[only-ssh]
color = "#00ff00"
`);
	test::eq(parsed.problems, "");
	test::eq(parsed.servers.len, 3);
	Server web = parsed.servers[0];
	test::eq(web.destination(), "root@203.0.113.7:2222");
	test::eq(web.key, "~/.ssh/web");
	assert(web.colored && web.color == 0xFF0000 && web.own && !web.by_name);
	test::eq(parsed.servers[1].name, "Büro \"alt\"");
	assert(parsed.servers[2].by_name && parsed.servers[2].color == 0x00FF00);
}

fn void mistakes_are_told_and_the_rest_is_kept()
{
	Parsed parsed = parse(`
color = "#000000"
[web]
address = "-oProxyCommand=id"
address = "web"
port = "22"
user = "a b"
key = "relative"
password = "never"
[no address]
user = "root"
[]
address = "nobody"
["no address"]
user = "root"
["\u0001"]
[db]
address = "db"
[half]
key = "/key"
`);
	test::eq(parsed.servers.len, 3);
	test::eq(parsed.servers[2].key, "");
	test::eq(parsed.servers[0].address, "web");
	test::eq(parsed.servers[0].port, 0);
	test::eq(parsed.servers[1].name, "db");
	test::eq(parsed.problems, `test:4: web.address: this value is not possible
test:6: web.port: this value is not possible
test:7: web.user: this value is not possible
test:8: web.key: this value is not possible
test:9: there is no setting password for servers
test:10: expected a name like [web] or ["example.org"]
test:12: expected a name like [web] or ["example.org"]
test:16: expected a name like [web] or ["example.org"]
test: no address: an address is missing
test: half: user, port and key need an address
`);
}

fn void a_table_is_what_was_read()
{
	Server server = { .name = `a "b" \c.d`, .address = "web", .user = "me", .port = 22, .key = `/k "1"\2`, .colored = true, .color = 0x00000F };
	Parsed parsed = parse(server.table());
	test::eq(parsed.problems, "");
	Server read = parsed.servers[0];
	test::eq(read.name, server.name);
	test::eq(read.key, server.key);
	test::eq(joined(read.command(true)), joined(server.command(true)));
	assert(read.colored && read.color == 0x00000F);
}

fn void changes_leave_the_rest_alone()
{
	const String TEXT = "# mine\n[a]\naddress = \"1\"\n# in it\nport = 1\n\n# about b\n[b]\naddress = \"2\"\n\n[c]\naddress = \"3\"";
	test::eq(ssh::replace_table(TEXT, "a", "[z]\n"), "# mine\n[z]\n\n# about b\n[b]\naddress = \"2\"\n\n[c]\naddress = \"3\"");
	test::eq(ssh::replace_table(TEXT, "b", ""), "# mine\n[a]\naddress = \"1\"\n# in it\nport = 1\n\n# about b\n[c]\naddress = \"3\"");
	test::eq(ssh::replace_table(TEXT, "c", "[c]\n"), TEXT[:TEXT.len - "[c]\naddress = \"3\"".len].tconcat("[c]\n"));
	test::eq(ssh::replace_table(TEXT, "new", "[new]\n"), TEXT.tconcat("\n\n[new]\n"));
	test::eq(ssh::replace_table("", "new", "[new]\n"), "[new]\n");
	test::eq(ssh::replace_table("[ \"a\" ] # x\r\nport = 1\r\n", "a", ""), "");
	// The same name twice becomes one.
	test::eq(ssh::replace_table("[a]\n[b]\n[a]\n", "a", "[a]\nport = 1\n"), "[a]\nport = 1\n[b]\n");
}

fn void logins_typed_by_hand()
{
	test::eq(again("ssh web"), "ssh|web");
	test::eq(again("/usr/bin/ssh -p 2222 -i key root@web"), "/usr/bin/ssh|-p|2222|-i|key|root@web");
	test::eq(again("ssh -vAp22 web -l me"), "ssh|-v|-A|-p|22|web|-l|me");
	test::eq(again("ssh -t -o Compression=yes -- web"), "ssh|-t|-o|Compression=yes|--|web");
	// Two connections cannot forward the same port.
	test::eq(again("ssh -L 8080:localhost:80 -R9:x:9 -D1080 -gM -S sock web"), "ssh|web");
	// Nothing runs a second time without being asked for.
	foreach (other : (String[]) { "ssh", "ssh -V", "ssh web reboot", "ssh -t web sudo reboot", "ssh -N web", "ssh -f web x", "ssh -W a:1 web", "ssh -p", "ssh -o RemoteCommand=reboot web",
		"ssh -oremotecommand=reboot web", "ssh -o LocalCommand=x web", "ssh -s web sftp", "ssh -T web", "ssh -Q cipher", "ssh -G web", "ssh -Z web", "ssh -- web x", "ssh -- -web" })
	{
		test::eq(again(other), "no");
	}
}

fn void what_a_login_tells()
{
	Login login;
	assert(ssh::read_login("ssh -p 2222 -i /k root@web".tsplit(" "), &login));
	test::eq(login.server.destination(), "root@web:2222");
	test::eq(login.server.key, "/k");
	assert(!login.server.by_name);
	assert(ssh::read_login("ssh web".tsplit(" "), &login));
	assert(login.server.by_name && login.server.name == "web");
}

fn void all_servers_together()
{
	SshConfig other = config_of("Host web\n HostName 192.0.2.1\n User me\nHost db\n Port 2222");
	Parsed parsed = parse("[own]\naddress = \"192.0.2.9\"\nuser = \"root\"\n[web]\ncolor = \"#ff0000\"\n");
	Book book;
	defer book.free();
	book.fill(parsed.servers, &other, "a problem\n");
	test::eq(book.problems, "a problem");
	assert(book.ask_alive);
	test::eq(book.servers.len, 3);
	test::eq(book.servers[1].destination(), "me@192.0.2.1");
	assert(book.servers[1].own && book.servers[1].by_name && book.servers[1].color == 0xFF0000);
	test::eq(book.servers[2].destination(), "db:2222");
	assert(!book.servers[2].own);

	Login login;
	assert(ssh::read_login("ssh web".tsplit(" "), &login));
	assert(book.find(&login.server) == &book.servers[1]);
	assert(ssh::read_login("ssh root@192.0.2.9".tsplit(" "), &login));
	assert(book.find(&login.server) == &book.servers[0]);
	assert(ssh::read_login("ssh me@192.0.2.9".tsplit(" "), &login));
	assert(!book.find(&login.server));
}

<* Whatever is in the file, a change of one server does not touch another. *>
fn void random_changes_of_the_file()
{
	SimpleRandom generator;
	random::seed(&generator, 7);
	String text = "";
	Server[4] expected;
	for (int i = 0; i < 300; i++)
	{
		int which = (int)random::next(&generator, expected.len);
		Server* server = &expected[which];
		String name = string::tformat(which % 2 ? "s%d" : "s.%d", which);
		if (random::next(&generator, 4))
		{
			*server = { .name = name, .address = "web", .port = 1 + (int)random::next(&generator, 60000) };
		}
		else
		{
			*server = {};
		}
		String next = ssh::replace_table(text, name, server.name.len ? server.table() : "");
		if (!random::next(&generator, 5)) next = next.tconcat("# a comment\n\n");
		text = next;
		Parsed parsed = parse(text);
		test::eq(parsed.problems, "");
		int count;
		foreach (&each : expected)
		{
			if (!each.name.len) continue;
			count++;
			int found = ssh::find(parsed.servers, each.name);
			assert(found >= 0);
			test::eq(parsed.servers[found].port, each.port);
		}
		test::eq(parsed.servers.len, count);
	}
}
