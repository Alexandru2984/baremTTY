<*
 A report about a crash, so that the mistake can be found after the window is gone.

 It says where the program was, and nothing about what was on the screen or typed. While it is written the program is broken:
 its memory may be damaged, and the allocator may be locked. So nothing here allocates, only system calls and functions without
 locks are used, and an alarm ends the program if something waits nevertheless.
*>
module bt::crash;
import std::io, std::math, std::core::builtin, std::os::linux, std::os::posix, libc;

<* Reports are named after the second of the crash and the process. *>
const String PREFIX @private = "crash-";
const String SUFFIX @private = ".txt";

const CInt SIGABRT @private = 6;
const CUInt SECONDS_TO_REPORT @private = 5;
const int MAX_CALLS @private = 48;
<* The register rip in a ucontext_t, counted in words. The struct of the library of C3 is aligned differently. *>
const int INSTRUCTION @private = 21;
const ADDR2LINE @private = (ZString)"/usr/bin/addr2line";

extern fn CInt fork_only() @cname("_Fork") @private;
extern fn CInt backtrace(void** buffer, CInt size) @private;
extern fn CUInt alarm(CUInt seconds) @private;
extern fn void exit_now(CInt status) @cname("_exit") @private;
extern fn CInt getpid() @private;
extern fn CInt mkdir(ZString path, CUInt mode) @private;
extern fn CInt dup2(CInt from, CInt to) @private;
extern fn CInt waitpid(CInt pid, CInt* status, CInt options) @private;
extern fn CInt execve(ZString path, ZString* arguments, ZString* environment) @private;
extern fn CInt open_new(ZString path, CInt flags, CUInt mode) @cname("open") @private;

<* Everything that is needed later, prepared while the program still works. *>
struct Prepared @private
{
	char[512] directory;
	sz directory_length;
	String version;
	<* Where this program was loaded. *>
	void* base;
	bool crashed;
}
Prepared prepared @private;

<* From now on a crash leaves a report. *>
fn void install(String version)
{
	prepared.version = version;
	String directory = default_directory();
	if (directory.len < prepared.directory.len)
	{
		prepared.directory[:directory.len] = directory[..];
		prepared.directory_length = directory.len;
	}
	Linux_Dl_info info;
	if (linux::dladdr((void*)&install, &info)) prepared.base = info.dli_fbase;
	// The first call loads a library.
	void*[1] none;
	backtrace(&none, 1);

	builtin::panic = &on_panic;
	// The library of C3 has set up a stack for them, so a stack that is full can be reported too.
	CInt[*] signals = { libc::SIGSEGV, libc::SIGBUS, libc::SIGILL, libc::SIGFPE, SIGABRT };
	foreach (signal : signals) posix::install_signal_handler(signal, &on_signal);
}

<* `$XDG_STATE_HOME/baremtty`, or an empty string without a home directory. *>
fn String default_directory()
{
	ZString base = libc::getenv("XDG_STATE_HOME");
	// As the specification demands, a relative path is ignored.
	if (base && base.str_view().starts_with("/")) return string::tformat("%s/baremtty", base);
	ZString home = libc::getenv("HOME");
	if (!home || !home.str_view().starts_with("/")) return "";
	return string::tformat("%s/.local/state/baremtty", home);
}

<* The name of the newest report that is at most this old, or an empty string. *>
fn String recent_report(long seconds)
{
	String directory = default_directory();
	if (!directory.len) return "";
	DIRPtr entries = posix::opendir(directory.zstr_tcopy());
	if (!entries) return "";
	defer posix::closedir(entries);
	long oldest = now() - seconds;
	long newest = -1;
	String name = "";
	while (Posix_dirent* entry = posix::readdir(entries))
	{
		String candidate = ((ZString)&entry.name).str_view();
		if (!candidate.starts_with(PREFIX) || !candidate.ends_with(SUFFIX)) continue;
		String[] parts = candidate[PREFIX.len:candidate.len - PREFIX.len - SUFFIX.len].tsplit("-");
		if (parts.len != 2) continue;
		long time = parts[0].to_long() ?? -1;
		if (time < oldest || time <= newest) continue;
		newest = time;
		name = string::tformat("%s/%s", directory, candidate);
	}
	return name;
}

fn long now() @private
{
	Time_t time;
	libc::time(&time);
	return (long)time;
}

// ---- After the crash ----

fn void on_panic(String summary, String file, String function, int line, String format, any[] arguments) @private
{
	if (prepared.crashed) exit_now(128 + SIGABRT);
	char[512] buffer;
	String message = summary;
	if (format.len)
	{
		if (try text = io::bprintf(&buffer, format, ...arguments)) message = (String)text;
	}
	char[768] place;
	String reason = message;
	if (try text = io::bprintf(&place, "%s, in %s (%s:%d)", message, function, file, line)) reason = (String)text;
	write_report(reason, null);
	exit_now(128 + SIGABRT);
}

