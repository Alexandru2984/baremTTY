module bt;
import std::io, std::core::log;
import bt::app;

const String VERSION = "0.1.0";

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
		io::printfn("baremtty %s", VERSION);
		return 0;
	}

	log::set_priority_all(options.diagnostics ? log::LogPriority.DEBUG : log::LogPriority.WARN);
	if (catch err = app::run(options))
	{
		log::error("exiting: %s", err);
		return 1;
	}
	return 0;
}
