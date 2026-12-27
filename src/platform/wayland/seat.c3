<* Keyboard, pointer and cursor image of the first seat announced by the compositor. *>
module bt::platform::wayland;
import std::core::log, std::os::posix, std::os::env, std::time, libc;
import bt::wl, bt::input, bt::platform;

<* v5 is the first version with release requests for every object and pointer frames. *>
const uint SEAT_MIN_VERSION @private = 5;
<* v7 only tightens how the keymap must be mapped; v8 and later add events nobody consumes. *>
const uint SEAT_MAX_VERSION @private = 7;
$assert SEAT_MAX_VERSION <= wl::WL_SEAT_VERSION;

const int DEFAULT_CURSOR_SIZE @private = 24;
<* Keymaps are around 60 KiB; anything far beyond that is not a keymap. *>
const uint MAX_KEYMAP_SIZE @private = 16 << 20;

<* KEY_CNT of linux/input-event-codes.h. *>
const int KEY_CODES @private = 768;

struct Seat @private
{
	WlSeat* handle;
	uint global_name;
	WlKeyboard* keyboard;
	WlPointer* pointer;
	Keyboard keys;
	KeyRepeat repeat;
	<* Keys that are down and were used up by a compose sequence, by code. *>
	bool[KEY_CODES] composed_keys;

	double x;
	double y;
	uint enter_serial;
	<* Serial of the latest button press, 0 while no button is down. *>
	uint press_serial;
	<* Serial of the latest key or button press. *>
	uint input_serial;
	<* Collected until the frame event. *>
	int scroll_steps;
	double scroll_distance;

	WlCursorTheme* cursor_theme;
	WlSurface* cursor_surface;
	int cursor_scale;
	<* Name of the image in the theme, null for the arrow. *>
	ZString cursor_name;
}

WlSeatListener seat_listener @private = { .capabilities = &on_seat_capabilities, .name = &on_seat_name };

fn void on_seat_name(void* data, WlSeat* self, ZString name) @private {}

fn void on_seat_capabilities(void* data, WlSeat* self, uint capabilities) @private
{
	Window* window = data;
	Seat* seat = &window.seat;

	bool has_keyboard = capabilities & wl::WL_SEAT_CAPABILITY_KEYBOARD != 0;
	if (has_keyboard && !seat.keyboard)
	{
		seat.keyboard = self.get_keyboard();
		seat.keyboard.add_listener(&keyboard_listener, window);
	}
	if (!has_keyboard) seat.release_keyboard();

	bool has_pointer = capabilities & wl::WL_SEAT_CAPABILITY_POINTER != 0;
	if (has_pointer && !seat.pointer)
	{
		seat.pointer = self.get_pointer();
		seat.pointer.add_listener(&pointer_listener, window);
	}
	if (!has_pointer) seat.release_pointer();
	log::debug("seat: keyboard=%s pointer=%s", has_keyboard, has_pointer);
}

fn void Seat.release_keyboard(&self)
{
	if (self.keyboard) self.keyboard.release();
	self.keyboard = null;
	self.repeat.stop();
}

fn void Seat.release_pointer(&self)
{
	if (self.pointer) self.pointer.release();
	self.pointer = null;
	self.press_serial = 0;
}

fn void Seat.free(&self)
{
	self.release_keyboard();
	self.release_pointer();
	self.keys.free();
	if (self.cursor_surface) self.cursor_surface.destroy();
	if (self.cursor_theme) wl::wl_cursor_theme_destroy(self.cursor_theme);
	if (self.handle) self.handle.release();
	*self = {};
}

// ---- Keyboard ----

WlKeyboardListener keyboard_listener @private = {
	.keymap = &on_keymap,
	.enter = &on_keyboard_enter,
	.leave = &on_keyboard_leave,
	.key = &on_key,
	.modifiers = &on_modifiers,
	.repeat_info = &on_repeat_info,
};

fn void on_keymap(void* data, WlKeyboard* self, uint format, CInt fd, uint size) @private
{
	defer libc::close(fd);
	((Window*)data).seat.repeat.stop();
	if (format != wl::WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 || size == 0 || size > MAX_KEYMAP_SIZE)
	{
		log::warn("ignoring unsupported keymap (format %d, %d bytes)", format, size);
		return;
	}
	// Since wl_seat v7 the descriptor may only be mapped privately.
	void* memory = posix::mmap(null, size, posix::PROT_READ, posix::MAP_PRIVATE, fd, 0);
	if (memory == posix::MAP_FAILED)
	{
		log::warn("cannot map the keymap: %s", (ZString)libc::strerror(libc::errno()));
		return;
	}
	defer posix::munmap(memory, size);

	// `size` includes the terminator, but do not rely on it being there.
	String text = (String)((char*)memory)[:size];
	if (try end = text.index_of_char('\0')) text = text[:end];
	if (catch err = ((Window*)data).seat.keys.load_keymap(text)) log::warn("cannot load the keymap: %s", err);
}

