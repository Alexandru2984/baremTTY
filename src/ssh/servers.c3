<*
 What the terminal knows about servers: how they are called and what `ssh` has to be told to reach them. It connects to none
 itself, and neither reads nor stores a password or the content of a key.
*>
module bt::ssh;
import libc, std::collections::list;
import bt::config;

const int MAX_SERVERS = 1000;
const int MAX_NAME = 64;
const int MAX_ADDRESS @private = 253;
const int MAX_USER @private = 64;
<* In seconds. After three questions without an answer `ssh` gives up. *>
const int ALIVE_INTERVAL @private = 15;

struct Server
{
	String name;
	<* Empty if only `ssh` knows. *>
	String address;
	String user;
	<* 0 if `ssh` decides. *>
	int port;
	<* The path of a private key. Empty if `ssh` decides. *>
	String key;
	uint color;
	bool colored;
	<* It has an entry in the file of the terminal, which can be changed. *>
	bool own;
	<* `ssh` is only told the name, which it has in its configuration. All above but the color is just to be shown. *>
	bool by_name;
}

fn void Server.free(&self)
{
	foreach (text : (String[]) { self.name, self.address, self.user, self.key }) mem::free(text.ptr);
	*self = {};
}

fn Server Server.copy(&self, Allocator allocator)
{
	Server copy = *self;
	foreach (text : (String*[]) { &copy.name, &copy.address, &copy.user, &copy.key }) *text = text.copy(allocator);
	return copy;
}

<* Where it is, as people write it: user@address:port. Empty if only `ssh` knows. *>
fn String Server.destination(&self)
{
	if (!self.address.len) return "";
	String user = self.user.len ? string::tformat("%s@", self.user) : "";
	if (!self.port || self.port == 22) return string::tformat("%s%s", user, self.address);
	return string::tformat(self.address.contains_char(':') ? "%s[%s]:%d" : "%s%s:%d", user, self.address, self.port);
}

<*
 The program and its arguments, in temporary memory. No shell sees them.
 @param ask_alive : "Notice within a minute that the other side is gone. The configuration of the user has no say in it then"
*>
fn String[] Server.command(&self, bool ask_alive)
{
	List{String} command;
	command.tinit();
	command.push("ssh");
	if (ask_alive)
	{
		command.push("-o");
		command.push(string::tformat("ServerAliveInterval=%d", ALIVE_INTERVAL));
	}
	if (!self.by_name && self.port)
	{
		command.push("-p");
		command.push(string::tformat("%d", self.port));
	}
	if (!self.by_name && self.user.len)
	{
		command.push("-l");
		command.push(self.user);
	}
	if (!self.by_name && self.key.len)
	{
		command.push("-i");
		command.push(expand_home(self.key));
		// Otherwise all keys of the agent are tried before it, and the server may have enough of them.
		command.push("-o");
		command.push("IdentitiesOnly=yes");
	}
	command.push("--");
	command.push(self.by_name ? self.name : self.address);
	return command.array_view();
}

fn String home_directory() @private
{
	ZString home = libc::getenv("HOME");
	return home ? home.str_view() : "";
}

<* `~/` at the beginning of a path, as shells and `ssh` understand it. *>
fn String expand_home(String path)
{
	String home = home_directory();
	return home.len && path.starts_with("~/") ? string::tformat("%s%s", home, path[1..]) : path;
}

// ---- What may be in the parts ----

<* A machine by its name or number. It must not look like an option, and shells must find nothing in it. *>
fn bool valid_address(String text)
{
	if (!text.len || text.len > MAX_ADDRESS || text[0] == '-') return false;
	int colons;
	foreach (c : text)
	{
		if (c == ':') colons++;
		if (!c.is_alnum() && c != '.' && c != '-' && c != '_' && c != ':' && c != '%') return false;
	}
	// All of IPv6 have several. A single one would divide the port.
	return colons != 1;
}

fn bool valid_user(String text)
{
	if (!text.len || text.len > MAX_USER || text[0] == '-') return false;
	foreach (c : text) if (!c.is_alnum() && c != '.' && c != '-' && c != '_' && c != '+' && c != '@') return false;
	return true;
}

<* A name that `ssh` gets instead of an address. *>
fn bool valid_alias(String text)
{
	const String REFUSED = "'`\"$\\;&<>|(){}*?!";
	if (!text.len || text.len > MAX_ADDRESS || text[0] == '-') return false;
	foreach (c : text) if (c <= ' ' || c >= 0x7F || REFUSED.contains_char(c)) return false;
	return true;
}

