<*
 The part of libwayland-client and libwayland-cursor used by baremTTY. Protocol objects and
 requests live in the same module but are generated from XML, see tools/wayland_bindings.c3.
*>
module bt::wl;

<* 24.8 signed fixed point. *>
typedef WlFixed = inline int;

typedef WlEventQueue = void;

struct WlInterface
{
	ZString name;
	CInt version;
	CInt method_count;
	void* methods;
	CInt event_count;
	void* events;
}

struct WlArray
{
	usz size;
	usz alloc;
	void* data;
}

const uint WL_MARSHAL_FLAG_DESTROY = 1;

fn double WlFixed.to_double(self) => (double)(int)self / 256.0;

extern fn WlDisplay* wl_display_connect(ZString name);
extern fn void wl_display_disconnect(WlDisplay* display);
extern fn CInt wl_display_get_fd(WlDisplay* display);
extern fn CInt wl_display_roundtrip(WlDisplay* display);
extern fn CInt wl_display_dispatch_pending(WlDisplay* display);
extern fn CInt wl_display_prepare_read(WlDisplay* display);
extern fn CInt wl_display_read_events(WlDisplay* display);
extern fn void wl_display_cancel_read(WlDisplay* display);
extern fn CInt wl_display_flush(WlDisplay* display);
extern fn CInt wl_display_get_error(WlDisplay* display);
extern fn uint wl_display_get_protocol_error(WlDisplay* display, WlInterface** target, uint* id);

extern fn void* wl_proxy_marshal_flags(void* proxy, uint opcode, WlInterface* target, uint version, uint flags, ...);
extern fn CInt wl_proxy_add_listener(void* proxy, void* listener, void* data);
extern fn uint wl_proxy_get_version(void* proxy);
extern fn void wl_proxy_destroy(void* proxy);

typedef WlCursorTheme = void;

struct WlCursorImage
{
	uint width;
	uint height;
	uint hotspot_x;
	uint hotspot_y;
	uint delay;
}

struct WlCursor
{
	CUInt image_count;
	WlCursorImage** images;
	ZString name;
}

extern fn WlCursorTheme* wl_cursor_theme_load(ZString name, CInt size, WlShm* shm);
extern fn void wl_cursor_theme_destroy(WlCursorTheme* theme);
extern fn WlCursor* wl_cursor_theme_get_cursor(WlCursorTheme* theme, ZString name);
extern fn WlBuffer* wl_cursor_image_get_buffer(WlCursorImage* image);
