<* Pixel buffers enclosed by inaccessible pages: any access outside of them crashes the test. *>
module bt::tests::guarded;
import std::os::posix;

struct GuardedBuffer
{
	char[] mapping;
	<* The accessible bytes. The byte before the first and after the last one is unmapped. *>
	char[] bytes;
}

<* @require page_count > 0 *>
fn GuardedBuffer allocate(sz page_count)
{
	sz page = posix::getpagesize();
	sz total = (page_count + 2) * page;
	void* memory = posix::mmap(null, (usz)total, posix::PROT_READ | posix::PROT_WRITE, posix::MAP_PRIVATE | posix::MAP_ANONYMOUS, -1, 0);
	assert(memory != posix::MAP_FAILED);
	char* start = memory;
	assert(posix::mprotect(start, (usz)page, posix::PROT_NONE) == 0);
	assert(posix::mprotect(start + total - page, (usz)page, posix::PROT_NONE) == 0);
	return { start[:total], start[page : page_count * page] };
}

fn void GuardedBuffer.free(&self)
{
	posix::munmap(self.mapping.ptr, self.mapping.len);
}

<* SplitMix64: tiny, and stable across standard library versions, so failures reproduce. *>
struct Random
{
	ulong state;
}

fn ulong Random.next(&self)
{
	self.state += 0x9E3779B97F4A7C15;
	ulong z = self.state;
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
	z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
	return z ^ (z >> 31);
}

fn void Random.fill(&self, uint[] pixels)
{
	foreach (&pixel : pixels) *pixel = (uint)self.next();
}
