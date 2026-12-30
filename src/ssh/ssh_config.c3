<*
 Finds the servers in the configuration of `ssh`, see ssh_config(5). Only their names count, because `ssh` reads the file itself
 when it connects. What is found out about them besides is just to be shown, so conditions that would have to be
 tried (`Match`) are left out.
*>
module bt::ssh;
import std::math, std::collections::list;
import bt::config;

const sz MAX_CONFIG @private = 1024 * 1024;
<* Includes in includes, as in `ssh`. *>
const int MAX_DEPTH = 16;
const int MAX_FILES @private = 200;
const int MAX_BLOCKS @private = 4000;

<* glob_t of glibc and musl on x86-64. *>
struct Glob @private
{
	usz count;
	ZString* paths;
	usz reserved;
	char[48] rest;
}
extern fn CInt glob(ZString pattern, CInt flags, void* on_error, Glob* result) @private;
extern fn void globfree(Glob* result) @private;

<* What follows a line with `Host`. *>
struct Block @private
{
	String[] patterns;
	String address;
	String user;
	int port;
}

<* Everything is in temporary memory. *>
struct SshConfig
{
	<* In the order of the files, each once. *>
	List{String} names;
	List{Block} blocks;
	int files;
	<* The user has decided whether `ssh` asks if the other side is still there. *>
	bool sets_alive;
}

fn void SshConfig.init(&self)
{
	*self = {};
	self.names.tinit();
	self.blocks.tinit();
}

<* What `ssh` reads: the file of the user, then that of the system. *>
fn void SshConfig.read_all(&self)
{
	self.init();
	String home = home_directory();
	if (home.len) self.read(string::tformat("%s/.ssh/config", home), string::tformat("%s/.ssh", home), 0);
	self.read("/etc/ssh/ssh_config", "/etc/ssh", 0);
}

<* @param directory : "Where relative paths of includes begin" *>
fn void SshConfig.read(&self, String path, String directory, int depth)
{
	if (self.files++ >= MAX_FILES) return;
	String problem;
	if (try text = config::read_file(path, MAX_CONFIG, &problem)) self.parse(text, directory, depth);
}

fn void SshConfig.parse(&self, String text, String directory, int depth)
{
	// Settings before the first `Host` are for all.
	Block block = { .patterns = self.words("*") };
	while (text.len)
	{
		sz end = text.index_of_char('\n') ?? text.len;
		String line = text[:end].trim();
		text = text[math::min(end + 1, text.len)..];
		String keyword = next_word(&line, true);
		switch (keyword.to_lower_tcopy())
		{
			case "host":
				self.add(&block);
				block = { .patterns = self.words(line) };
				foreach (pattern : block.patterns) self.add_name(pattern);
			case "match":
				self.add(&block);
				block = {};
			case "hostname":
				String address = next_word(&line);
				if (!block.address.len) block.address = address;
			case "user":
				String user = next_word(&line);
				if (!block.user.len) block.user = user;
			case "port":
				if (!block.port) block.port = read_port(next_word(&line)) ?? 0;
			case "serveraliveinterval":
				self.sets_alive = true;
			case "include":
				// What comes first counts, so the order has to stay.
				self.add(&block);
				block = { .patterns = block.patterns };
				if (depth + 1 < MAX_DEPTH) foreach (pattern : self.words(line)) self.include(pattern, directory, depth + 1);
			default:
				break;
		}
	}
	self.add(&block);
}

fn void SshConfig.add(&self, Block* block)
{
	bool tells = block.address.len || block.user.len || block.port;
	if (tells && block.patterns.len && self.blocks.len() < MAX_BLOCKS) self.blocks.push(*block);
}

fn void SshConfig.add_name(&self, String name)
{
	// systemd has names like machine/.host for what runs on this computer.
	if (!valid_alias(name) || name[0] == '.' || name.contains_char('/') || self.names.len() >= MAX_SERVERS) return;
	foreach (known : self.names) if (known == name) return;
	self.names.push(name);
}

fn void SshConfig.include(&self, String pattern, String directory, int depth)
{
	pattern = expand_home(pattern);
	if (!pattern.starts_with("/")) pattern = string::tformat("%s/%s", directory, pattern);
	Glob found;
	if (!glob(pattern.zstr_tcopy(), 0, null, &found)) foreach (path : found.paths[:found.count]) self.read(path.tcopy(), directory, depth);
	globfree(&found);
}

fn String[] SshConfig.words(&self, String line)
{
	List{String} words;
	words.tinit();
	while (true)
	{
		String word = next_word(&line);
		if (!word.len) return words.array_view();
		words.push(word);
	}
}

<*
 Takes a word from the beginning of a line. Quotation marks can be around it, and `#` begins a comment.
 @param keyword : "`=` can follow instead of a space"
*>
fn String next_word(String* line, bool keyword = false) @private
{
	String text = line.trim_left(" \t");
	*line = "";
	if (!text.len || text[0] == '#') return "";
	if (text[0] == '"')
	{
		text = text[1..];
		sz end = text.index_of_char('"') ?? text.len;
		*line = text[math::min(end + 1, text.len)..];
		return text[:end];
	}
	sz end;
	while (end < text.len && text[end] != ' ' && text[end] != '\t' && !(keyword && text[end] == '=')) end++;
	String rest = text[end..].trim_left(" \t");
	if (keyword && rest.starts_with("=")) rest = rest[1..];
	*line = rest;
	return text[:end];
}

<* A pattern with `*` and `?`. The time it takes is at most the product of the two lengths. *>
fn bool matches(String pattern, String text)
{
	sz p, t;
	sz star = -1;
	sz tried;
	while (t < text.len)
	{
		if (p < pattern.len && pattern[p] == '*')
		{
			star = p++;
			tried = t;
			continue;
		}
		if (p < pattern.len && (pattern[p] == '?' || pattern[p] == text[t]))
		{
			p++;
			t++;
			continue;
		}
		if (star < 0) return false;
		p = star + 1;
		t = ++tried;
	}
	while (p < pattern.len && pattern[p] == '*') p++;
	return p == pattern.len;
}

<* Whether the lines after `Host` concern a name. One pattern with `!` is enough to say no. *>
fn bool Block.concerns(&self, String name)
{
	bool found;
	foreach (pattern : self.patterns)
	{
		bool negated = pattern[0] == '!';
		if (!matches(negated ? pattern[1..] : pattern, name)) continue;
		if (negated) return false;
		found = true;
	}
	return found;
}

<* A server by its name, with what the first lines that concern it say. *>
fn Server SshConfig.describe(&self, String name)
{
	Server server = { .name = name, .by_name = true };
	foreach (&block : self.blocks)
	{
		if (!block.concerns(name)) continue;
		if (!server.address.len) server.address = block.address;
		if (!server.user.len) server.user = block.user;
		if (!server.port) server.port = block.port;
	}
	if (server.address.contains("%h")) server.address = server.address.treplace("%h", name);
	if (!server.address.len) server.address = name;
	// Whatever else is in the file, only this can be shown.
	if (!valid_address(server.address)) server.address = "";
	if (!valid_user(server.user)) server.user = "";
	return server;
}