<* A name that only people read. *>
fn bool valid_name(String text)
{
	if (!text.len || text.len > MAX_NAME || text[0] == ' ' || text[^1] == ' ') return false;
	foreach (c : text) if (c < ' ' || c == 0x7F) return false;
	return true;
}

fn bool valid_key(String text)
{
	if (!text.len || text.len >= config::MAX_PATH) return false;
	foreach (c : text) if (c < ' ' || c == 0x7F) return false;
	return text[0] == '/' || text.starts_with("~/");
}

fn int? read_port(String text)
{
	int port = text.to_int()!;
	return port >= 1 && port <= 65535 && text[0].is_digit() ? port : string::INTEGER_OVERFLOW~;
}

<*
 Understands `user@address:port`, of which only the address is needed, also with `ssh://` in front.
 @param [&inout] server : "Gets the parts as slices of the text. Nothing changes if they make no sense"
*>
fn bool parse_destination(String text, Server* server)
{
	Server found = *server;
	text = text.trim();
	if (text.starts_with("ssh://"))
	{
		text = text[6..];
		if (text.ends_with("/")) text = text[:text.len - 1];
	}
	if (try at = text.rindex_of_char('@'))
	{
		found.user = text[:at];
		text = text[at + 1..];
		if (!valid_user(found.user)) return false;
	}
	String port;
	if (text.starts_with("["))
	{
		sz? end = text.index_of_char(']');
		if (catch end) return false;
		port = text[end + 1..];
		text = text[1:end - 1];
		if (port.len && port[0] != ':') return false;
		if (!text.contains_char(':')) return false;
	}
	else if (try colon = text.index_of_char(':'))
	{
		// Several ones belong to an IPv6 address.
		if (!text[colon + 1..].contains_char(':'))
		{
			port = text[colon..];
			text = text[:colon];
		}
	}
	if (port.len)
	{
		int? number = read_port(port[1..]);
		if (catch number) return false;
		found.port = number;
	}
	if (!valid_address(text)) return false;
	found.address = text;
	*server = found;
	return true;
}

extern fn CInt access(ZString path, CInt mode) @private;

<* The paths of private keys next to which a public one lies. None of them is opened. *>
fn String[] find_keys()
{
	const String PUBLIC = ".pub";
	String home = home_directory();
	List{String} keys;
	keys.tinit();
	Glob found;
	if (home.len && !glob(string::tformat("%s/.ssh/*%s", home, PUBLIC).zstr_tcopy(), 0, null, &found))
	{
		foreach (path : found.paths[:found.count])
		{
			String key = path.str_view();
			key = key[:key.len - PUBLIC.len];
			if (access(key.zstr_tcopy(), 0)) continue;
			key = string::tformat("~%s", key[home.len..]);
			if (valid_key(key)) keys.push(key);
		}
	}
	if (home.len) globfree(&found);
	return keys.array_view();
}

<* Why this cannot be the path of a private key, or nothing. *>
fn String key_problem(String key)
{
	if (!valid_key(key)) return "The key is given by its path, like ~/.ssh/id_ed25519.";
	if (key.ends_with(".pub")) return "This is the public key. ssh needs the one without .pub.";
	if (access(expand_home(key).zstr_tcopy(), 0)) return "There is no such file.";
	return "";
}

// ---- The file of the terminal ----

fn String own_file()
{
	String base = config::directory();
	return base.len ? string::tformat("%s/servers.toml", base) : "";
}

fn int find(Server[] servers, String name)
{
	foreach (int i, &server : servers) if (server.name == name) return i;
	return -1;
}

<*
 Reads servers from the text of the file, in which every table is one. Strings are allocated with the temp allocator.
 @param file : "Only used in messages"
