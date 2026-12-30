<*
 A child process connected to a pseudoterminal.

 All descriptors are non-blocking and meant to be polled by the event loop of the application:
 `master` for output of the program and, while wants_to_write(), for room to write more, and
 `process` for the end of the child.
*>
module bt::pty;
import std::core::log, std::math, std::os::env, std::os::posix, std::thread, libc;

excuse SPAWN_FAILED;

struct WindowSize @private
{
	CUShort rows;
	CUShort columns;
	CUShort width;
	CUShort height;
}

const CInt O_CLOEXEC @private = 0x80000;
const CInt O_NONBLOCK @private = 0x800;
const CInt F_SETFD @private = 2;
const CInt F_SETFL @private = 4;
const CInt FD_CLOEXEC @private = 1;
const CULong TIOCSWINSZ @private = 0x5414;
const CULong TCGETS @private = 0x5401;
<* The kernel edits the line, and hands it over when it is complete. *>
const uint ICANON @private = 2;
const CULong TCSETS @private = 0x5402;
const uint IUTF8 @private = 0x4000;
const CInt SIGHUP @private = 1;
const CInt SIGNALS @private = 64;
const CInt WNOHANG @private = 1;
const CInt EIO @private = 5;

extern fn CInt forkpty(CInt* master, char* name, void* termios, WindowSize* size) @private;
extern fn CInt pidfd_open(CInt pid, CUInt flags) @private;
extern fn CInt pipe2(CInt[2]* ends, CInt flags) @private;
extern fn CInt close_range(CUInt first, CUInt last, CInt flags) @private;
extern fn CInt execvp(ZString file, ZString* arguments) @private;
extern fn void _exit(CInt status) @private;
extern fn CInt kill(CInt pid, CInt number) @private;
extern fn CInt waitpid(CInt pid, CInt* status, CInt options) @private;
extern fn CInt setenv(ZString name, ZString value, CInt overwrite) @private;
extern fn CInt unsetenv(ZString name) @private;
extern fn CInt sigemptyset(void* set) @private;
extern fn CInt sigprocmask(CInt how, void* set, void* old) @private;
extern fn CInt getuid() @private;
extern fn CInt tcgetpgrp(CInt fd) @private;
extern fn sz readlink(ZString path, char* buffer, sz size) @private;
extern fn CInt ioctl_size(CInt fd, CULong request, WindowSize* size) @cname("ioctl") @private;
extern fn CInt ioctl_settings(CInt fd, CULong request, LineSettings* settings) @cname("ioctl") @private;
extern fn CLong system_call(CLong number, ...) @cname("syscall") @private;

<* How the kernel treats input and output. This is not the struct termios of the C library. *>
struct LineSettings @private
{
	uint input;
	uint output;
	uint control;
	uint local;
	char discipline;
	char[19] characters;
}
$assert LineSettings::size == 36;

<* What the kernel does with a signal, on x86-64. This is not the struct sigaction of the C library. *>
struct SignalAction @private
{
	void* handler;
	CULong flags;
	void* restorer;
	ulong mask;
}

<* The part of struct passwd that comes before pw_shell in glibc and musl on x86-64. *>
struct Passwd @private
{
	ZString name;
	ZString password;
	CInt uid;
	CInt gid;
	ZString gecos;
	ZString directory;
	ZString shell;
}
extern fn Passwd* getpwuid(CInt uid) @private;

<* A program that does not read its input must not make the terminal use up all memory. *>
const sz MAX_QUEUE = 32 << 20;
<* Answers are of no use to it either. They stop early, so that they leave room for the keyboard. *>
const sz MAX_QUEUED_ANSWERS = 1 << 20;

struct Pty
{
	CInt master;
	<* A pidfd: readable once the child has ended. *>
	CInt process;
	CInt pid;
	<* Written to the terminal, but not yet accepted by the kernel. *>
	DString queue;
	sz queue_start;
	bool hung_up;
	<* Of the child, as a shell would report it. Valid once ended() returns true. *>
	int exit_status;
	<* That has ended the child, 0 if it has ended by itself. *>
	int ending_signal;
}