fn void on_signal(CInt signal, void* info, void* context) @private
{
	if (prepared.crashed) exit_now(128 + signal);
	String name = "SIGABRT";
	switch (signal)
	{
		case libc::SIGSEGV: name = "SIGSEGV";
		case libc::SIGBUS: name = "SIGBUS";
		case libc::SIGILL: name = "SIGILL";
		case libc::SIGFPE: name = "SIGFPE";
	}
	// The address follows three numbers and four unused bytes. Only a positive code means that the kernel has filled it in.
	CInt code = ((CInt*)info)[2];
	void* address = ((void**)info)[2];
	char[128] buffer;
	String reason = name;
	if (code > 0 && signal != SIGABRT)
	{
		if (try text = io::bprintf(&buffer, "%s at the address 0x%x", name, (uptr)address)) reason = (String)text;
	}
	write_report(reason, ((void**)context)[INSTRUCTION]);
	// Without a core dump, which would have the text of the terminal in it.
	exit_now(128 + signal);
}

<* @param at : "The instruction that failed, if it was one" *>
fn void write_report(String reason, void* at) @private @noinline
{
	prepared.crashed = true;
	alarm(SECONDS_TO_REPORT);
	void*[MAX_CALLS] calls;
	int count = backtrace(&calls, MAX_CALLS);
	// This function and the one that calls it are of no interest, and neither is what a signal has added.
	int first = math::min(2, count);
	for (int i = 0; i < count; i++)
	{
		if (at && calls[i] == at) first = i;
	}

	char[640] path;
	CInt file = create_report(&path);
	CInt target = file < 0 ? 2 : file;
	print(target, "baremtty %s has crashed. This report has no text of the terminal.\n\n%s\n\n", prepared.version, reason);
	for (int i = first; i < count; i++) print_call(target, calls[i], calls[i] == at);
	if (file >= 0) print_names(file, calls[first:count - first], at);

	print(2, "baremtty: crashed: %s\n", reason);
	if (file >= 0) print(2, "baremtty: there is a report in %s\n", ((ZString)&path).str_view());
}

<* A new file in the directory of the state, with its path in `path`, or a negative number. *>
fn CInt create_report(char[640]* path) @private
{
	if (!prepared.directory_length) return -1;
	String directory = (String)prepared.directory[:prepared.directory_length];
	(*path)[..] = 0;
	foreach (i, c : directory)
	{
		if (c == '/' && i) mkdir((ZString)path, 0o700);
		(*path)[i] = c;
	}
	mkdir((ZString)path, 0o700);
	if (catch io::bprintf((*path)[directory.len..path.len - 2], "/%s%d-%d%s", PREFIX, now(), getpid(), SUFFIX)) return -1;
	const CInt O_WRONLY = 1;
	const CInt O_CREAT = 0x40;
	const CInt O_EXCL = 0x80;
	const CInt O_CLOEXEC = 0x80000;
	return open_new((ZString)path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600);
}

fn void print_call(CInt target, void* call, bool exact) @private
{
	Linux_Dl_info info;
	if (!linux::dladdr(call, &info) || !info.dli_fname)
	{
		print(target, "  0x%x\n", (uptr)call);
		return;
	}
	// Without the directory, which can contain the name of the user.
	String object = info.dli_fname.str_view();
	if (try slash = object.rindex_of_char('/')) object = object[slash + 1..];
	String symbol = info.dli_sname ? info.dli_sname.str_view() : "";
	print(target, "  %s+0x%x %s%s\n", object, (uptr)call - (uptr)info.dli_fbase, symbol, exact ? " <- here" : "");
}

<*
 Lets addr2line add the names of functions and lines, if it is installed. It reads the program that runs, also if another one was
 installed in the meantime.
*>
fn void print_names(CInt file, void*[] calls, void* at) @private
{
	char[32] program;
	if (catch io::bprintf(&program, "/proc/%d/exe", getpid())) return;
	char[24][MAX_CALLS] texts;
	const ZString[*] OPTIONS = { ADDR2LINE, "-s", "-f", "-p", "-i", "-e" };
	ZString[OPTIONS.len + MAX_CALLS + 2] arguments;
	arguments[:OPTIONS.len] = OPTIONS[..];
	arguments[OPTIONS.len] = (ZString)&program;
	int count = OPTIONS.len + 1;
	foreach (i, call : calls)
	{
		Linux_Dl_info info;
		if (!linux::dladdr(call, &info) || info.dli_fbase != prepared.base) continue;
		// Others are where a call returns to, which can be the next line.
		uptr offset = (uptr)call - (uptr)prepared.base - (uptr)(call == at ? 0 : 1);
		if (catch io::bprintf(&texts[i], "0x%x", offset)) continue;
		arguments[count++] = (ZString)&texts[i];
	}
	if (count == OPTIONS.len + 1) return;
	print(file, "\n");
	// Unlike fork() this runs nothing that others have registered, and takes no locks.
	CInt child = fork_only();
	if (!child)
	{
		alarm(SECONDS_TO_REPORT);
		dup2(file, 1);
		ZString[1] environment;
		execve(ADDR2LINE, &arguments, &environment);
		exit_now(127);
	}
	CInt status;
	if (child > 0) waitpid(child, &status, 0);
}

fn void print(CInt target, String format, args...) @private
{
	char[1024] buffer;
	char[]? text = io::bprintf(&buffer, format, ...args);
	if (catch text) return;
	while (text.len)
	{
		sz written = libc::write((Fd)target, text.ptr, text.len);
		if (written <= 0) return;
		text = text[written..];
	}
}
