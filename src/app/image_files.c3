<*
 Files that programs name instead of sending an image. The name may come from another machine, so a program can only
 name temporary files made for this purpose, or any regular file if the user allows it. The program is never told
 why a file was not read. The log says it.
*>
module bt::app;
import std::core::log, std::math @norecurse, std::os::env, libc;
import bt::term;

<* No image needs more, see term::MAX_IMAGE_BYTES. *>
const sz MAX_IMAGE_FILE @private = 256 << 20;
<* What the names of temporary files have to contain, according to the protocol. *>
const String IMAGE_FILE_MARK @private = "tty-graphics-protocol";
const CInt IMAGE_FILE_FLAGS @private = 0x80000 | 0x20000 | 0x800 | 0x100; // O_CLOEXEC, O_NOFOLLOW, O_NONBLOCK, O_NOCTTY
const uint FILE_KIND @private = 0o170000;

extern fn ZString resolve_path(ZString path, char* buffer) @cname("realpath") @private;
extern fn CInt open_image(ZString path, CInt flags) @cname("open") @private;
extern fn CInt stat_descriptor(CInt descriptor, Stat* result) @cname("fstat") @private;
extern fn sz read_at(CInt descriptor, char* buffer, usz size, sz offset) @cname("pread") @private;
extern fn CInt remove_file(ZString path) @cname("unlink") @private;
extern fn CUInt own_user() @cname("getuid") @private;

<* A term::ImageFileReader. *>
fn char[]? read_image_file(String name, bool temporary, sz offset, sz size) => @pool()
{
	char[4096] buffer;
	ZString path = resolve_path(name.zstr_tcopy(), &buffer);
	if (!path) return refuse(name, "there is no such file")~;
	String resolved = path.str_view();
	if (!is_allowed_place(resolved, temporary)) return refuse(name, "files there are not read")~;
	// Before it is opened, which has an effect on some special files.
	Stat status;
	if (libc::stat(path, &status) || !is_own_file(&status, temporary)) return refuse(name, "not a regular file")~;
	CInt descriptor = open_image(path, IMAGE_FILE_FLAGS);
	if (descriptor < 0) return refuse(name, "it cannot be opened")~;
	defer libc::close((Fd)descriptor);
	if (stat_descriptor(descriptor, &status) || !is_own_file(&status, temporary)) return refuse(name, "not a regular file any more")~;
	defer if (temporary) remove_file(path);

	sz available = (sz)status.st_size - offset;
	if (!size) size = available;
	if (size <= 0 || size > available || size > MAX_IMAGE_FILE) return refuse(name, "its size is wrong")~;
	char[] contents = mem::alloc_array(char, size);
	sz length;
	while (length < size)
	{
		sz count = read_at(descriptor, contents.ptr + length, (usz)(size - length), offset + length);
		if (count <= 0) break;
		length += count;
	}
	if (length == size) return contents;
	mem::free(contents.ptr);
	return refuse(name, "it cannot be read")~;
}

fn fault refuse(String name, String reason) @private
{
	// The name can contain anything.
	log::info("an image file was refused: %s (%d bytes of name)", reason, name.len);
	return term::UNREADABLE_FILE;
}

<* @param path : "Without symbolic links" *>
fn bool is_allowed_place(String path, bool temporary) @private => @pool()
{
	if (!temporary)
	{
		String[*] special = { "/proc/", "/sys/", "/dev/", "/run/" };
		foreach (place : special) if (path.starts_with(place)) return false;
		return true;
	}
	if (!path.contains(IMAGE_FILE_MARK)) return false;
	if (path.starts_with("/tmp/") || path.starts_with("/dev/shm/")) return true;
	String chosen = env::tget_var("TMPDIR") ?? "";
	while (chosen.len && chosen[^1] == '/') chosen = chosen[:chosen.len - 1];
	return chosen.len && path.len > chosen.len && path.starts_with(chosen) && path[chosen.len] == '/';
}

<* Nobody else can have a temporary file of theirs read and removed. *>
fn bool is_own_file(Stat* status, bool temporary) @private
{
	return (uint)status.st_mode & FILE_KIND == libc::S_IFREG && (!temporary || status.st_uid == own_user());
}