<* The shell of the user: $SHELL, the one in the user database, or /bin/sh. *>
fn ZString default_shell()
{
	ZString shell = libc::getenv("SHELL");
	if (shell && shell.char_len()) return shell;
	Passwd* user = getpwuid(getuid());
	if (user && user.shell && user.shell.char_len()) return user.shell;
	return "/bin/sh";
}

<*
 Starts a program in a terminal of the given size.

 @param [in] arguments : "The program, looked up in $PATH, and its arguments; empty for the shell"
 @param directory : "Where it starts, if this exists. Otherwise and if it is empty, in that of this process"
 @return? SPAWN_FAILED : "The reason was logged"
*>
fn Pty? spawn(String[] arguments, int columns, int rows, String term, String version, String directory = "") => @pool()
{
	// Everything is prepared before the fork. The child only makes system calls.
	ZString[] list = mem::temp_array(ZString, math::max(arguments.len, (sz)1) + 1);
	if (arguments.len)
	{
		foreach (i, argument : arguments) list[i] = argument.zstr_tcopy();
	}
	else
	{
		list[0] = default_shell();
	}
	ZString terminal_version = version.zstr_tcopy();
	ZString terminal_name = term.zstr_tcopy();
	ZString start = directory.zstr_tcopy();
	// Reports a failed exec. A successful one closes it.
	CInt[2] status;
	if (pipe2(&status, O_CLOEXEC) != 0) return spawn_error("pipe2", libc::errno())~;

	WindowSize size = window_size(columns, rows);
	CInt master;
	CInt pid = forkpty(&master, null, null, &size);
	if (pid < 0)
	{
		CInt error = libc::errno();
		libc::close(status[0]);
		libc::close(status[1]);
		return spawn_error("forkpty", error)~;
	}
	if (!pid)
	{
		if (start[0]) chdir(start);
		run_child(list.ptr, terminal_name, terminal_version, status[1]);
	}

	libc::close(status[1]);
	defer libc::close(status[0]);
	Pty pty = { .master = master, .process = -1, .pid = pid };
	pty.queue.init(mem);
	CInt error;
	if (libc::read((Fd)status[0], &error, CInt::size) == CInt::size)
	{
		pty.close();
		return spawn_error(list[0].str_view(), error)~;
	}
	libc::fcntl((Fd)master, F_SETFD, FD_CLOEXEC);
	libc::fcntl((Fd)master, F_SETFL, O_NONBLOCK);
	// Available since Linux 5.3 and close-on-exec by definition.
	pty.process = pidfd_open(pid, 0);
	if (pty.process < 0)
	{
		error = libc::errno();
		pty.close();
		return spawn_error("pidfd_open", error)~;
	}
	return pty;
}

fn void run_child(ZString* arguments, ZString term, ZString version, CInt status) @private
{
	setenv("TERM", term, 1);
	setenv("COLORTERM", "truecolor", 1);
	setenv("TERM_PROGRAM", "baremTTY", 1);
	setenv("TERM_PROGRAM_VERSION", version, 1);
	// Those of the terminal this one was started from. Many programs use them to find out where they run.
	ZString[*] foreign = {
		"COLUMNS", "LINES", "TERMCAP", "WINDOWID", "VTE_VERSION", "KITTY_WINDOW_ID", "KITTY_PID", "KITTY_PUBLIC_KEY", "ALACRITTY_WINDOW_ID",
		"ALACRITTY_SOCKET", "ALACRITTY_LOG", "GHOSTTY_BIN_DIR", "GHOSTTY_RESOURCES_DIR", "GHOSTTY_SHELL_FEATURES", "KONSOLE_VERSION", "WEZTERM_PANE", "WT_SESSION",
		"TERMINAL_EMULATOR", "TERM_SESSION_ID", "TMUX", "TMUX_PANE", "STY",
	};
	foreach (name : foreign) unsetenv(name);

	// Where the kernel edits the line, as for `cat`, Backspace has to remove whole characters and not bytes.
	LineSettings settings;
	if (ioctl_settings(0, TCGETS, &settings) == 0)
	{
		settings.input |= IUTF8;
		ioctl_settings(0, TCSETS, &settings);
	}

	prepare_exec();
	execvp(arguments[0], arguments);
	CInt error = libc::errno();
	libc::write((Fd)status, &error, CInt::size);
	_exit(127);
}

