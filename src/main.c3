module bt;
import std::io, std::core::log, libc;
import bt::app;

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

	// Whoever a paste is sent to may stop reading at any time.
	const CInt SIGPIPE = 13;
	libc::signal(SIGPIPE, (SignalFunction)(void*)(uptr)1); // SIG_IGN

	log::set_priority_all(options.diagnostics ? log::LogPriority.DEBUG : log::LogPriority.WARN);
	if (catch err = app::run(options))
	{
		log::error("exiting: %s", err);
		return 1;
	}
	return 0;
}
