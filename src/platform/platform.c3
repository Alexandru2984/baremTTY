<*
 The contract between the application and a windowing backend. Nothing in here refers to a
 specific display server; a backend translates its native events into these types.
*>
module bt::platform;
import std::math @norecurse, std::time;
import bt::gfx, bt::input, bt::diag;

const int MAX_DAMAGE @private = 16;

<* The parts of a frame that differ from the previous one. *>
struct Damage
{
	Rect[MAX_DAMAGE] rects;
	int count;
}

<* Adds a rectangle in physical pixels. Those that find no room extend the last one. *>
fn void Damage.add(&self, Rect rect)
{
	if (self.count < MAX_DAMAGE)
	{
		self.rects[self.count++] = rect;
		return;
	}
	Rect* last = &self.rects[MAX_DAMAGE - 1];
	int right = math::max(last.x + last.width, rect.x + rect.width);
	int bottom = math::max(last.y + last.height, rect.y + rect.height);
	last.x = math::min(last.x, rect.x);
	last.y = math::min(last.y, rect.y);
	last.width = right - last.x;
	last.height = bottom - last.y;
}

<*
 Physical pixels per logical unit, in steps of 1/120 like in the fractional scale protocol. A value
 in logical units is always converted at once, so rounding errors do not add up.
*>
struct Scale
{
	int parts;
}

const int SCALE_UNIT = 120;

fn Scale whole_scale(int factor) => { factor * SCALE_UNIT };
fn double Scale.factor(self) => (double)self.parts / SCALE_UNIT;
<* The nearest number of pixels, half of one is rounded up. *>
fn int Scale.pixels(self, int logical) => (int)(((long)logical * self.parts + SCALE_UNIT / 2) / SCALE_UNIT);
<* The next whole factor, for images that only exist in whole sizes. *>
fn int Scale.ceiling(self) => (self.parts + SCALE_UNIT - 1) / SCALE_UNIT;
fn bool Scale.equals(self, Scale other) @operator(==) => self.parts == other.parts;

struct FrameInfo
{
	<* Window size in logical coordinates, the unit of pointer events. *>
	int width;
	int height;
	<* The framebuffer has scale.pixels(width) x scale.pixels(height) pixels. *>
	Scale scale;
	<* The compositor draws a title bar and borders. *>
	bool decorated;
	<* Nothing but the window is on the screen. *>
	bool fullscreen;
	<* The edges of the window cannot be dragged: it is maximized, tiled or covers the screen. *>
	bool fixed_edges;
	<*
	 What the handler left here when it last drew into this buffer, whose contents are unchanged
	 since then. 0 if they are unspecified.
	*>
	ulong contents;
	<* To be filled by the handler. If it stays empty, everything counts as changed. *>
	Damage damage;
	<* Of the input whose effect this frame shows, if there was one. Set by the handler. *>
	InputTimes input;
}

<* Implemented by the application, called by the backend from inside its event loop. *>
interface WindowHandler
{
	<* Draws a frame. `target` is only valid during the call, see FrameInfo for what it contains. *>
	fn void draw(Framebuffer* target, FrameInfo* info);
	<*
	 The logical size the window should have, as long as it may choose. Asked before the first
	 frame and when the scale changes.
	*>
	fn void preferred_size(Scale scale, bool decorated, int* width, int* height);
	fn void key_event(KeyEvent* event);
	<* Text that is not the work of a single key. Only valid during the call. *>
	fn void text_entered(String text);
	<*
	 An input method shows unfinished text, or an empty one when it is done. The caret is between
	 `begin` and `end`, in bytes, or hidden if they are -1. Between different ones the text is marked.
	*>
	fn void preedit_changed(String text, int begin, int end);
	fn void pointer_event(PointerEvent* event);
	fn void focus_changed(bool focused);
	<* The user wants to close the window, which is done with Window.request_close(). *>
	fn void close_requested();
	<* The answer to a paste request. `text` comes from another program and is only valid during the call. *>
	fn void text_pasted(String text);
	<* Something was dropped at a position in logical coordinates, and will follow as text or addresses. *>
	fn void dropped_at(double x, double y);
	<* Files or addresses were dragged into the window. `list` is a `text/uri-list` and only valid during the call. *>
	fn void uris_dropped(String list);
	<* A descriptor passed to watch() is ready, or its other end was closed. *>
	fn void descriptor_ready(CInt descriptor);
	<* The time set with set_timer() has passed. *>
	fn void timer_expired();
}

enum ResizeEdge
{
	TOP,
	BOTTOM,
	LEFT,
	RIGHT,
	TOP_LEFT,
	TOP_RIGHT,
	BOTTOM_LEFT,
	BOTTOM_RIGHT,
}

struct WindowOptions
{
	ZString title;
	ZString app_id;
	<* Do not ask the compositor for a title bar and borders. *>
	bool undecorated;
	<* Accept text from input methods. *>
	bool input_method;
	<* Frames per second, 0 for as many as the display shows. *>
	int frame_limit;
	<* Keep the times of all frames, see Window.frames. *>
	bool log_frames;
}
