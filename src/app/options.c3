<* Command line parsing. *>
module bt::app;
import bt::gfx;

const String USAGE = `usage: baremtty [options]

  --help              show this help and exit
  --version           show the version and exit
  --renderer=NAME     rendering backend; only 'software' exists
  --cpu-path=NAME     pixel kernels: auto (default), c3, sse2 or avx2
  --font=PATH         font file to use instead of the system monospace font
  --diagnostics       log debug messages and print a summary on exit
  --frame-test=N      draw N animated frames paced by the compositor, then exit
`;

excuse INVALID_ARGUMENTS;

struct Options
{
	bool help;
	bool version;
	bool diagnostics;
	String font_path;
	<* Kernel selection; only meaningful when forced, otherwise the best supported path is used. *>
	bool force_cpu_path;
	CpuPath cpu_path;
	<* Number of frames to draw in the frame pacing test, 0 for normal operation. *>
	int frame_test;
}

const int MAX_TEST_FRAMES @private = 1_000_000;

<*
 @param [in] args : "Arguments without the program name"
 @param [out] message : "Explains a failure, allocated with the temp allocator"
*>
fn Options? parse_options(String[] args, String* message)
{
	*message = "";
	Options options;
	foreach (arg : args)
	{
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
			case "--diagnostics": options.diagnostics = true;
			case "--renderer":
				needs_value = true;
				if (has_value && value != "software")
				{
					*message = string::tformat("unknown renderer '%s', only 'software' is available", value);
					return INVALID_ARGUMENTS~;
				}
			case "--cpu-path":
				needs_value = true;
				options.force_cpu_path = value != "auto";
				if (!has_value || !options.force_cpu_path) break;
				CpuPath? path = CpuPath::lookup_field(label, value);
				if (catch path)
				{
					*message = string::tformat("unknown CPU path '%s', expected auto, c3, sse2 or avx2", value);
					return INVALID_ARGUMENTS~;
				}
				options.cpu_path = path;
			case "--font":
				needs_value = true;
				options.font_path = value;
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