<*
 Ignores a signal or, with null, restores its default action. The function of the C library refuses the
 signals 32 and 33, but its posix_spawn leaves them ignored where the kernel or a sandbox has no clone3.
*>
fn void set_signal(CInt number, void* action) @private
{
	const CLong RT_SIGACTION = 13;
	SignalAction change = { .handler = action };
	system_call(RT_SIGACTION, (CLong)number, &change, null, (CLong)ulong::size);
}

<* Removes what the program should not inherit. Only makes system calls, for use after a fork. *>
fn void prepare_exec() @private
{
	// Ignored signals and the signal mask survive an exec. SIGKILL and SIGSTOP refuse, which is fine.
	for (CInt number = 1; number <= SIGNALS; number++) set_signal(number, null);
	char[128] none;
	sigemptyset(&none);
	const CInt SIG_SETMASK = 2;
	sigprocmask(SIG_SETMASK, &none, null);
	const CInt CLOSE_RANGE_CLOEXEC = 4;
	close_range(3, CUInt::max, CLOSE_RANGE_CLOEXEC);
}

fn fault spawn_error(String operation, CInt error) @private
{
	log::error("cannot start the program: %s: %s", operation, (ZString)libc::strerror(error));
	return SPAWN_FAILED;
}

fn WindowSize window_size(int columns, int rows, int width = 0, int height = 0) @private
{
	return {
		.rows = (CUShort)math::clamp(rows, 1, 65535),
		.columns = (CUShort)math::clamp(columns, 1, 65535),
		.width = (CUShort)math::clamp(width, 0, 65535),
		.height = (CUShort)math::clamp(height, 0, 65535),
	};
}

<* Tells the program about a new size in cells and in pixels. It receives SIGWINCH. *>
fn void Pty.resize(&self, int columns, int rows, int width = 0, int height = 0)
{
	if (!self.open()) return;
	WindowSize size = window_size(columns, rows, width, height);
	ioctl_size(self.master, TIOCSWINSZ, &size);
}

<*
 Reads what is available, at most buffer.len bytes. An empty result means that there is nothing
 now, or never again if `hung_up` is set.
*>
fn char[] Pty.read(&self, char[] buffer)
{
	while (true)
	{
		sz count = libc::read((Fd)self.master, buffer.ptr, buffer.len);
		if (count > 0) return buffer[:count];
		if (count == 0)
		{
			self.hung_up = true;
			return {};
		}
		CInt error = libc::errno();
		if (error == Errno.EINTR) continue;
		// EIO: no process has the terminal open any more.
		if (error != Errno.EAGAIN) self.hung_up = true;
		return {};
	}
}

<*
 Sends input to the program. What it does not accept right away is kept for flush().
 @param limit : "Everything is dropped if more than this would have to be kept"
 @return "Whether it was accepted"
*>
fn bool Pty.write(&self, String data, sz limit = MAX_QUEUE)
{
	if (!data.len || !self.open()) return true;
	if (self.queue.len() - self.queue_start + data.len > limit) return false;
	self.queue.append_string(data);
	self.flush();
	return true;
}

fn bool Pty.wants_to_write(&self) => self.queue.len() > self.queue_start;

fn void Pty.flush(&self)
{
	while (self.wants_to_write())
	{
		String rest = self.queue.str_view()[self.queue_start..];
		sz count = libc::write((Fd)self.master, rest.ptr, rest.len);
		if (count < 0)
		{
			CInt error = libc::errno();
			if (error == Errno.EINTR) continue;
			if (error == Errno.EAGAIN) return;
			break; // nobody will read it any more
		}
		self.queue_start += count;
	}
	self.queue.clear();
	self.queue_start = 0;
}

<* There is no program after close(). The number 0 would be the standard input then. *>
fn bool Pty.open(&self) => self.master > 0;

