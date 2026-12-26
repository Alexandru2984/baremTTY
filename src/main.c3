module bt;
import std::io;
import bt::gfx, bt::platform, bt::platform::wayland, bt::input;

const String VERSION = "0.1.0";

struct Pattern (WindowHandler)
{
	Window* window;
}

fn void Pattern.draw(&self, Framebuffer* target, FrameInfo info) @dynamic
{
	for (int y = 0; y < target.height; y++)
	{
		foreach (x, &pixel : target.row(y)) *pixel = 0xFF000000 | ((uint)x & 0xFF) << 16 | ((uint)y & 0xFF) << 8;
	}
}
fn void Pattern.key_event(&self, KeyEvent* event) @dynamic
{
	if (event.pressed && event.keysym == input::KEY_ESCAPE) self.window.request_close();
}
fn void Pattern.pointer_event(&self, PointerEvent* event) @dynamic {}
fn void Pattern.focus_changed(&self, bool focused) @dynamic {}

fn int main(String[] args)
{
	Pattern pattern;
	Window*? window = wayland::open({ .title = "baremTTY", .app_id = "baremtty", .width = 640, .height = 400 }, &pattern);
	if (catch err = window) return 1;
	defer window.close();
	pattern.window = window;
	if (catch window.run()) return 1;
	return 0;
}
