<*
 Shared-memory framebuffers.

 Every slot owns one sealed memfd, its mapping and a wl_shm_pool covering all of it. A slot
 handed to the compositor is `busy` until wl_buffer.release and is never written, resized or
 unmapped in that state. Slots are created on demand: a compositor that copies buffers on
 commit only ever needs one, one that scans out or samples directly needs two, and the third
 covers a resize while both are in flight.
*>
module bt::platform::wayland;
import std::io, std::core::log, std::os::posix, libc;
import bt::wl, bt::gfx, bt::diag;

const int BUFFER_SLOTS @private = 3;
<* Rounding capacities up lets an interactive resize reuse the same mapping for many sizes. *>
const int CAPACITY_GRANULARITY @private = 1 << 20;

const CUInt MFD_CLOEXEC @private = 1;
const CUInt MFD_ALLOW_SEALING @private = 2;
const CInt F_ADD_SEALS @private = 1033;
const CInt F_SEAL_SEAL @private = 1;
const CInt F_SEAL_SHRINK @private = 2;

extern fn CInt memfd_create(ZString name, CUInt flags) @private;
extern fn CInt posix_fallocate(CInt fd, Off_t offset, Off_t length) @private;

excuse NO_FREE_BUFFER, SHM_ALLOCATION_FAILED;

struct ShmBuffer @private
{
	WlShmPool* pool;
	<* The whole mapping; its length is the capacity of the pool. *>
	char[] memory;
	WlBuffer* handle;
	Framebuffer view;
	<* See FrameInfo.contents. *>
	ulong contents;
	bool busy;
	BufferPool* owner;
}

struct BufferPool @private
{
	WlShm* shm;
	Metrics* metrics;
	ShmBuffer[BUFFER_SLOTS] slots;
	<* A frame could not be drawn, because all slots were in use. *>
	bool exhausted;
}

WlBufferListener buffer_listener @private = { .release = &on_buffer_release };

fn void on_buffer_release(void* data, WlBuffer* handle) @private
{
	ShmBuffer* buffer = data;
	buffer.busy = false;
	buffer.owner.exhausted = false;
}

<*
 Returns a buffer of the requested size that the compositor is not using.

 @return? NO_FREE_BUFFER : "All slots are in use; retry after the next release event"
*>
fn ShmBuffer*? BufferPool.acquire(&self, int width, int height)
{
	ShmBuffer* chosen;
	foreach (&slot : self.slots)
	{
		if (slot.busy) continue;
		if (slot.matches(width, height))
		{
			chosen = slot;
			break;
		}
		// Prefer recycling memory over allocating another slot.
		if (!chosen || (!chosen.memory.len && slot.memory.len)) chosen = slot;
	}
	if (!chosen)
	{
		self.exhausted = true;
		return NO_FREE_BUFFER~;
	}
	if (!chosen.matches(width, height)) self.reshape(chosen, width, height)!;

	// Do not keep memory for sizes that are no longer shown.
	foreach (&slot : self.slots)
	{
		if (!slot.busy && slot.memory.len && !slot.matches(width, height)) self.release_memory(slot);
	}
	return chosen;
}

fn bool ShmBuffer.matches(&self, int width, int height)
{
	return self.handle && self.view.width == width && self.view.height == height;
}

<* @require !slot.busy *>
fn void? BufferPool.reshape(&self, ShmBuffer* slot, int width, int height)
{
	Layout layout = gfx::layout_for(width, height)!;
	int capacity = (layout.size + CAPACITY_GRANULARITY - 1) & ~(CAPACITY_GRANULARITY - 1);

	bool too_small = slot.memory.len < layout.size;
	bool wasteful = slot.memory.len > (sz)capacity * 4;
	if (too_small || wasteful)
	{
		self.release_memory(slot);
		self.allocate_memory(slot, capacity)!;
	}
	else
	{
		slot.handle.destroy();
		slot.handle = null;
	}

	slot.contents = 0;
	slot.owner = self;
	slot.view = gfx::wrap(slot.memory, width, height, layout.stride)!;
	slot.handle = slot.pool.create_buffer(0, width, height, layout.stride, wl::WL_SHM_FORMAT_XRGB8888);
	if (!slot.handle) return SHM_ALLOCATION_FAILED~;
	slot.handle.add_listener(&buffer_listener, slot);
}

fn void? BufferPool.allocate_memory(&self, ShmBuffer* slot, int capacity)
{
	CInt fd = memfd_create("baremtty-framebuffer", MFD_CLOEXEC | MFD_ALLOW_SEALING);
	if (fd < 0) return shm_error("memfd_create", libc::errno())~;
	// libwayland duplicates the descriptor and the mapping keeps the file alive.
	defer libc::close(fd);

	// Reserve the pages now: running out of memory becomes an error here instead of a SIGBUS
	// while drawing.
	CInt status;
	do
	{
		status = posix_fallocate(fd, 0, capacity);
	}
	while (status == Errno.EINTR);
	if (status != 0) return shm_error("posix_fallocate", status)~;

	// Proves to the compositor that reading the mapping cannot fault. It works unsealed too.
	if (libc::fcntl((Fd)fd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_SEAL) < 0) log::debug("memfd sealing is unavailable");

	void* memory = posix::mmap(null, (usz)capacity, posix::PROT_READ | posix::PROT_WRITE, posix::MAP_SHARED, fd, 0);
	if (memory == posix::MAP_FAILED) return shm_error("mmap", libc::errno())~;

	slot.pool = self.shm.create_pool(fd, capacity);
	if (!slot.pool)
	{
		posix::munmap(memory, (usz)capacity);
		return SHM_ALLOCATION_FAILED~;
	}
	slot.memory = ((char*)memory)[:capacity];
	self.metrics.buffer_allocated(capacity);
}

fn fault shm_error(String operation, CInt error) @private
{
	log::error("%s failed: %s", operation, (ZString)libc::strerror(error));
	return SHM_ALLOCATION_FAILED;
}

fn void BufferPool.release_memory(&self, ShmBuffer* slot)
{
	if (slot.handle) slot.handle.destroy();
	if (slot.pool) slot.pool.destroy();
	if (slot.memory.len)
	{
		posix::munmap(slot.memory.ptr, slot.memory.len);
		self.metrics.buffer_freed(slot.memory.len);
	}
	*slot = {};
}

<* Only valid once the surface is gone or the connection is about to be closed. *>
fn void BufferPool.free(&self)
{
	foreach (&slot : self.slots) self.release_memory(slot);
}
