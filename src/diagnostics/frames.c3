<*
 The times of every frame, for measurements of latency and pacing. They are kept in memory while the
 terminal runs and written at its end, so that no file is touched in between.

 All times are of CLOCK_MONOTONIC in nanoseconds, 0 if unknown. `presented` is what the compositor
 reports, or DISCARDED. What the screen does afterwards nobody can know without a camera or a light sensor.
*>
module bt::diag;
import std::io, std::core::log, std::math;

<* The way of a key press or click through the terminal and the program. *>
struct InputTimes
{
	<* The event was taken from the queue. *>
	long received;
	<* It was encoded and given to the pseudoterminal. *>
	long written;
	<* The first output after that was read. Usually but not necessarily it is the answer. *>
	long answered;
	<* That output was interpreted, the grid is up to date. *>
	long interpreted;
}

const long DISCARDED = -1;

struct FrameTimes
{
	<* The oldest input whose effect the frame shows. *>
	InputTimes input;
	<* Start and end of drawing. *>
	long drawing;
	long drawn;
	<* The compositor was told. *>
	long committed;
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

fn void FrameLog.committed(&self, long time)
{
	if (self.enabled && self.count) self.entries[self.count - 1].committed = time;
}

fn void FrameLog.presented(&self, sz frame, long time, long refresh = 0, long sequence = 0, uint kind = 0)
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
	io::fprintn(&file, "received,written,answered,interpreted,drawing,drawn,committed,callback,presented,refresh,sequence,kind,chained")!;
	foreach (&e : self.entries[:self.count])
	{
		io::fprintfn(&file, "%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d", e.input.received, e.input.written, e.input.answered,
			e.input.interpreted, e.drawing, e.drawn, e.committed, e.callback, e.presented, e.refresh, e.sequence, e.kind, (int)e.chained)!;
	}
}

fn void FrameLog.free(&self)
{
	if (self.entries.len) mem::free(self.entries.ptr);
	*self = {};
}
