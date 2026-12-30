<* Understands how somebody has called `ssh`, to do the same again. *>
module bt::ssh;
import std::collections::list;

const int MAX_ARGUMENTS @private = 64;

struct Login
{
	<* As it was, without what only one connection can have, like forwarded ports. In temporary memory. *>
	String[] command;
	<* As far as the arguments tell. *>
	Server server;
}

<*
 Only calls that log in and nothing else are understood. A command for the other side must never run a second time without
 being asked for.
*>
fn bool read_login(String[] arguments, Login* login)
{
	// See ssh(1). Those that forward something, and others that do not matter for a shell on the other side.
	const String WITH_VALUE = "bceilmopBEFIJP";
	const String FORWARDING = "DLRwS";
	const String FLAGS = "46aCAKkqtvxXyY";
	const String FORWARDING_FLAGS = "gM";
	if (arguments.len < 2 || arguments.len > MAX_ARGUMENTS) return false;
	List{String} command;
	command.tinit();
	command.push(arguments[0]);
	Server server;
	String destination;
	bool only_words;
	for (int i = 1; i < arguments.len; i++)
	{
		String argument = arguments[i];
		if (!only_words && argument == "--")
		{
			only_words = true;
			command.push(argument);
			continue;
		}
		if (only_words || argument.len < 2 || argument[0] != '-')
		{
			// The second word begins a command.
			if (destination.len || !argument.len) return false;
			destination = argument;
			command.push(argument);
			continue;
		}
		// Several letters can share a dash, and a value can follow at once.
		for (sz at = 1; at < argument.len; at++)
		{
			char letter = argument[at];
			if (FORWARDING_FLAGS.contains_char(letter)) continue;
			if (FLAGS.contains_char(letter))
			{
				command.push(string::tformat("-%c", letter));
				continue;
			}
			bool forwards = FORWARDING.contains_char(letter);
			if (!forwards && !WITH_VALUE.contains_char(letter)) return false;
			String value = argument[at + 1..];
			if (!value.len)
			{
				if ((sz)i + 1 == arguments.len) return false;
				value = arguments[++i];
			}
			if (!forwards)
			{
				if (letter == 'o' && !harmless(value)) return false;
				command.push(string::tformat("-%c", letter));
				command.push(value);
			}
			switch (letter)
			{
				case 'l':
					if (valid_user(value)) server.user = value;
				case 'p':
					server.port = read_port(value) ?? 0;
				case 'i':
					if (valid_key(value)) server.key = value;
				default:
					break;
			}
			break;
		}
	}
	if (!destination.len || !parse_destination(destination, &server)) return false;
	// Without anything else it can be a name from the configuration.
	server.by_name = server.address == destination && valid_alias(destination);
	server.name = server.address;
	*login = { .command = command.array_view(), .server = server };
	return true;
}

<* Whether an option in the form of the configuration only concerns the connection. *>
fn bool harmless(String option) @private
{
	const String[*] REFUSED = { "remotecommand", "sessiontype", "localcommand", "permitlocalcommand", "stdinnull", "forkafterauthentication", "requesttty" };
	String line = option;
	String keyword = next_word(&line, true).to_lower_tcopy();
	foreach (refused : REFUSED) if (keyword == refused) return false;
	return true;
}
