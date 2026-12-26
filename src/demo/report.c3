<* The demonstration's part of the summary printed by --diagnostics and --frame-test. *>
module bt::demo;
import std::io;
import bt::app;

<* Writes `key=value` lines to stderr, which tests/integration/wayland.sh relies on. *>
fn void report(Demo* demo) @private
{
	app::report_window(demo.window, demo.kernels);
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
