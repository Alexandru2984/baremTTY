<* The summary printed by --diagnostics and --frame-test. *>
module bt::app;
import std::io;
import bt::diag, bt::stats, bt::gfx;

<* Writes `key=value` lines to stderr, which tests/integration/wayland.sh relies on. *>
fn void report(Demo* demo) @private
{
	Metrics* metrics = &demo.window.metrics;
	io::eprintfn("window=%dx%d", demo.window.width, demo.window.height);
	io::eprintfn("scale=%d", demo.window.scale);
	io::eprintfn("cpu_path=%s", demo.kernels.name);
	io::eprintfn("frames_submitted=%d", metrics.frames_submitted);
	io::eprintfn("frame_callbacks=%d", metrics.frame_callbacks);
	io::eprintfn("resizes=%d", metrics.resizes);
	io::eprintfn("buffer_allocations=%d", metrics.buffer_allocations);
	io::eprintfn("buffer_bytes=%d", metrics.buffer_bytes);
	io::eprintfn("buffer_bytes_peak=%d", metrics.buffer_bytes_peak);
	report_times("render", metrics.render_time.summary());
	report_times("callback_interval", metrics.callback_interval.summary());
	io::eprintfn("text_bytes=%d", demo.area.text().len);
	io::eprintfn("text_rows=%d", demo.area.rows.len());
	io::eprintfn("text_rows_visible=%d", demo.area.visible);
	io::eprintfn("text_first_row=%d", demo.area.first_visible);
	io::eprintfn("text_cursor=%d", demo.area.cursor);
	report_text(demo.area.text());
	io::eprintfn("accent=%d", demo.accent);
}

<* Short text on a single line. Longer text was most likely pasted and is left out. *>
fn void report_text(String text) @private
{
	if (text.len > 256) return;
	io::eprint("text=");
	while (try position = text.index_of_char('\n'))
	{
		io::eprintf("%s\\n", text[:position]);
		text = text[position + 1..];
	}
	io::eprintn(text);
}

fn void report_times(String name, Summary summary) @private
{
	if (!summary.count) return;
	io::eprintfn("%s_us median=%.1f p95=%.1f max=%.1f mad=%.1f samples=%d", name,
		summary.median / 1000.0, summary.p95 / 1000.0, summary.max / 1000.0, summary.mad / 1000.0, summary.count);
}
