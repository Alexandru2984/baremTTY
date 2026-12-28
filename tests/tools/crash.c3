<*
 Crashes on purpose, to test the report. Used by tests/integration/crashes.sh.

 usage: crash KIND
*>
module crash_test;
import std::io, libc;
import bt::crash;

const String SECRET = "text-of-the-terminal";

<* Global, so that the compiler does not leave out what happens to them. *>
char*[3] parts;

fn int main(String[] args)
{
	crash::install("1.2.3");
	char[64] screen;
	screen[:SECRET.len] = SECRET[..];
	int number = args.len;
	switch (args[1])
	{
		case "none": return 0;
		case "recent": io::printn(crash::recent_report(60));
		case "index": screen[number * 100] = 1;
		case "message": abort("%d is not %s", number, "right");
		case "null": read_from((char*)(uptr)(number * 8));
		case "stack": io::printn(endless(number));
		case "abort": libc::abort();
		case "heap":
			// The C library notices the damage inside of free(), while the allocator is locked.
			foreach (&part : parts) *part = (char*)libc::malloc(2000);
			for (int i = 0; i < 2100; i++) parts[0][i] = 0x41;
			foreach (part : parts) libc::free(part);
		default: return 2;
	}
	return screen[number];
}

fn void read_from(char* address) @noinline
{
	io::printn(*address);
}

fn int endless(int number) @noinline
{
	char[4096] room;
	room[number % 4096] = 1;
	return endless(number + 1) + room[(number + 7) % 4096];
}