fn void on_keyboard_enter(void* data, WlKeyboard* self, uint serial, WlSurface* surface, WlArray* keys) @private
{
	((Window*)data).handler.focus_changed(true);
}

fn void on_keyboard_leave(void* data, WlKeyboard* self, uint serial, WlSurface* surface) @private
{
	Window* window = data;
	window.seat.repeat.stop();
	window.seat.keys.forget_held_keys();
	window.seat.composed_keys = {};
	window.handler.focus_changed(false);
}

fn void on_key(void* data, WlKeyboard* self, uint serial, uint time, uint key, uint state) @private
{
	Window* window = data;
	Seat* seat = &window.seat;
	bool pressed = state == wl::WL_KEYBOARD_KEY_STATE_PRESSED;
	if (pressed) seat.input_serial = serial;
	bool ours = key < seat.composed_keys.len;
	if (!pressed)
	{
		seat.repeat.release(key);
		if (ours && seat.composed_keys[key])
		{
			// The program has not seen it being pressed.
			seat.composed_keys[key] = false;
			return;
		}
	}
	else if (seat.keys.repeats(key))
	{
		seat.repeat.press(key, clock::now());
	}
	KeyEvent event = seat.keys.translate(key, pressed);
	Composition composition = pressed ? seat.keys.compose(&event) : NOTHING;
	if (composition != NOTHING)
	{
		seat.repeat.stop();
		if (ours) seat.composed_keys[key] = true;
		if (composition == FINISHED) window.handler.text_entered(seat.keys.composer.text());
		return;
	}
	window.handler.key_event(&event);
}

fn Modifiers Window.held_modifiers(&self) => self.seat.keys.held_modifiers();

<* Wayland leaves key repeat to the client. Uses the modifiers held now, not at the first press. *>
fn void Window.repeat_key(&self)
{
	if (!self.seat.repeat.due(clock::now())) return;
	KeyEvent event = self.seat.keys.translate(self.seat.repeat.key, true);
	event.repeated = true;
	self.handler.key_event(&event);
}

fn void on_modifiers(void* data, WlKeyboard* self, uint serial, uint depressed, uint latched, uint locked, uint group) @private
{
	((Window*)data).seat.keys.update_modifiers(depressed, latched, locked, group);
}

fn void on_repeat_info(void* data, WlKeyboard* self, int rate, int delay) @private
{
	log::debug("key repeat: %d per second after %d ms", rate, delay);
	((Window*)data).seat.repeat.configure(rate, delay);
}

// ---- Pointer ----

WlPointerListener pointer_listener @private = {
	.enter = &on_pointer_enter,
	.leave = &on_pointer_leave,
	.motion = &on_pointer_motion,
	.button = &on_pointer_button,
	.axis = &on_pointer_axis,
	.frame = &on_pointer_frame,
	.axis_source = &on_pointer_axis_source,
	.axis_stop = &on_pointer_axis_stop,
	.axis_discrete = &on_pointer_axis_discrete,
};

fn void Window.send_pointer(&self, PointerAction action, uint button = 0)
{
	PointerEvent event = { .action = action, .x = self.seat.x, .y = self.seat.y, .button = button };
	self.handler.pointer_event(&event);
}

fn void on_pointer_enter(void* data, WlPointer* self, uint serial, WlSurface* surface, WlFixed x, WlFixed y) @private
{
	Window* window = data;
	window.seat.enter_serial = serial;
	window.seat.x = x.to_double();
	window.seat.y = y.to_double();
	window.update_cursor();
	window.send_pointer(ENTER);
}

fn void on_pointer_leave(void* data, WlPointer* self, uint serial, WlSurface* surface) @private
{
	Window* window = data;
	window.seat.press_serial = 0;
	window.seat.scroll_steps = 0;
	window.seat.scroll_distance = 0;
	window.send_pointer(LEAVE);
}

fn void on_pointer_motion(void* data, WlPointer* self, uint time, WlFixed x, WlFixed y) @private
{
	Window* window = data;
	window.seat.x = x.to_double();
	window.seat.y = y.to_double();
	window.send_pointer(MOTION);
}

