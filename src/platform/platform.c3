<*
 The contract between the application and a windowing backend. Nothing in here refers to a
 specific display server; a backend translates its native events into these types.
*>
module bt::platform;
import bt::gfx, bt::input;

struct FrameInfo
{
	<* Window size in logical coordinates, the unit of pointer events. *>
	int width;
	int height;
	<* Physical pixels per logical unit. The framebuffer is exactly this much larger. *>
	int scale;
}

<* Implemented by the application, called by the backend from inside its event loop. *>
interface WindowHandler
{
	<*
	 Draw a complete frame. The previous contents of `target` are unspecified, and it is only
	 valid during the call.
	*>
	fn void draw(Framebuffer* target, FrameInfo info);
	fn void key_event(KeyEvent* event);
	fn void pointer_event(PointerEvent* event);
	fn void focus_changed(bool focused);
	<* The answer to a paste request. `text` comes from another program and is only valid during the call. *>
	fn void text_pasted(String text);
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
}
