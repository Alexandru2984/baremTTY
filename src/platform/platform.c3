<*
 The contract between the application and a windowing backend. Nothing in here refers to a
 specific display server; a backend translates its native events into these types.
*>
module bt::platform;
import std::math @norecurse;
import bt::gfx, bt::input;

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

struct FrameInfo
{
	<* Window size in logical coordinates, the unit of pointer events. *>
	int width;
	int height;
	<* Physical pixels per logical unit. The framebuffer is exactly this much larger. *>
	int scale;
	<* The compositor draws a title bar and borders. *>
	bool decorated;
	<* The edges of the window cannot be dragged: it is maximized, tiled or covers the screen. *>
	bool fixed_edges;
	<*
	 What the handler left here when it last drew into this buffer, whose contents are unchanged
	 since then. 0 if they are unspecified.
	*>
	ulong contents;
	<* To be filled by the handler. If it stays empty, everything counts as changed. *>
	Damage damage;
}

<* Implemented by the application, called by the backend from inside its event loop. *>
interface WindowHandler
{
	<* Draws a frame. `target` is only valid during the call, see FrameInfo for what it contains. *>
	fn void draw(Framebuffer* target, FrameInfo* info);
	fn void key_event(KeyEvent* event);
	fn void pointer_event(PointerEvent* event);
	fn void focus_changed(bool focused);
	<* The answer to a paste request. `text` comes from another program and is only valid during the call. *>
	fn void text_pasted(String text);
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
	<* Used when the display server leaves the size to the client. *>
	int width;
	int height;
	<* Do not ask the compositor for a title bar and borders. *>
	bool undecorated;
}
