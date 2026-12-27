<* Starts programs that go on independently of the terminal. *>
module bt::pty;
import std::core::log, libc;

extern fn CInt fork() @private;
extern fn CInt setsid() @private;
extern fn CInt open_file(ZString path, CInt flags) @cname("open") @private;
extern fn CInt chdir(ZString path) @private;
extern fn CInt dup2(CInt from, CInt to) @private;

const CInt O_RDWR @private = 2;

<*
 Runs a program, looked up in $PATH, without a shell. Its input and output go nowhere. It is no
 child of this process, so nobody has to wait for its end.
 @param directory : "Where it starts, if this exists. Otherwise and if it is empty, in that of this process"
 @require arguments.len > 0
 @return? SPAWN_FAILED : "The reason was logged"
*>
fn void? launch(String[] arguments, String directory = "") => @pool()
{
	ZString start = directory.zstr_tcopy();
	ZString[] list = mem::temp_array(ZString, arguments.len + 1);
	foreach (i, argument : arguments) list[i] = argument.zstr_tcopy();
	CInt[2] status;
	if (pipe2(&status, O_CLOEXEC) != 0) return spawn_error("pipe2", libc::errno())~;
	CInt pid = fork();
	if (pid < 0)
	{
		CInt error = libc::errno();
		libc::close(status[0]);
		libc::close(status[1]);
		return spawn_error("fork", error)~;
	}
	if (!pid)
	{
		// The process in between ends at once, which hands the program over to init.
		setsid();
		CInt second = fork();
		if (second) _exit(second < 0 ? 1 : 0);
		CInt nowhere = open_file("/dev/null", O_RDWR);
		for (CInt i = 0; i < 3; i++) dup2(nowhere, i);
		if (start[0]) chdir(start);
		prepare_exec();
		execvp(list[0], list.ptr);
		CInt error = libc::errno();
		libc::write((Fd)status[1], &error, CInt::size);
		_exit(127);
	}
	libc::close(status[1]);
	defer libc::close(status[0]);
	CInt ended;
	while (waitpid(pid, &ended, 0) < 0 && libc::errno() == Errno.EINTR);
	CInt error;
	if (libc::read((Fd)status[0], &error, CInt::size) == CInt::size) return spawn_error(arguments[0], error)~;
	if (ended) return SPAWN_FAILED~;
}
