module bt::tests::pty @private;
import std::net::os, std::time;
import bt::pty;

<* Collects the output until the program ends and `out` contains `expected`, or two seconds passed. *>
fn void read_until(Pty* pty, DString* out, String expected)
{
	Clock start = clock::now();
	char[4096] buffer;
	while ((long)start.to_now() < 2_000_000_000)
	{
		if (out.str_view().contains(expected)) return;
		Posix_pollfd[1] wait = {{ .fd = pty.master, .events = pty.wants_to_write() ? os::POLLIN | os::POLLOUT : os::POLLIN }};
		os::poll(&wait, 1, 100);
		pty.flush();
		while (true)
		{
			char[] data = pty.read(&buffer);
			if (!data.len) break;
			out.append_string((String)data);
		}
	}
}

module bt::tests::pty @test;
import std::core::test, std::net::os, std::thread, std::time, libc;
import bt::pty @public;

fn void a_program_runs_in_a_terminal_of_the_right_size()
{
	Pty pty = pty::spawn({ "sh", "-c", "tty -s && stty size && echo $TERM $COLORTERM; trap 'stty size; exit' WINCH; echo ready; while :; do sleep 0.02; done" }, 91, 17, "xterm-256color", "1.2")!!;
	defer pty.close();
	DString out;
	out.init(mem);
	defer out.free();
	read_until(&pty, &out, "ready");
	test::eq(out.str_view(), "17 91\r\nxterm-256color truecolor\r\nready\r\n");
	out.clear();
	pty.resize(40, 12);
	read_until(&pty, &out, "12 40");
	test::eq(out.str_view(), "12 40\r\n");
}

fn void input_reaches_the_program()
{
	// The pause makes sure that nothing is read before everything was offered.
	Pty pty = pty::spawn({ "sh", "-c", "stty raw -echo; echo go; sleep 0.3; head -c 300000 | cksum" }, 80, 24, "xterm-256color", "1")!!;
	defer pty.close();
	DString out;
	out.init(mem);
	defer out.free();
	read_until(&pty, &out, "go");
	// Far more than the kernel buffers, so most of it has to wait in the queue.
	DString data;
	data.init(mem);
	defer data.free();
	for (int i = 0; i < 300000; i++) data.append_char('a');
	pty.write(data.str_view());
	test::eq(pty.wants_to_write(), true);
	out.clear();
	read_until(&pty, &out, " 300000");
	test::eq(out.str_view().contains("3840314805 300000"), true);
	test::eq(pty.wants_to_write(), false);
}

fn void backspace_removes_a_whole_character()
{
	Pty pty = pty::spawn({ "sh", "-c", "stty -echo; echo go; read -r line; echo \"<$line>\"" }, 80, 24, "xterm-256color", "1")!!;
	defer pty.close();
	DString out;
	out.init(mem);
	defer out.free();
	read_until(&pty, &out, "go");
	pty.write("aț世\x7f\x7fb\n");
	read_until(&pty, &out, ">");
	assert(out.str_view().contains("<ab>"), "%s", out.str_view());
}

fn void the_end_of_the_program_is_noticed()
{
	Pty pty = pty::spawn({ "true" }, 80, 24, "xterm-256color", "1")!!;
	defer pty.close();
	Posix_pollfd[1] wait = {{ .fd = pty.process, .events = os::POLLIN }};
	test::eq(os::poll(&wait, 1, 2000), 1);
	test::eq(pty.ended(), true);
	char[16] buffer;
	test::eq(pty.read(&buffer).len, 0L);
	test::eq(pty.hung_up, true);
}

fn void closing_hangs_up()
{
	Pty pty = pty::spawn({ "sleep", "100" }, 80, 24, "xterm-256color", "1")!!;
	CInt process = pty.process;
	pty.process = -1;
	pty.close();
	Posix_pollfd[1] wait = {{ .fd = process, .events = os::POLLIN }};
	test::eq(os::poll(&wait, 1, 2000), 1);
	libc::close(process);
}

<* The program starts with a clean slate, however the terminal itself was started. *>
fn void nothing_is_inherited()
{
	libc::setenv("KITTY_WINDOW_ID", "7", 1);
	libc::setenv("TMUX", "/tmp/x", 1);
	defer
	{
		libc::unsetenv("KITTY_WINDOW_ID");
		libc::unsetenv("TMUX");
	}
	// SIGUSR1 and those that the C library keeps for itself.
	CInt[3] ignored = { 10, 32, 33 };
	foreach (number : ignored) pty::set_signal(number, (void*)(uptr)1); // SIG_IGN
	defer foreach (number : ignored) pty::set_signal(number, null);
	CInt[2] leaked;
	pty::pipe2(&leaked, 0); // not even closed on exec
	defer libc::close(leaked[0]);
	defer libc::close(leaked[1]);

	// Open files (3 is the directory itself), environment, ignored signals, and whether it leads the session of the terminal.
	Pty pty = pty::spawn({ "sh", "-c", "echo $(ls /proc/self/fd | wc -l) [$KITTY_WINDOW_ID$TMUX] $TERM_PROGRAM; grep SigIgn /proc/$$/status; ps -o sid=,tpgid= -p $$ | tr -s ' '; echo $$ end" },
	                     80, 24, "xterm-256color", "1")!!;
	defer pty.close();
	DString out;
	out.init(mem);
	defer out.free();
	read_until(&pty, &out, " end");
	String text = out.str_view();
	assert(text.starts_with("4 [] baremTTY\r\nSigIgn:\t0000000000000000\r\n"), "%s", text);
	@pool()
	{
		String identity = string::tformat("%d %d\r\n%d end", pty.pid, pty.pid, pty.pid);
		assert(text.contains(identity), "%s", text);
	};
}