*>
fn Server[] parse_servers(String text, String file, Problems* problems)
{
	Server[] servers = mem::temp_array(Server, MAX_SERVERS);
	int count;
	Entries entries = { .name = file, .problems = problems, .free_names = true };
	if (!entries.start(text)) return {};
	while (entries.next())
	{
		int index = find(servers[:count], entries.table);
		if (index < 0)
		{
			if (!valid_name(entries.table) || count == MAX_SERVERS)
			{
				problems.add(file, entries.line, count == MAX_SERVERS ? "too many servers" : "[%s] cannot be a name", entries.table);
				continue;
			}
			index = count++;
			servers[index] = { .name = entries.table, .own = true };
		}
		Server* server = &servers[index];
		Value* value = &entries.value;
		bool valid;
		switch (entries.key)
		{
			case "address":
				valid = value.kind == STRING && valid_address(value.text);
				if (valid) server.address = value.text;
			case "user":
				valid = value.kind == STRING && valid_user(value.text);
				if (valid) server.user = value.text;
			case "port":
				valid = value.kind == INTEGER && value.number >= 1 && value.number <= 65535;
				if (valid) server.port = (int)value.number;
			case "key":
				valid = value.kind == STRING && valid_key(value.text);
				if (valid) server.key = value.text;
			case "color":
				uint? color = value.kind == STRING ? config::read_color(value.text) : config::SYNTAX_ERROR~;
				valid = @ok(color);
				if (try color)
				{
					server.color = color;
					server.colored = true;
				}
			default:
				problems.add(file, entries.line, "there is no setting %s for servers", entries.key);
				continue;
		}
		if (!valid) problems.add(file, entries.line, "%s.%s: this value is not possible", server.name, entries.key);
	}
	// Without an address the name has to say something to `ssh`.
	int kept;
	foreach (&server : servers[:count])
	{
		server.by_name = !server.address.len;
		if (server.by_name && !valid_alias(server.name))
		{
			problems.add(file, 0, "%s: an address is missing", server.name);
			continue;
		}
		if (server.by_name && (server.user.len || server.port || server.key.len))
		{
			problems.add(file, 0, "%s: user, port and key need an address", server.name);
			server.user = "";
			server.port = 0;
			server.key = "";
		}
		servers[kept++] = *server;
	}
	return servers[:kept];
}

<* A server as a table of the file. *>
fn String Server.table(&self)
{
	DString out;
	out.init(tmem);
	out.appendf("[%s]\n", is_bare(self.name) ? self.name : config::quote(self.name));
	if (!self.by_name)
	{
		out.appendf("address = %s\n", config::quote(self.address));
		if (self.user.len) out.appendf("user = %s\n", config::quote(self.user));
		if (self.port) out.appendf("port = %d\n", self.port);
		if (self.key.len) out.appendf("key = %s\n", config::quote(self.key));
	}
	if (self.colored) out.appendf("color = \"#%06x\"\n", self.color);
	return out.str_view();
}

fn bool is_bare(String name) @private
{
	foreach (c : name) if (!c.is_alnum() && c != '_' && c != '-') return false;
	return true;
}

<*
 Puts a table into the text of the file, in the place of the one with this name or else at the end. Everything else stays
 as it is, with the comments in it.
 @param table : "Empty to remove the old one"
*>
fn String replace_table(String text, String name, String table)
{
	DString out;
	out.init(tmem);
	bool placed;
	sz start;
	while (true)
	{
		sz from = start;
		sz end = config::find_table(text, name, &from);
		if (!end) break;
		out.append_string(text[start:from - start]);
		if (!placed) out.append_string(table);
		placed = true;
		start = end;
		// The line that divided it from the next one.
		if (!table.len && start < text.len && text[start] == '\n') start++;
	}
	out.append_string(text[start..]);
	if (placed || !table.len) return out.str_view();
	if (text.len && text[^1] != '\n') out.append_char('\n');
	if (text.len) out.append_char('\n');
	out.append_string(table);
	return out.str_view();
}

<*
 Writes a server into the file of the terminal.
 @param name : "What it was called before, empty for a new one"
 @param server : "Null to remove it"
 @param problem : "Why it failed"
*>
fn void? change_file(String name, Server* server, String* problem)
{
	String path = own_file();
	if (!path.len)
	{
		*problem = "there is no home directory";
		return config::BAD_FILE~;
	}
	// Another window may have changed it in the meantime.
	String? old = config::read_file(path, config::MAX_FILE, problem);
	if (catch err = old)
	{
		if (err != config::NO_FILE) return err~;
		old = "# Servers for the list of baremTTY (Ctrl+Shift+S).\n";
	}
	String text = replace_table(old ?? "", name.len ? name : server.name, server ? server.table() : "");
	if (text.len > config::MAX_FILE)
	{
		*problem = "the file is too large";
		return config::BAD_FILE~;
	}
	config::write_file(path, text, problem)!;
}
