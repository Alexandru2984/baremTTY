<* Small files that people write by hand, and that the terminal replaces only as a whole. *>
module bt::config;
import std::core::log, std::math, libc;

excuse NO_FILE;
<* There is something, but it cannot be read or written. *>
excuse BAD_FILE;

extern fn CInt open_file(ZString path, CInt flags, uint mode = 0) @cname("open") @private;
extern fn CInt make_directory(ZString path, uint mode) @cname("mkdir") @private;
extern fn CInt rename_file(ZString from, ZString to) @cname("rename") @private;
extern fn CInt unlink(ZString path) @private;
extern fn CInt fsync(CInt descriptor) @private;
extern fn ZString realpath(ZString path, char* resolved) @private;
extern fn CInt getpid() @private;

const CInt O_WRONLY @private = 1;
const CInt O_CREAT @private = 0x40;
const CInt O_EXCL @private = 0x80;
const CInt O_NONBLOCK @private = 0x800;
const CInt O_CLOEXEC @private = 0x80000;
const sz MAX_PATH = 4096;

<* The directory of all settings, or an empty string without a home directory. *>
fn String directory()
{
	ZString base = libc::getenv("XDG_CONFIG_HOME");
	// As the specification demands, a relative path is ignored.
	if (base && base.str_view().starts_with("/")) return string::tformat("%s/baremtty", base);
	ZString home = libc::getenv("HOME");
	if (!home || !home.char_len()) return "";
	return string::tformat("%s/.config/baremtty", home);
}

<*
 Reads a file into temporary memory.
 @param problem : "Why it failed"
 @return? NO_FILE, BAD_FILE
*>
fn String? read_file(String path, sz limit, String* problem)
{
	// Without waiting, in case it is a pipe.
	CInt fd = open_file(path.zstr_tcopy(), O_CLOEXEC | O_NONBLOCK);
	if (fd < 0)
	{
		CInt error = libc::errno();
		*problem = ((ZString)libc::strerror(error)).tcopy();
		return error == Errno.ENOENT ? NO_FILE~ : BAD_FILE~;
	}
	defer libc::close(fd);
	DString text;
	text.init(tmem);
	char[4096] buffer @noinit;
	while (true)
	{
		sz count = libc::read((Fd)fd, &buffer, buffer.len);
		if (count < 0)
		{
			CInt error = libc::errno();
			if (error == Errno.EINTR) continue;
			*problem = ((ZString)libc::strerror(error)).tcopy();
			return BAD_FILE~;
		}
		if (!count) return text.str_view();
		if (text.len() + count > limit)
		{
			*problem = string::tformat("larger than %d KiB, the file is ignored", limit / 1024);
			return BAD_FILE~;
		}
		text.append_string((String)buffer[:count]);
	}
}

<*
 Replaces a file, or makes it, readable by the user only. Whoever reads it sees the old or the new one, never a part.
 A link stays, and what it leads to is replaced.
 @param problem : "Why it failed"
 @return? BAD_FILE
*>
fn void? write_file(String path, String text, String* problem) => @pool()
{
	char[MAX_PATH] resolved;
	if (realpath(path.zstr_tcopy(), &resolved)) path = ((ZString)&resolved).tcopy();
	make_parents(path);
	ZString unfinished = string::tformat("%s.%d.new", path, getpid()).zstr_tcopy();
	CInt fd = open_file(unfinished, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600);
	if (fd < 0) return write_error(null, problem)~;
	while (text.len)
	{
		sz count = libc::write((Fd)fd, text.ptr, text.len);
		if (count < 0 && libc::errno() == Errno.EINTR) continue;
		if (count <= 0)
		{
			fault error = write_error(unfinished, problem);
			libc::close(fd);
			return error~;
		}
		text = text[count..];
	}
	bool written = fsync(fd) == 0;
	if (libc::close(fd) || !written || rename_file(unfinished, path.zstr_tcopy())) return write_error(unfinished, problem)~;
}

<* @param unfinished : "To be removed, or null" *>
fn fault write_error(ZString unfinished, String* problem) @private
{
	// The text belongs to the C library and outlives the pool of the caller.
	*problem = ((ZString)libc::strerror(libc::errno())).str_view();
	if (unfinished) unlink(unfinished);
	return BAD_FILE;
}

<* Makes the directories above of a file as far as they are missing. *>
fn void make_parents(String path) @private
{
	for (sz i = 1; i < path.len; i++)
	{
		if (path[i] == '/') make_directory(path[:i].zstr_tcopy(), 0o700);
	}
}
