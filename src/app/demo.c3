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
const int ROWS_PER_WHEEL_STEP @private = 3;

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
	TextArea area;
	bool dragging_bar;
	<* Distance from the top of the scroll bar thumb to the point where it was grabbed. *>
	double bar_grip;
	<* Part of a row scrolled by a touch pad so far. *>
	double scroll_rest;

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
	self.area.free();
}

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
			self.area.erase();
		case input::KEY_UP:
			self.area.scroll_by(-1);
		case input::KEY_DOWN:
			self.area.scroll_by(1);
		case input::KEY_PAGE_UP:
			self.area.scroll_by(-self.area.visible);
		case input::KEY_PAGE_DOWN:
			self.area.scroll_by(self.area.visible);
		case input::KEY_HOME:
			self.area.scroll_to(0);
		case input::KEY_END:
			self.area.scroll_to(sz::max);
		default:
			if (is_paste(event))
			{
				self.window.request_paste();
				return;
			}
			// Shortcuts are not text, even if the keymap produces some for them.
			if (event.modifiers.ctrl || event.modifiers.alt || event.modifiers.logo) return;
			if (!self.area.append(event.text())) return;
	}
	self.window.request_redraw();
}

<* Ctrl+V, Ctrl+Shift+V as in other terminals, or Shift+Insert. *>
fn bool is_paste(KeyEvent* event)
{
	if (event.keysym == input::KEY_INSERT) return event.modifiers.shift;
	return event.modifiers.ctrl && !event.modifiers.alt && (event.keysym == 'v' || event.keysym == 'V');
}

fn void Demo.text_pasted(&self, String text) @dynamic
{
	if (self.area.append(text)) self.window.request_redraw();
}

fn void Demo.pointer_event(&self, PointerEvent* event) @dynamic
{
	self.pointer_x = event.x;
	self.pointer_y = event.y;
	self.pointer_inside = event.action != LEAVE;
	switch (event.action)
	{
		case PRESS:
			if (event.button == input::BUTTON_LEFT) self.press();
		case RELEASE:
			if (event.button == input::BUTTON_LEFT) self.dragging_bar = false;
		case LEAVE:
			self.dragging_bar = false;
		case MOTION:
			if (self.dragging_bar) self.drag_bar();
		case SCROLL:
			self.scroll(event);
		default:
			break;
	}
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
	Rect bar = scroll_bar(text_panel(self.width, self.height));
	if (over_scroll_bar(bar, self.pointer_x, self.pointer_y))
	{
		// Keep the grabbed point under the pointer. Outside of the thumb, center it there first.
		Thumb thumb = self.area.thumb(bar.height);
		double grabbed = self.pointer_y - bar.y - thumb.offset;
		self.bar_grip = grabbed >= 0 && grabbed < thumb.length ? grabbed : thumb.length / 2.0;
		self.dragging_bar = true;
		self.drag_bar();
		return;
	}
	if (try index = swatch_at(self.pointer_x, self.pointer_y)) self.accent = index;
}

fn void Demo.drag_bar(&self)
{
	Rect bar = scroll_bar(text_panel(self.width, self.height));
	self.area.drag_thumb(bar.height, self.pointer_y - bar.y - self.bar_grip);
}

fn void Demo.scroll(&self, PointerEvent* event)
{
	if (event.scroll_steps)
	{
		self.area.scroll_by((sz)event.scroll_steps * ROWS_PER_WHEEL_STEP);
		return;
	}
	// Collect small movements until they make up a row.
	self.scroll_rest += event.scroll_distance / BODY_SIZE;
	int rows = (int)self.scroll_rest;
	self.scroll_rest -= rows;
	self.area.scroll_by(rows);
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
