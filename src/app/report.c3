<* The summary printed by --diagnostics and --frame-test. *>
module bt::app;
import std::io;
import bt::diag, bt::stats, bt::gfx, bt::platform::wayland;

<* Writes `key=value` lines to stderr, which tests/integration/wayland.sh relies on. *>
fn void report_window(Window* window, KernelSet kernels)
{
	Metrics* metrics = &window.metrics;
	io::eprintfn("window=%dx%d", window.width, window.height);
	io::eprintfn("scale=%.4g", window.scale.factor());
	io::eprintfn("refresh_mhz=%d", window.refresh_rate());
	io::eprintfn("cpu_path=%s", kernels.name);
	io::eprintfn("frames_submitted=%d", metrics.frames_submitted);
	io::eprintfn("frame_callbacks=%d", metrics.frame_callbacks);
	io::eprintfn("resizes=%d", metrics.resizes);
	io::eprintfn("buffer_allocations=%d", metrics.buffer_allocations);
	io::eprintfn("buffer_bytes=%d", metrics.buffer_bytes);
	io::eprintfn("buffer_bytes_peak=%d", metrics.buffer_bytes_peak);
	report_times("render", metrics.render_time.summary());
	report_times("callback_interval", metrics.callback_interval.summary());
}

fn void report_times(String name, Summary summary) @private
{
	if (!summary.count) return;
	io::eprintfn("%s_us median=%.1f p95=%.1f max=%.1f mad=%.1f samples=%d", name,
		summary.median / 1000.0, summary.p95 / 1000.0, summary.max / 1000.0, summary.mad / 1000.0, summary.count);
}
