module bt;
import std::io;

const String VERSION = "0.1.0";

fn int main(String[] args)
{
	foreach (arg : args[1..])
	{
		if (arg == "--version")
		{
			io::printfn("baremtty %s", VERSION);
			return 0;
		}
	}
	io::printn("usage: baremtty [--version]");
	return 0;
}
