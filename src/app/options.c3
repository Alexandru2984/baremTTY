<* Command line parsing. *>
module bt::app;
import bt::config;

const String USAGE = `usage: baremtty [options] [-e COMMAND [ARGUMENTS...]]

  -e COMMAND...       run a program instead of the shell; must come last
  --help              show this help and exit
  --version           show the version and exit

  --config=PATH       settings to use instead of ~/.config/baremtty/config.toml
  --no-config         do not read any settings
  --check-config      report mistakes in the settings and exit
  --set=KEY=VALUE     change one setting, for example --set=cursor.style=bar

  --font=PATH         font file to use instead of a font of the system
  --font-size=N       size of the text in pixels, 15 by default
  --title-bar         draw the own title bar even if the compositor offers one
  --renderer=NAME     rendering backend; only 'software' exists
  --cpu-path=NAME     pixel kernels: auto (default), c3, sse2 or avx2

  --diagnostics       log debug messages and print a summary on exit
  --frame-log=PATH    write the times of every frame to a file
  --demo              show the demonstration of the renderer instead of a terminal
  --frame-test=N      draw N animated frames paced by the compositor, then exit
`;

excuse INVALID_ARGUMENTS;

struct Options
{
	bool help;
	bool version;
	bool check_config;
	bool no_config;
	String config_path;
	<* `key=value`, in this order after the configuration file. *>
	String[MAX_CHANGES] changes;
	int change_count;
	<* Filled by load_config(). *>
	Config config;
	bool config_read;

	String font_path;
	<* Number of frames to draw in the frame pacing test, 0 for normal operation. *>
	int frame_test;
	bool demo;
	bool title_bar;
	<* The program to run and its arguments. Empty for the shell. *>
	String[] command;
	<* The arguments before it as they were given, for other windows. *>
	String[] arguments;
}

const int MAX_CHANGES @private = 64;
const int MAX_TEST_FRAMES @private = 1_000_000;

<*
 @param [in] args : "Arguments without the program name"
 @param [out] message : "Explains a failure, allocated with the temp allocator"
*>
fn Options? parse_options(String[] args, String* message)
{
	*message = "";
	Options options = { .arguments = args };
	foreach (index, arg : args)
	{
		if (arg == "-e")
		{
			options.arguments = args[:index];
			options.command = args[index + 1..];
			if (options.command.len) return options;
			*message = "option '-e' needs a command";
			return INVALID_ARGUMENTS~;
		}
		String name = arg;
		String value;
		bool has_value;
		if (try position = arg.index_of_char('='))
		{
			name = arg[:position];
			value = arg[position + 1..];
			has_value = true;
		}
		bool needs_value = false;
		switch (name)
		{
			case "--help":        options.help = true;
			case "--version":     options.version = true;
			case "--diagnostics": options.change("diagnostics.enabled", "true", message)!;
			case "--no-config":   options.no_config = true;
			case "--check-config": options.check_config = true;
			case "--config":
				needs_value = true;
				options.config_path = value;
			case "--set":
				needs_value = true;
				if (value.len) options.change("", value, message)!;
			case "--frame-log":
				needs_value = true;
				if (value.len) options.change("diagnostics.frame_log", value, message)!;
			case "--demo":        options.demo = true;
			case "--title-bar":   options.title_bar = true;
			case "--renderer":
				needs_value = true;
				if (has_value && value != "software")
				{
					*message = string::tformat("unknown renderer '%s', only 'software' is available", value);
					return INVALID_ARGUMENTS~;
				}
			case "--cpu-path":
				needs_value = true;
				if (value.len) options.change("renderer.cpu_path", value, message)!;
			case "--font":
				needs_value = true;
				options.font_path = value;
			case "--font-size":
				needs_value = true;
				if (value.len) options.change("font.size", value, message)!;
			case "--frame-test":
				needs_value = true;
				options.frame_test = value.to_int() ?? 0;
				if (has_value && (options.frame_test < 1 || options.frame_test > MAX_TEST_FRAMES))
				{
					*message = string::tformat("--frame-test needs a number from 1 to %d", MAX_TEST_FRAMES);
					return INVALID_ARGUMENTS~;
				}
			default:
				*message = string::tformat("unknown option '%s'", arg);
				return INVALID_ARGUMENTS~;
		}
		if (needs_value != has_value || (needs_value && !value.len))
		{
			*message = string::tformat(needs_value ? "option '%s' needs a value" : "option '%s' takes no value", name);
			return INVALID_ARGUMENTS~;
		}
	}
	return options;
}

<* Remembers a setting from the command line. In contrast to the file, mistakes are errors there. *>
fn void? Options.change(&self, String key, String value, String* message)
{
	String change = key.len ? string::tformat("%s=%s", key, value) : value;
	Problems problems;
	problems.text.init(tmem);
	Config check = config::defaults();
	check.override(change, &problems);
	if (self.change_count == MAX_CHANGES) problems.add("--set", 0, "too many settings");
	if (problems.count)
	{
		*message = problems.text.str_view().trim();
		return INVALID_ARGUMENTS~;
	}
	self.changes[self.change_count++] = change;
}

<* Reads the configuration file and applies the settings of the command line on top of it. *>
fn void Options.load_config(&self, Problems* problems)
{
	self.config = config::defaults();
	if (!self.no_config)
	{
		bool named = self.config_path.len != 0;
		self.config_read = self.config.load(named ? self.config_path : config::default_path(), named, problems);
	}
	foreach (change : self.changes[:self.change_count]) self.config.override(change, problems);
}
