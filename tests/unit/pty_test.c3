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
import std::core::test, std::net::os, libc;
import bt::pty;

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

fn void a_missing_program_is_reported()
{
	Pty? pty = pty::spawn({ "/does/not/exist" }, 80, 24, "xterm-256color", "1");
	test::@error(pty, pty::SPAWN_FAILED);
}