fn void on_pointer_button(void* data, WlPointer* self, uint serial, uint time, uint button, uint state) @private
{
	Window* window = data;
	bool pressed = state == wl::WL_POINTER_BUTTON_STATE_PRESSED;
	window.seat.press_serial = pressed ? serial : 0;
	if (pressed) window.seat.input_serial = serial;
	window.send_pointer(pressed ? PointerAction.PRESS : PointerAction.RELEASE, button);
}

fn void on_pointer_axis(void* data, WlPointer* self, uint time, uint axis, WlFixed value) @private
{
	if (axis == wl::WL_POINTER_AXIS_VERTICAL_SCROLL) ((Window*)data).seat.scroll_distance += value.to_double();
}

fn void on_pointer_axis_discrete(void* data, WlPointer* self, uint axis, int discrete) @private
{
	if (axis == wl::WL_POINTER_AXIS_VERTICAL_SCROLL) ((Window*)data).seat.scroll_steps += discrete;
}

fn void on_pointer_frame(void* data, WlPointer* self) @private
{
	Window* window = data;
	Seat* seat = &window.seat;
	if (!seat.scroll_steps && seat.scroll_distance == 0) return;
	PointerEvent event = {
		.action = SCROLL,
		.x = seat.x,
		.y = seat.y,
		.scroll_steps = seat.scroll_steps,
		.scroll_distance = seat.scroll_distance,
	};
	seat.scroll_steps = 0;
	seat.scroll_distance = 0;
	window.handler.pointer_event(&event);
}

fn void on_pointer_axis_source(void* data, WlPointer* self, uint source) @private {}
fn void on_pointer_axis_stop(void* data, WlPointer* self, uint time, uint axis) @private {}

// ---- Cursor ----

<* Selects the image by its name in cursor themes, such as "text". *>
fn void Window.set_cursor(&self, ZString name)
{
	if (self.seat.cursor_name == name) return;
	self.seat.cursor_name = name;
	self.update_cursor();
}

<*
 The cursor image is undefined after wl_pointer.enter until the client sets one. Failing to
 find a theme only costs the cursor image, so it is not treated as an error.
*>
fn void Window.update_cursor(&self)
{
	Seat* seat = &self.seat;
	if (!seat.pointer || !seat.enter_serial) return;

	int factor = self.scale.ceiling();
	if (seat.cursor_theme && seat.cursor_scale != factor)
	{
		wl::wl_cursor_theme_destroy(seat.cursor_theme);
		seat.cursor_theme = null;
	}
	if (!seat.cursor_theme)
	{
		int size = env::tget_var("XCURSOR_SIZE").to_int() ?? DEFAULT_CURSOR_SIZE;
		if (size < 1 || size > 512) size = DEFAULT_CURSOR_SIZE;
		seat.cursor_theme = wl::wl_cursor_theme_load(libc::getenv("XCURSOR_THEME"), size * factor, self.shm);
		seat.cursor_scale = factor;
	}
	if (!seat.cursor_theme) return;

	WlCursor* cursor;
	if (seat.cursor_name) cursor = wl::wl_cursor_theme_get_cursor(seat.cursor_theme, seat.cursor_name);
	if (!cursor) cursor = wl::wl_cursor_theme_get_cursor(seat.cursor_theme, "default");
	if (!cursor) cursor = wl::wl_cursor_theme_get_cursor(seat.cursor_theme, "left_ptr");
	if (!cursor || !cursor.image_count) return;

	WlCursorImage* image = cursor.images[0];
	WlBuffer* buffer = wl::wl_cursor_image_get_buffer(image);
	if (!buffer) return;
	if (!seat.cursor_surface) seat.cursor_surface = self.compositor.create_surface();
	if (!seat.cursor_surface) return;

	// A theme without this size returns the nearest one; a buffer whose size is not a multiple
	// of its scale is a protocol error.
	uint wanted = (uint)factor;
	int scale = image.width % wanted || image.height % wanted ? 1 : factor;
	seat.cursor_surface.set_buffer_scale(scale);
	seat.cursor_surface.attach(buffer, 0, 0);
	seat.cursor_surface.damage_buffer(0, 0, int::max, int::max);
	seat.cursor_surface.commit();
	seat.pointer.set_cursor(seat.enter_serial, seat.cursor_surface,
	                        (int)image.hotspot_x / scale, (int)image.hotspot_y / scale);
}
