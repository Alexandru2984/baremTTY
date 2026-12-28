module bt;
import std::io, std::core::log, libc;
import bt::app, bt::config, bt::crash;

fn int main(String[] args) => @pool()
{
	String message;
	Options? parsed = app::parse_options(args[1..], &message);
	if (catch parsed)
	{
		io::eprintfn("baremtty: %s\nTry 'baremtty --help'.", message);
		return 2;
	}
	Options options = parsed;
	if (options.help)
	{
		io::print(app::USAGE);
		return 0;
	}
	if (options.version)
	{
		io::printfn("baremtty %s", app::VERSION);
		return 0;
	}

	crash::install(app::VERSION);
	Problems problems;
	problems.text.init(tmem);
	options.load_config(&problems);
	if (options.check_config)
	{
		io::print(problems.text.str_view());
		String path = options.config_path.len ? options.config_path : config::default_path();
		if (!options.config_read && !problems.count)
		{
			io::printfn(options.no_config ? "%s: not read" : "%s: there is no such file, the defaults apply", path);
		}
		else if (!problems.count)
		{
			io::printfn("%s: no mistakes found", path);
		}
		return problems.count ? 1 : 0;
	}
	if (problems.count) io::eprintf("%s", problems.text.str_view());

	// Whoever a paste is sent to may stop reading at any time.
	const CInt SIGPIPE = 13;
	libc::signal(SIGPIPE, (SignalFunction)(void*)(uptr)1); // SIG_IGN

	log::set_priority_all(options.config.diagnostics ? log::LogPriority.DEBUG : log::LogPriority.WARN);
	int? status = app::run(&options, &problems);
	if (catch err = status)
	{
		log::error("exiting: %s", err);
		return 1;
	}
	return status;
}
