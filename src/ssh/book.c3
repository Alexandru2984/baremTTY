<* All servers that are offered: those of the terminal, then those that only `ssh` has. *>
module bt::ssh;
import std::collections::list;
import bt::config;

struct Book
{
	Server[] servers;
	<* What is wrong with the file of the terminal, one mistake per line. *>
	String problems;
	<* See Server.command(). *>
	bool ask_alive;
}

<* Reads both files. This takes less than a millisecond, so it is done whenever the list is opened. *>
fn void Book.read(&self) => @pool()
{
	Problems problems;
	problems.text.init(tmem);
	Server[] own;
	String path = own_file();
	String problem;
	String? text = path.len ? config::read_file(path, config::MAX_FILE, &problem) : config::NO_FILE~;
	if (try text) own = parse_servers(text, "servers.toml", &problems);
	if (catch err = text) if (err != config::NO_FILE) problems.add("servers.toml", 0, "%s", problem);
	SshConfig other;
	other.read_all();
	self.fill(own, &other, problems.text.str_view());
}

<* Copies the servers, which can be in temporary memory. *>
fn void Book.fill(&self, Server[] own, SshConfig* other, String problems)
{
	self.free();
	List{Server} all;
	all.tinit();
	foreach (&server : own)
	{
		Server copy = *server;
		if (copy.by_name)
		{
			// The file only adds something to a name of `ssh`, or repeats one that it has to look up anywhere else.
			copy = other.describe(server.name);
			copy.own = true;
			copy.color = server.color;
			copy.colored = server.colored;
		}
		all.push(copy);
	}
	foreach (name : other.names)
	{
		if (all.len() >= MAX_SERVERS) break;
		if (find(own, name) < 0) all.push(other.describe(name));
	}
	self.servers = mem::new_array(Server, all.len());
	foreach (i, &server : all) self.servers[i] = server.copy(mem);
	self.problems = problems.trim().copy(mem);
	self.ask_alive = !other.sets_alive;
}

fn void Book.free(&self)
{
	foreach (&server : self.servers) server.free();
	mem::free(self.servers);
	mem::free(self.problems.ptr);
	*self = {};
}

<* The one that somebody means who has typed this after `ssh`, or null. *>
fn Server* Book.find(&self, Server* wanted)
{
	foreach (&server : self.servers)
	{
		if (wanted.by_name && server.name == wanted.name) return server;
	}
	foreach (&server : self.servers)
	{
		bool same_user = !wanted.user.len || !server.user.len || server.user == wanted.user;
		if (server.address.len && server.address == wanted.address && same_user && (server.port ?: 22) == (wanted.port ?: 22)) return server;
	}
	return null;
}
