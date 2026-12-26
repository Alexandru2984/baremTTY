<* Counters maintained by the windowing backend. Updating them is a handful of additions per frame. *>
module bt::diag;
import std::math;
import bt::stats;

struct Metrics
{
	long frames_submitted;
	long frame_callbacks;
	long resizes;

	<* Shared-memory pools created over the lifetime of the window. *>
	long buffer_allocations;
	long buffer_bytes;
	long buffer_bytes_peak;

	<* CPU time spent drawing one frame, in nanoseconds. *>
	Recorder render_time;
	<*
	 Time between consecutive frame callbacks while frames are submitted back to back. This is
	 the compositor's redraw hint, not a presentation timestamp.
	*>
	Recorder callback_interval;
}

fn void Metrics.buffer_allocated(&self, long bytes)
{
	self.buffer_allocations++;
	self.buffer_bytes += bytes;
	self.buffer_bytes_peak = math::max(self.buffer_bytes_peak, self.buffer_bytes);
}

fn void Metrics.buffer_freed(&self, long bytes)
{
	self.buffer_bytes -= bytes;
}