fn void the_exit_status_is_kept()
{
	String[2][*] cases = { { "exit 3", "3" }, { "kill -9 $$", "137" }, { "true", "0" } };
	foreach (c : cases)
	{
		Pty pty = pty::spawn({ "sh", "-c", c[0] }, 80, 24, "xterm-256color", "1")!!;
		defer pty.close();
		Posix_pollfd[1] wait = {{ .fd = pty.process, .events = os::POLLIN }};
		os::poll(&wait, 1, 2000);
		assert(pty.ended());
		test::eq(pty.exit_status, c[1].to_int()!!);
	}
}

<* A program that never reads cannot make the queue grow without end. *>
fn void the_queue_is_bounded()
{
	Pty pty = pty::spawn({ "sh", "-c", "stty raw -echo; echo go; sleep 100" }, 80, 24, "xterm-256color", "1")!!;
	defer pty.close();
	DString out;
	out.init(mem);
	defer out.free();
	read_until(&pty, &out, "go");
	char[] block = mem::new_array(char, 1 << 20);
	defer mem::free(block);
	int accepted;
	for (int i = 0; i < 40; i++) if (pty.write((String)block)) accepted++;
	test::eq(accepted, 32);
	assert(!pty.write("answer", pty::MAX_QUEUED_ANSWERS));
	assert(pty.queue.len() <= pty::MAX_QUEUE);
}

fn void a_missing_program_is_reported()
{
	Pty? pty = pty::spawn({ "/does/not/exist" }, 80, 24, "xterm-256color", "1");
	test::@error(pty, pty::SPAWN_FAILED);
}

fn void a_program_starts_in_a_directory()
{
	foreach (directory : (String[2]) { "/usr", "/no such directory" })
	{
		Pty pty = pty::spawn({ "sh", "-c", "pwd; echo end" }, 80, 24, "xterm-256color", "1", directory)!!;
		defer pty.close();
		DString out;
		out.init(mem);
		defer out.free();
		read_until(&pty, &out, "end");
		test::eq(out.str_view().starts_with("/usr\r\n"), directory == "/usr");
	}
}

fn void the_program_has_a_name()
{
	Pty pty = pty::spawn({ "sh", "-c", "echo ready; exec sleep 5" }, 80, 24, "xterm-256color", "1")!!;
	defer pty.close();
	Clock start = clock::now();
	String name;
	while (name != "sleep" && (long)start.to_now() < 2_000_000_000) name = pty.program(tmem);
	test::eq(name, "sleep");
}

<* A loop has the terminal itself between two commands, which must not look like a shell that waits. *>
fn void a_loop_of_the_shell_is_noticed()
{
	String[][*] shells = { { "sh", "-i" }, { "bash", "--norc", "--noprofile", "-i" } };
	foreach (shell : shells)
	{
		Pty pty = pty::spawn(shell, 80, 24, "xterm-256color", "1")!!;
		defer pty.close();
		DString out;
		out.init(mem);
		defer out.free();
		read_until(&pty, &out, "$ ");
		Clock start = clock::now();
		while (pty.runs_something() && (long)start.to_now() < 2_000_000_000) thread::sleep_ms(1);
		test::eq(pty.runs_something(), false);
		pty.write("echo g''o; while :; do sleep 0.001; done\n");
		read_until(&pty, &out, "go\r\n");
		int missed;
		for (int i = 0; i < 500; i++)
		{
			if (!pty.runs_something()) missed++;
			thread::sleep_ms(1);
		}
		test::eq(missed, 0);
		pty.hang_up();
	}
}

fn void the_status_is_collected_after_hanging_up()
{
	Pty pty = pty::spawn({ "sh", "-c", "trap 'sleep 0.1; exit 5' HUP; echo ready; while :; do sleep 0.02; done" }, 80, 24, "xterm-256color", "1")!!;
	defer pty.close();
	DString out;
	out.init(mem);
	defer out.free();
	read_until(&pty, &out, "ready");
	pty.hang_up();
	test::eq(pty.ended(), false);
	Posix_pollfd[1] wait = {{ .fd = pty.process, .events = os::POLLIN }};
	test::eq(os::poll(&wait, 1, 2000), 1);
	test::eq(pty.ended(), true);
	test::eq(pty.exit_status, 5);
}
