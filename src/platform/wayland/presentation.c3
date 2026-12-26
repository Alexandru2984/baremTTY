<* Tells when frames were really shown (presentation-time). Only used while frames are logged. *>
module bt::platform::wayland;
import std::core::log;
import bt::wl, bt::diag;

<* A frame is shown one or two refreshes after its commit. *>
const int MAX_FEEDBACK @private = 8;
const uint CLOCK_MONOTONIC @private = 1;

struct PendingFeedback @private
{
	WpPresentationFeedback* handle;
	sz frame;
	Window* window;
}

<* Asks for the time at which the next commit is shown. *>
fn void Window.request_feedback(&self)
{
	if (!self.presentation || !self.presentation_usable) return;
	foreach (&entry : self.feedback)
	{
		if (entry.handle) continue;
		*entry = { .handle = self.presentation.feedback(self.surface), .frame = self.frames.last(), .window = self };
		if (entry.handle) entry.handle.add_listener(&feedback_listener, entry);
		return;
	}
}

WpPresentationListener presentation_listener @private = { .clock_id = &on_clock_id };

fn void on_clock_id(void* data, WpPresentation* self, uint id) @private
{
	((Window*)data).presentation_usable = id == CLOCK_MONOTONIC;
	if (id != CLOCK_MONOTONIC) log::warn("the compositor uses clock %d, presentation times are not logged", id);
}

WpPresentationFeedbackListener feedback_listener @private = {
	.sync_output = &on_sync_output,
	.presented = &on_presented,
	.discarded = &on_discarded,
};

fn void on_sync_output(void* data, WpPresentationFeedback* self, WlOutput* output) @private {}

fn void on_presented(void* data, WpPresentationFeedback* self, uint seconds_high, uint seconds_low, uint nanoseconds, uint refresh,
                     uint sequence_high, uint sequence_low, uint flags) @private
{
	PendingFeedback* entry = data;
	long time = (long)((ulong)seconds_high << 32 | seconds_low) * 1_000_000_000 + (long)nanoseconds;
	entry.window.frames.presented(entry.frame, time, (long)refresh, (long)((ulong)sequence_high << 32 | sequence_low), flags);
	wl::wl_proxy_destroy(self);
	*entry = {};
}

<* It was replaced by a later frame before it could be shown, or the window is not visible. *>
fn void on_discarded(void* data, WpPresentationFeedback* self) @private
{
	PendingFeedback* entry = data;
	entry.window.frames.presented(entry.frame, diag::DISCARDED);
	wl::wl_proxy_destroy(self);
	*entry = {};
}
