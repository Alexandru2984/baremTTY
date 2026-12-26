<*
 The times of every frame, for measurements of latency and pacing. They are kept in memory while the
 terminal runs and written at its end, so that no file is touched in between.

 All times are of CLOCK_MONOTONIC in nanoseconds, 0 if unknown. `presented` is what the compositor
 reports. What the screen does afterwards nobody can know without a camera or a light sensor.
*>
module bt::diag;
import std::io, std::core::log, std::math;

struct FrameTimes
{
	<* The key press or click whose effect the frame shows. *>
	long input;
	<* Start and end of drawing. The commit follows right after. *>
	long drawing;
	long drawn;
	<* When the compositor was ready for the next frame. *>
	long callback;
	long presented;
	<* Time between two refreshes of the screen, as told with `presented`. *>
	long refresh;
	<* Counts the refreshes of the screen. *>
	long sequence;
	<* Bits of wp_presentation_feedback.kind: 1 synchronized, 2 and 4 time from the hardware, 8 without a copy. *>
	uint kind;
	<* Drawn in direct response to the callback of the previous frame. *>
	bool chained;
}

<* About 50 minutes at 165 Hz and 40 MiB. *>
const sz MAX_FRAMES = 500_000;

struct FrameLog
{
	bool enabled;
	FrameTimes[] entries;
	sz count;
}

fn void FrameLog.start(&self, FrameTimes times)
{
	if (!self.enabled) return;
	if (self.count == MAX_FRAMES)
	{
		self.enabled = false;
		log::warn("the log of frames is full");
		return;
	}
	if (self.count == self.entries.len)
	{
		sz length = math::min(math::max(self.entries.len * 2, (sz)4096), MAX_FRAMES);
		self.entries = ((FrameTimes*)mem::realloc(self.entries.ptr, length * FrameTimes::size))[:length];
	}
	self.entries[self.count++] = times;
}

<* Number of the latest frame. *>
fn sz FrameLog.last(&self) => self.count - 1;

fn void FrameLog.callback(&self, long time)
{
	if (self.enabled && self.count) self.entries[self.count - 1].callback = time;
}

fn void FrameLog.presented(&self, sz frame, long time, long refresh, long sequence, uint kind)
{
	if (frame < 0 || frame >= self.count) return;
	FrameTimes* entry = &self.entries[frame];
	entry.presented = time;
	entry.refresh = refresh;
	entry.sequence = sequence;
	entry.kind = kind;
}

fn void? FrameLog.write(&self, String path)
{
	File file = file::open(path, "w")!;
	defer (void)file.close();
	io::fprintn(&file, "input,drawing,drawn,callback,presented,refresh,sequence,kind,chained")!;
	foreach (&e : self.entries[:self.count])
	{
		io::fprintfn(&file, "%d,%d,%d,%d,%d,%d,%d,%d,%d", e.input, e.drawing, e.drawn, e.callback, e.presented, e.refresh,
			e.sequence, e.kind, (int)e.chained)!;
	}
}

fn void FrameLog.free(&self)
{
	if (self.entries.len) mem::free(self.entries.ptr);
	*self = {};
}
