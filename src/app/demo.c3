<*
 The milestone 0.1 demonstration: owns the window, the fonts and the interactive state. The
 drawing itself is in scene.c3.
*>
module bt::app;
import std::core::log;
import bt::cpu, bt::gfx, bt::text, bt::input, bt::platform, bt::platform::wayland;

const int DEFAULT_WIDTH @private = 960;
const int DEFAULT_HEIGHT @private = 600;
const int BODY_SIZE @private = 15;
const int TITLE_SIZE @private = 26;
<* Distance from the window edge, in logical pixels, that starts an interactive resize. *>
const double RESIZE_MARGIN @private = 8;
const sz TYPED_CAPACITY @private = 64;

struct Demo (WindowHandler)
{
	Window* window;
	KernelSet kernels;
	Font body;
	Font title;

	<* Logical size of the latest frame, for hit testing. *>
	int width;
	int height;
	int accent;
	bool focused;
	bool pointer_inside;
	double pointer_x;
	double pointer_y;
	char[TYPED_CAPACITY] typed_buffer;
	sz typed_length;

	<* Frames left in the pacing test. *>
	int test_frames;
	int animation_step;
	fault failure;
}

fn void? run(Options options)
{
	uint features = cpu::detect();
	CpuPath path = options.force_cpu_path ? options.cpu_path : gfx::best_path(features);
	KernelSet? kernels = gfx::kernels_for(path, features);
	if (catch err = kernels)
	{
		log::error("this machine cannot run the %s kernels", path.label);
		return err~;
	}
	log::debug("cpu: avx=%s avx2=%s ymm_state=%s, using the %s kernels", features & cpu::FEATURE_AVX != 0,
		features & cpu::FEATURE_AVX2 != 0, features & cpu::FEATURE_YMM_STATE != 0, kernels.name);

	Demo demo = {
		.kernels = kernels,
		.test_frames = options.frame_test,
	};
	defer demo.free();
	demo.load_fonts(options.font_path)!;

	demo.window = wayland::open({
		.title = "baremTTY",
		.app_id = "baremtty",
		.width = DEFAULT_WIDTH,
		.height = DEFAULT_HEIGHT,
	}, &demo)!;
	// Also after a lost connection the numbers are worth seeing.
	defer if (options.diagnostics || options.frame_test) report(&demo);
	demo.window.run()!;
	if (demo.failure) return demo.failure~;
}

fn void? Demo.load_fonts(&self, String path) => @pool()
{
	FontFile file;
	if (path.len)
	{
		file.path = path.zstr_tcopy();
	}
	else
	{
		FontFile? found = text::find_monospace(tmem);
		if (catch err = found)
		{
			log::error("Fontconfig found no monospace font; name one with --font=PATH");
			return err~;
		}
		file = found;
	}
	log::debug("font: %s (face %d)", file.path, file.index);
	self.body.load(file, BODY_SIZE)!;
	self.title.load(file, TITLE_SIZE)!;
}

fn void Demo.free(&self)
{
	if (self.window) self.window.close();
	self.body.free();
	self.title.free();
}

fn String Demo.typed(&self) => (String)self.typed_buffer[:self.typed_length];

// ---- WindowHandler ----

fn void Demo.draw(&self, Framebuffer* target, FrameInfo info) @dynamic
{
	self.width = info.width;
	self.height = info.height;

	if (catch err = self.set_text_scale(info.scale))
	{
		log::error("cannot scale the font: %s", err);
		self.failure = err;
		self.window.request_close();
		return;
	}
	Canvas canvas = { target, self.kernels };
	draw_scene(self, &canvas, info);

	if (self.test_frames)
	{
		self.animation_step++;
		if (--self.test_frames)
		{
			self.window.request_redraw();
		}
		else
		{
			self.window.request_close();
		}
	}
}

fn void? Demo.set_text_scale(&self, int scale)
{
	self.body.set_pixel_size(BODY_SIZE * scale)!;
	self.title.set_pixel_size(TITLE_SIZE * scale)!;
}

fn void Demo.focus_changed(&self, bool focused) @dynamic
{
	self.focused = focused;
	self.window.request_redraw();
}

fn void Demo.key_event(&self, KeyEvent* event) @dynamic
{
	if (!event.pressed) return;
	switch (event.keysym)
	{
		case input::KEY_ESCAPE:
			self.window.request_close();
		case input::KEY_LEFT:
			self.accent = (self.accent + ACCENT_COUNT - 1) % ACCENT_COUNT;
		case input::KEY_RIGHT:
			self.accent = (self.accent + 1) % ACCENT_COUNT;
		case input::KEY_BACKSPACE:
			self.erase_typed();
		default:
			if (!self.append_typed(event.text())) return;
	}
	self.window.request_redraw();
}

<* Appends printable text while it fits. Returns whether anything changed. *>
fn bool Demo.append_typed(&self, String text)
{
	if (!text.len || text[0] < 0x20 || text[0] == 0x7F) return false;
	if (self.typed_length + text.len > TYPED_CAPACITY) return false;
	self.typed_buffer[self.typed_length : text.len] = text[..];
	self.typed_length += text.len;
	return true;
}

<* Removes the last code point, not just its last byte. *>
fn void Demo.erase_typed(&self)
{
	while (self.typed_length > 0)
	{
		char removed = self.typed_buffer[--self.typed_length];
		if (removed & 0xC0 != 0x80) return;
	}
}

fn void Demo.pointer_event(&self, PointerEvent* event) @dynamic
{
	self.pointer_x = event.x;
	self.pointer_y = event.y;
	self.pointer_inside = event.action != LEAVE;
	if (event.action == PRESS && event.button == input::BUTTON_LEFT) self.press();
	self.window.request_redraw();
}

fn void Demo.press(&self)
{
	ResizeEdge? edge = resize_edge_at(self.pointer_x, self.pointer_y, self.width, self.height);
	if (try edge)
	{
		self.window.begin_resize(edge);
		return;
	}
	if (self.pointer_y < HEADER_HEIGHT)
	{
		self.window.begin_move();
		return;
	}
	if (try index = swatch_at(self.pointer_x, self.pointer_y)) self.accent = index;
}

excuse NOTHING_HIT;

<*
 The window has no decorations of its own and some compositors, GNOME among them, do not add
 any, so the edges act as resize handles.
*>
fn ResizeEdge? resize_edge_at(double x, double y, int width, int height)
{
	bool left = x < RESIZE_MARGIN;
	bool right = x >= width - RESIZE_MARGIN;
	bool top = y < RESIZE_MARGIN;
	bool bottom = y >= height - RESIZE_MARGIN;
	if (top) return left ? ResizeEdge.TOP_LEFT : right ? ResizeEdge.TOP_RIGHT : ResizeEdge.TOP;
	if (bottom) return left ? ResizeEdge.BOTTOM_LEFT : right ? ResizeEdge.BOTTOM_RIGHT : ResizeEdge.BOTTOM;
	if (left) return LEFT;
	if (right) return RIGHT;
	return NOTHING_HIT~;
}