<* The group of processes that receives input, or -1. *>
fn CInt Pty.foreground(&self) => self.open() ? tcgetpgrp(self.master) : -1;

<* Whether the program started first, usually the shell, is the one that receives input. *>
fn bool Pty.in_foreground(&self) => self.open() && self.foreground() == self.pid;

<*
 Whether something else would end together with the shell. Between two commands of a loop the shell has the terminal
 itself, as if it waited for a command. But then bash, zsh and fish read single keys, and the kernel edits no lines.
 Where it does, a loop shows itself within a few milliseconds.
*>
fn bool Pty.runs_something(&self)
{
	for (int i = 0; self.open() && i < 6; i++)
	{
		if (!self.in_foreground()) return true;
		LineSettings settings;
		if (ioctl_settings(self.master, TCGETS, &settings) || !(settings.local & ICANON)) return false;
		thread::sleep_ms(1);
	}
	return false;
}

<* The name of the program that receives input, at most 15 bytes of anything. Empty if it cannot be found out. *>
fn String Pty.program(&self, Allocator allocator) => @pool()
{
	char[16] name;
	CInt descriptor = open_file(string::tformat("/proc/%d/comm", self.foreground()).zstr_tcopy(), O_CLOEXEC);
	if (descriptor < 0) return "";
	defer libc::close(descriptor);
	sz length = libc::read((Fd)descriptor, &name, name.len);
	return length > 1 ? ((String)name[:length - 1]).copy(allocator) : "";
}

<* How the program that receives input was called. Empty if that cannot be found out, or if it is more than 64 KiB. *>
fn String[] Pty.arguments(&self, Allocator allocator)
{
	char[65536] text @noinit;
	sz length;
	@pool()
	{
		CInt descriptor = open_file(string::tformat("/proc/%d/cmdline", self.foreground()).zstr_tcopy(), O_CLOEXEC);
		if (descriptor < 0) return {};
		defer libc::close(descriptor);
		while (length < text.len)
		{
			sz count = libc::read((Fd)descriptor, &text[length], (usz)(text.len - length));
			if (count <= 0) break;
			length += count;
		}
	};
	// Every one ends with a zero.
	if (!length || length == text.len || text[length - 1]) return {};
	return ((String)text[:length - 1]).copy(allocator).split(allocator, "\0");
}

<*
 The working directory of the program that receives input, or else of the one started first. Empty if neither can
 be read, for example because they belong to another user.
*>
fn String Pty.directory(&self, Allocator allocator)
{
	foreach (process : (CInt[2]) { self.foreground(), self.pid })
	{
		if (process <= 0) continue;
		String path = link_target(allocator, string::tformat("/proc/%d/cwd", process));
		if (path.len) return path;
	}
	return "";
}

<* Where a symbolic link leads, empty if that cannot be read. *>
fn String link_target(Allocator allocator, String link) => @pool()
{
	char[4096] target;
	sz length = readlink(link.zstr_tcopy(), &target, target.len);
	return length > 0 && length < target.len ? ((String)target[:length]).copy(allocator) : "";
}

<* Whether the child has ended. Only then may its exit status be collected. *>
fn bool Pty.ended(&self)
{
	if (!self.pid) return true;
	CInt status;
	if (waitpid(self.pid, &status, WNOHANG) != self.pid) return false;
	self.pid = 0;
	self.ending_signal = status & 0x7F;
	self.exit_status = self.ending_signal ? 128 + self.ending_signal : status >> 8 & 0xFF;
	return true;
}

<*
 A program that still runs receives SIGHUP. It may take its time to end or ignore this, and somebody has to collect its
 status in the end: `process` and ended() can still be used, everything else but close() can not.
*>
fn void Pty.hang_up(&self)
{
	if (self.master > 0) libc::close(self.master);
	self.master = 0;
	if (!self.ended()) kill(self.pid, SIGHUP);
	self.queue.free();
}

<* Hangs up without waiting for the end of the program. *>
fn void Pty.close(&self)
{
	self.hang_up();
	if (self.process > 0) libc::close(self.process);
	*self = {};
}
