<*
 Native Wayland window: one xdg_toplevel presented through wl_shm.

 Everything runs on the calling thread. Window.run() sleeps in poll() until the compositor or the
 owner of the clipboard sends something or a held key has to repeat, handles it, and draws at most
 one frame per frame callback.
*>
module bt::platform::wayland;
import std::io, std::core::log, std::math, std::time, std::net::os, libc;
import bt::wl, bt::gfx, bt::platform, bt::input, bt::diag;

<* v4 introduced damage_buffer, v6 preferred_buffer_scale. *>
const uint COMPOSITOR_MIN_VERSION @private = 4;
const uint COMPOSITOR_MAX_VERSION @private = 6;
$assert COMPOSITOR_MAX_VERSION <= wl::WL_COMPOSITOR_VERSION;
<* v4 introduced configure_bounds, v5 wm_capabilities. *>
const uint WM_BASE_MAX_VERSION @private = 5;
$assert WM_BASE_MAX_VERSION <= wl::XDG_WM_BASE_VERSION;

<* Missing from the Linux values of libc::Errno in C3 0.8.7. *>
const CInt EPROTO @private = 71;

excuse
	CONNECTION_FAILED,
	MISSING_GLOBAL,
	UNSUPPORTED_VERSION,
	UNSUPPORTED_FORMAT,
	OBJECT_CREATION_FAILED,
	CONNECTION_LOST;

struct Window
{
	WindowHandler handler;
	Metrics metrics;
	<* Current logical size. *>
	int width;
	int height;
	Scale scale;
	<* Empty unless requested by the options. *>
	FrameLog frames;

	// Everything below belongs to the backend. Applications only use the methods of Window.
	WlDisplay* display;
	WlRegistry* registry;
	WlCompositor* compositor;
	WlShm* shm;
	XdgWmBase* wm_base;
	WlSurface* surface;
	XdgSurface* xdg_surface;
	XdgToplevel* toplevel;
	WlCallback* frame_callback;
	BufferPool buffers;
	Seat seat;
	Clipboard clipboard;
	PrimarySelection primary;
	TextInput text_input;
	<* Events of the display were read last time, and nothing else was done. *>
	bool served_display;
	bool wants_text_input;
	Output[MAX_OUTPUTS] outputs;

	ZxdgDecorationManagerV1* decoration_manager;
	ZxdgToplevelDecorationV1* decoration;
	<* Both are needed for scales that are not whole numbers. *>
	WpFractionalScaleManagerV1* scale_manager;
	WpViewporter* viewporter;
	WpFractionalScaleV1* fractional_scale;
	WpViewport* viewport;

	WpPresentation* presentation;
	<* Its timestamps are of the same clock as ours. *>
	bool presentation_usable;
	PendingFeedback[MAX_FEEDBACK] feedback;

	uint compositor_version;
	bool has_xrgb8888;

	<* The usable area of the screen, 0 if unknown. *>
	int bounds_width;
	int bounds_height;
	<* Size from the latest xdg_toplevel.configure, applied by xdg_surface.configure. *>
	int pending_width;
	int pending_height;
	bool pending_maximized;
	bool pending_fixed;
	bool pending_fullscreen;
	bool maximized;
	bool fullscreen;
	<* What was asked for last. The answer of the compositor takes a moment. *>
	bool wanted_fullscreen;
	<* The compositor has never demanded a size. *>
	bool free_size;
	<* Size of the frame that the compositor knows. *>
	int shown_width;
	int shown_height;
	<* See FrameInfo. *>
	bool fixed_edges;
	bool decorated;

	<* Descriptors of the application. *>
	Posix_pollfd[MAX_WATCHED] watched;
	int watched_count;
	<* 0 if no timer is set. *>
	Clock timer;

	bool configured;
	bool dirty;
	bool closing;

	<* Shortest time between frames, 0 for no limit, and when the next one may be drawn. *>
	NanoDuration frame_interval;
	Clock next_frame;

	Clock last_callback;
	<* A frame callback arrived in the current loop iteration. *>
	bool callback_fresh;
	<* The frame in flight was submitted in direct response to the previous callback. *>
	bool chained;
}

const int MAX_WATCHED = 96;

<*
 Connects to the compositor named by WAYLAND_DISPLAY and creates the window. It becomes
 visible once run() has processed the first configure event.

 The handler must outlive the window. Release the window with close().
*>
fn Window*? open(WindowOptions options, WindowHandler handler)
{
	Window* self = mem::new(Window, {
		.handler = handler,
		.scale = platform::whole_scale(1),
		.free_size = true,
		.frames.enabled = options.log_frames,
		.wants_text_input = options.input_method,
		.frame_interval = (NanoDuration)(options.frame_limit ? 1_000_000_000L / options.frame_limit : 0L),
	});
	defer catch self.close();
	handler.preferred_size(self.scale, false, &self.width, &self.height);

	self.display = wl::wl_display_connect(null);
	if (!self.display)
	{
		log::error("cannot connect to a Wayland compositor: %s", (ZString)libc::strerror(libc::errno()));
		return CONNECTION_FAILED~;
	}
	self.bind_globals()!;
	self.create_toplevel(options)!;
	return self;
}

fn void? Window.bind_globals(&self)
{
	self.registry = self.display.get_registry();
	if (!self.registry) return OBJECT_CREATION_FAILED~;
	self.registry.add_listener(&registry_listener, self);
	if (wl::wl_display_roundtrip(self.display) < 0) return self.connection_error()~;

	if (self.compositor_version && self.compositor_version < COMPOSITOR_MIN_VERSION)
	{
		log::error("wl_compositor v%d is too old, v%d is required", self.compositor_version, COMPOSITOR_MIN_VERSION);
		return UNSUPPORTED_VERSION~;
	}
	require_global(self.compositor, "wl_compositor")!;
	require_global(self.shm, "wl_shm")!;
	require_global(self.wm_base, "xdg_wm_base")!;
	if (!self.seat.handle) log::warn("no usable wl_seat, input is disabled");

	// The second round trip delivers the initial events of the globals bound by the first.
	if (wl::wl_display_roundtrip(self.display) < 0) return self.connection_error()~;
	if (!self.has_xrgb8888)
	{
		log::error("the compositor does not support XRGB8888 shared memory buffers");
		return UNSUPPORTED_FORMAT~;
	}
	self.buffers.shm = self.shm;
	self.buffers.metrics = &self.metrics;
}

fn void? require_global(void* global, String name) @private
{
	if (global) return;
	log::error("the compositor does not provide %s", name);
	return MISSING_GLOBAL~;
}

fn void? Window.create_toplevel(&self, WindowOptions options)
{
	self.surface = self.compositor.create_surface();
	if (!self.surface) return OBJECT_CREATION_FAILED~;
	self.surface.add_listener(&surface_listener, self);

	self.xdg_surface = self.wm_base.get_xdg_surface(self.surface);
	if (!self.xdg_surface) return OBJECT_CREATION_FAILED~;
	self.xdg_surface.add_listener(&xdg_surface_listener, self);

	self.toplevel = self.xdg_surface.get_toplevel();
	if (!self.toplevel) return OBJECT_CREATION_FAILED~;
	self.toplevel.add_listener(&toplevel_listener, self);
	self.toplevel.set_title(options.title);
	self.toplevel.set_app_id(options.app_id);
	if (self.scale_manager && self.viewporter)
	{
		self.viewport = self.viewporter.get_viewport(self.surface);
		self.fractional_scale = self.scale_manager.get_fractional_scale(self.surface);
		if (!self.viewport || !self.fractional_scale) return OBJECT_CREATION_FAILED~;
		self.fractional_scale.add_listener(&fractional_scale_listener, self);
	}
	if (self.decoration_manager && !options.undecorated)
	{
		self.decoration = self.decoration_manager.get_toplevel_decoration(self.toplevel);
		self.decoration.add_listener(&decoration_listener, self);
		self.decoration.set_mode(wl::ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
	}

	// xdg-shell requires a commit without a buffer; the compositor answers with the initial
	// configure, and only then may a buffer be attached.
	self.surface.commit();
}

<* Releases every resource, including those of a partially opened window, and frees it. *>
fn void Window.close(&self)
{
	if (self.frame_callback) self.frame_callback.destroy();
	foreach (&entry : self.feedback) if (entry.handle) wl::wl_proxy_destroy(entry.handle);
	if (self.fractional_scale) self.fractional_scale.destroy();
	if (self.viewport) self.viewport.destroy();
	if (self.decoration) self.decoration.destroy();
	if (self.toplevel) self.toplevel.destroy();
	if (self.xdg_surface) self.xdg_surface.destroy();
	if (self.surface) self.surface.destroy();
	self.buffers.free();
	self.clipboard.free();
	self.primary.free();
	self.text_input.free();
	self.seat.free();
	foreach (&output : self.outputs) output.free();
	if (self.presentation) self.presentation.destroy();
	if (self.scale_manager) self.scale_manager.destroy();
	if (self.viewporter) self.viewporter.destroy();
	if (self.decoration_manager) self.decoration_manager.destroy();
	if (self.wm_base) self.wm_base.destroy();
	if (self.shm) self.shm.destroy();
	if (self.compositor) self.compositor.destroy();
	if (self.registry) self.registry.destroy();
	if (self.display)
	{
		wl::wl_display_flush(self.display);
		wl::wl_display_disconnect(self.display);
	}
	self.frames.free();
	mem::free(self);
}

<* Schedules a call to WindowHandler.draw() as soon as the compositor is ready for a frame. *>
fn void Window.request_redraw(&self)
{
	self.dirty = true;
}

<* Makes run() return after the current batch of events. *>
fn void Window.request_close(&self)
{
	self.closing = true;
}

fn void Window.set_title(&self, String title) => @pool()
{
	self.toplevel.set_title(title.zstr_tcopy());
}

fn void Window.toggle_maximized(&self)
{
	if (self.maximized)
	{
		self.toplevel.unset_maximized();
	}
	else
	{
		self.toplevel.set_maximized();
	}
}

fn void Window.toggle_fullscreen(&self)
{
	self.wanted_fullscreen = !self.wanted_fullscreen;
	if (!self.wanted_fullscreen)
	{
		self.toplevel.unset_fullscreen();
	}
	else
	{
		self.toplevel.set_fullscreen(null);
	}
}

fn void Window.minimize(&self) => self.toplevel.set_minimized();

<* Shows the menu of the compositor at a position in the window, if there is one. *>
fn void Window.show_menu(&self, int x, int y)
{
	if (self.seat.press_serial) self.toplevel.show_window_menu(self.seat.handle, self.seat.press_serial, x, y);
}

<*
 Calls WindowHandler.descriptor_ready() whenever the descriptor is readable, and with `output`
 also when it is writable. Can be called again to change that.

 @require self.watched_count < MAX_WATCHED || self.find_watched(descriptor) >= 0
*>
fn void Window.watch(&self, CInt descriptor, bool output = false)
{
	int index = self.find_watched(descriptor);
	if (index < 0) index = self.watched_count++;
	self.watched[index] = { .fd = descriptor, .events = output ? os::POLLIN | os::POLLOUT : os::POLLIN };
}

fn void Window.unwatch(&self, CInt descriptor)
{
	int index = self.find_watched(descriptor);
	if (index >= 0) self.watched[index] = self.watched[--self.watched_count];
}

fn int Window.find_watched(&self, CInt descriptor)
{
	for (int i = 0; i < self.watched_count; i++)
	{
		if (self.watched[i].fd == descriptor) return i;
	}
	return -1;
}

<* Calls WindowHandler.timer_expired() once after this time, instead of an earlier timer. *>
fn void Window.set_timer(&self, long milliseconds)
{
	self.timer = clock::now() + (NanoDuration)(milliseconds * 1_000_000);
}

fn void Window.stop_timer(&self)
{
	self.timer = (Clock)0;
}

<* Lets the compositor move the window. Only has an effect while a pointer button is held. *>
fn void Window.begin_move(&self)
{
	if (self.seat.press_serial) self.toplevel.move(self.seat.handle, self.seat.press_serial);
}

<* Lets the compositor resize the window. Only has an effect while a pointer button is held. *>
fn void Window.begin_resize(&self, ResizeEdge edge)
{
	if (!self.seat.press_serial) return;
	uint native;
	switch (edge)
	{
		case TOP:          native = wl::XDG_TOPLEVEL_RESIZE_EDGE_TOP;
		case BOTTOM:       native = wl::XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM;
		case LEFT:         native = wl::XDG_TOPLEVEL_RESIZE_EDGE_LEFT;
		case RIGHT:        native = wl::XDG_TOPLEVEL_RESIZE_EDGE_RIGHT;
		case TOP_LEFT:     native = wl::XDG_TOPLEVEL_RESIZE_EDGE_TOP_LEFT;
		case TOP_RIGHT:    native = wl::XDG_TOPLEVEL_RESIZE_EDGE_TOP_RIGHT;
		case BOTTOM_LEFT:  native = wl::XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_LEFT;
		case BOTTOM_RIGHT: native = wl::XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_RIGHT;
	}
	self.toplevel.resize(self.seat.handle, self.seat.press_serial, native);
}

// ---- Event loop ----

<* Processes events until the window is closed by the user, the application or an error. *>
fn void? Window.run(&self)
{
	while (true)
	{
		if (wl::wl_display_dispatch_pending(self.display) < 0) return self.connection_error()~;
		self.repeat_key();
		if (self.timer != (Clock)0 && clock::now() >= self.timer)
		{
			self.stop_timer();
			self.handler.timer_expired();
		}
		if (self.closing) return;
		if (self.can_draw() && clock::now() >= self.next_frame) self.draw_frame()!;
		self.callback_fresh = false;
		self.wait_for_events()!;
	}
}

<*
 Flushes requests and blocks until there is something to do. Data from the compositor is moved to
 the event queue, pasted text to its buffer.
*>
fn void? Window.wait_for_events(&self)
{
	// Fails when events are already queued: they have to be dispatched before sleeping.
	if (wl::wl_display_prepare_read(self.display) != 0) return;

	Posix_pollfd[2 + MAX_TRANSFERS + MAX_WATCHED] descriptors;
	descriptors[0] = { .fd = wl::wl_display_get_fd(self.display), .events = os::POLLIN };
	// poll() ignores negative descriptors.
	descriptors[1] = { .fd = self.clipboard.receiving ? self.clipboard.pipe : -1, .events = os::POLLIN };
	foreach (i, &transfer : self.clipboard.transfers)
	{
		descriptors[2 + i] = { .fd = transfer.active ? transfer.pipe : -1, .events = os::POLLOUT };
	}
	Posix_pollfd[] watched = descriptors[2 + MAX_TRANSFERS : self.watched_count];
	watched[..] = self.watched[:self.watched_count];
	if (wl::wl_display_flush(self.display) < 0)
	{
		if (libc::errno() != Errno.EAGAIN)
		{
			wl::wl_display_cancel_read(self.display);
			return self.connection_error()~;
		}
		// The socket buffer is full: also wake up when the rest can be written.
		descriptors[0].events |= os::POLLOUT;
	}

	CInt ready = os::poll(&descriptors, (Posix_nfds_t)(2 + MAX_TRANSFERS + watched.len), self.timeout());
	if (ready < 0 && libc::errno() != Errno.EINTR)
	{
		log::error("poll failed: %s", (ZString)libc::strerror(libc::errno()));
		wl::wl_display_cancel_read(self.display);
		return CONNECTION_LOST~;
	}
	if (ready > 0 && descriptors[0].revents & ~os::POLLOUT)
	{
		if (wl::wl_display_read_events(self.display) < 0) return self.connection_error()~;
	}
	else
	{
		wl::wl_display_cancel_read(self.display);
	}
	if (ready <= 0) return;
	// Often the compositor wants a frame. Everything else can take a while, so it has to wait, but not twice.
	self.served_display = descriptors[0].revents & os::POLLIN && !self.served_display;
	if (self.served_display) return;
	if (descriptors[1].revents) self.receive_paste();
	for (int i = 0; i < MAX_TRANSFERS; i++)
	{
		if (descriptors[2 + i].revents) self.clipboard.transfers[i].continue_sending();
	}
	foreach (&entry : watched)
	{
		if (entry.revents) self.handler.descriptor_ready(entry.fd);
	}
}

<* Whether the compositor has sent something. For long work, which should be interrupted then. *>
fn bool Window.has_events(&self)
{
	Posix_pollfd[1] display = {{ .fd = wl::wl_display_get_fd(self.display), .events = os::POLLIN }};
	return os::poll(&display, 1, 0) > 0;
}

<* Milliseconds until something has to be done without an event, -1 if there is nothing. *>
fn CInt Window.timeout(&self)
{
	Clock now = clock::now();
	CInt timeout = self.seat.repeat.timeout(now);
	Clock[*] deadlines = { self.timer, self.can_draw() ? self.next_frame : (Clock)0 };
	foreach (deadline : deadlines)
	{
		if (deadline == (Clock)0) continue;
		// Rounded up, or the loop would spin during the last millisecond.
		long rest = math::max((long)(deadline - now) + 999_999, 0L) / 1_000_000;
		CInt milliseconds = (CInt)math::min(rest, 60_000L);
		timeout = timeout < 0 ? milliseconds : math::min(timeout, milliseconds);
	}
	return timeout;
}

<* There is something new, and the compositor is ready for it. *>
fn bool Window.can_draw(&self)
{
	return self.dirty && self.configured && !self.frame_callback && !self.buffers.exhausted;
}

fn void? Window.draw_frame(&self)
{
	ShmBuffer*? acquired = self.buffers.acquire(self.scale.pixels(self.width), self.scale.pixels(self.height));
	if (catch err = acquired)
	{
		// `dirty` stays set, and the release event wakes the loop.
		if (err == NO_FREE_BUFFER) return;
		return err~;
	}
	ShmBuffer* buffer = acquired;

	self.dirty = false;
	Clock start = clock::now();
	if (self.frame_interval)
	{
		// Counted from when it was due, so that the average is right. After a pause it starts anew.
		self.next_frame = self.next_frame + self.frame_interval;
		if (self.next_frame < start) self.next_frame = start + self.frame_interval;
	}
	FrameInfo info = {
		.width = self.width,
		.height = self.height,
		.scale = self.scale,
		.decorated = self.decorated,
		.fullscreen = self.fullscreen,
		.fixed_edges = self.fixed_edges,
		.contents = buffer.contents,
	};
	self.handler.draw(&buffer.view, &info);
	buffer.contents = info.contents;
	Clock end = clock::now();
	self.metrics.render_time.add((long)(end - start));

	self.frame_callback = self.surface.frame();
	if (!self.frame_callback) return OBJECT_CREATION_FAILED~;
	self.frame_callback.add_listener(&frame_listener, self);

	if (self.viewport)
	{
		self.viewport.set_destination(self.width, self.height);
	}
	else
	{
		self.surface.set_buffer_scale(self.scale.ceiling());
	}
	self.surface.attach(buffer.handle, 0, 0);
	if (!info.damage.count) info.damage.add({ 0, 0, buffer.view.width, buffer.view.height });
	foreach (&rect : info.damage.rects[:info.damage.count])
	{
		self.surface.damage_buffer(rect.x, rect.y, rect.width, rect.height);
	}
	if (self.frames.enabled)
	{
		self.frames.start({ .input = info.input, .drawing = (long)start, .drawn = (long)end, .chained = self.callback_fresh });
		self.request_feedback();
	}
	self.surface.commit();
	self.shown_width = self.width;
	self.shown_height = self.height;
	if (self.frames.enabled)
	{
		// Usually this happens when waiting. Errors are noticed there.
		wl::wl_display_flush(self.display);
		self.frames.committed((long)clock::now());
	}

	buffer.busy = true;
	self.chained = self.callback_fresh;
	self.metrics.frames_submitted++;
}

<* Logs why the connection failed. *>
fn fault Window.connection_error(&self)
{
	CInt error = wl::wl_display_get_error(self.display);
	if (error == EPROTO)
	{
		WlInterface* target;
		uint id;
		uint code = wl::wl_display_get_protocol_error(self.display, &target, &id);
		log::error("protocol error %d on %s#%d", code, target ? target.name : (ZString)"unknown", id);
	}
	else
	{
		log::error("lost the connection to the compositor: %s", (ZString)libc::strerror(error));
	}
	return CONNECTION_LOST;
}

// ---- Registry ----

WlRegistryListener registry_listener @private = { .global = &on_global, .global_remove = &on_global_remove };

fn void on_global(void* data, WlRegistry* registry, uint name, ZString iface, uint version) @private
{
	Window* self = data;
	switch (iface.str_view())
	{
		case "wl_compositor":
			self.compositor_version = version;
			if (self.compositor || version < COMPOSITOR_MIN_VERSION) return;
			self.compositor = registry.bind(name, &wl::wl_compositor_interface, math::min(version, COMPOSITOR_MAX_VERSION));
		case "wl_shm":
			if (self.shm) return;
			self.shm = registry.bind(name, &wl::wl_shm_interface, 1);
			self.shm.add_listener(&shm_listener, self);
		case "xdg_wm_base":
			if (self.wm_base) return;
			self.wm_base = registry.bind(name, &wl::xdg_wm_base_interface, math::min(version, WM_BASE_MAX_VERSION));
			self.wm_base.add_listener(&wm_base_listener, self);
		case "zxdg_decoration_manager_v1":
			if (self.decoration_manager) return;
			self.decoration_manager = registry.bind(name, &wl::zxdg_decoration_manager_v1_interface, 1);
		case "wl_seat":
			if (self.seat.handle || version < SEAT_MIN_VERSION) return;
			self.seat.global_name = name;
			self.seat.handle = registry.bind(name, &wl::wl_seat_interface, math::min(version, SEAT_MAX_VERSION));
			self.seat.handle.add_listener(&seat_listener, self);
			self.watch_clipboard();
			self.watch_primary();
			self.watch_text_input();
		case "zwp_text_input_manager_v3":
			if (self.text_input.manager || !self.wants_text_input) return;
			self.text_input.manager = registry.bind(name, &wl::zwp_text_input_manager_v3_interface, 1);
			self.watch_text_input();
		case "zwp_primary_selection_device_manager_v1":
			if (self.primary.manager) return;
			self.primary.manager = registry.bind(name, &wl::zwp_primary_selection_device_manager_v1_interface, 1);
			self.watch_primary();
		case "wp_fractional_scale_manager_v1":
			if (self.scale_manager) return;
			self.scale_manager = registry.bind(name, &wl::wp_fractional_scale_manager_v1_interface, 1);
		case "wp_viewporter":
			if (self.viewporter) return;
			self.viewporter = registry.bind(name, &wl::wp_viewporter_interface, 1);
		case "wp_presentation":
			if (self.presentation || !self.frames.enabled) return;
			self.presentation = registry.bind(name, &wl::wp_presentation_interface, 1);
			self.presentation.add_listener(&presentation_listener, self);
		case "wl_output":
			if (!self.add_output(registry, name, version)) return;
		case "wl_data_device_manager":
			if (self.clipboard.manager || version < DATA_DEVICE_VERSION) return;
			self.clipboard.manager = registry.bind(name, &wl::wl_data_device_manager_interface, DATA_DEVICE_VERSION);
			self.watch_clipboard();
		default:
			return;
	}
	log::debug("bound %s (compositor offers v%d)", iface, version);
}

fn void on_global_remove(void* data, WlRegistry* registry, uint name) @private
{
	Window* self = data;
	foreach (&output : self.outputs)
	{
		if (!output.handle || output.global_name != name) continue;
		output.free();
		self.follow_outputs();
	}
	if (!self.seat.handle || self.seat.global_name != name) return;
	self.clipboard.forget_seat();
	self.primary.forget_seat();
	self.text_input.forget_seat();
	self.seat.free();
}

WlShmListener shm_listener @private = { .format = &on_shm_format };

fn void on_shm_format(void* data, WlShm* shm, uint format) @private
{
	if (format == wl::WL_SHM_FORMAT_XRGB8888) ((Window*)data).has_xrgb8888 = true;
}

XdgWmBaseListener wm_base_listener @private = { .ping = &on_ping };

fn void on_ping(void* data, XdgWmBase* wm_base, uint serial) @private => wm_base.pong(serial);

// ---- Surface ----

WlSurfaceListener surface_listener @private = {
	.enter = &on_surface_enter,
	.leave = &on_surface_leave,
	.preferred_buffer_scale = &on_preferred_scale,
	.preferred_buffer_transform = &on_preferred_transform,
};

fn void on_preferred_transform(void* data, WlSurface* surface, uint transform) @private {}

<*
 Sent since wl_surface v6. With older compositors the outputs tell the scale, see follow_outputs().
*>
fn void on_preferred_scale(void* data, WlSurface* surface, int factor) @private
{
	Window* self = data;
	if (!self.fractional_scale) self.set_scale(platform::whole_scale(factor));
}

WpFractionalScaleV1Listener fractional_scale_listener @private = { .preferred_scale = &on_fractional_scale };

fn void on_fractional_scale(void* data, WpFractionalScaleV1* object, uint parts) @private
{
	if (parts <= MAX_SCALE * platform::SCALE_UNIT) ((Window*)data).set_scale({ (int)parts });
}

const int MAX_SCALE @private = 16;

fn void Window.set_scale(&self, Scale scale)
{
	if (scale.parts < 1 || scale == self.scale) return;
	log::debug("scale %.3f -> %.3f", self.scale.factor(), scale.factor());
	self.scale = scale;
	int width = self.width;
	int height = self.height;
	if (self.free_size) self.handler.preferred_size(scale, self.decorated, &width, &height);
	self.apply_size(width, height);
	self.dirty = true;
	self.update_cursor();
}

XdgSurfaceListener xdg_surface_listener @private = { .configure = &on_surface_configure };

fn void on_surface_configure(void* data, XdgSurface* xdg_surface, uint serial) @private
{
	Window* self = data;
	xdg_surface.ack_configure(serial);

	// Now it is known who draws the title bar.
	if (!self.configured)
	{
		self.handler.preferred_size(self.scale, self.decorated, &self.width, &self.height);
		if (self.bounds_width > 0) self.width = math::min(self.width, self.bounds_width);
		if (self.bounds_height > 0) self.height = math::min(self.height, self.bounds_height);
	}
	// Zero means that the client decides: keep the current size.
	int width = self.pending_width > 0 ? self.pending_width : self.width;
	int height = self.pending_height > 0 ? self.pending_height : self.height;
	// The scale is told after the first frame. If a new size was chosen for it, the compositor may still
	// repeat that of the frame it has. That is no demand.
	bool resized = self.width != self.shown_width || self.height != self.shown_height;
	bool repeated = self.free_size && resized && width == self.shown_width && height == self.shown_height
		&& !(self.pending_fixed || self.pending_maximized || self.pending_fullscreen);
	if (repeated)
	{
		width = self.width;
		height = self.height;
	}
	if (self.apply_size(width, height) && self.configured) self.metrics.resizes++;
	self.maximized = self.pending_maximized;
	self.fixed_edges = self.pending_fixed;
	self.fullscreen = self.pending_fullscreen;
	self.wanted_fullscreen = self.fullscreen;
	if (self.pending_width > 0 && !repeated) self.free_size = false;
	self.configured = true;
	// The acknowledged state only takes effect with the next commit, so draw even if the size
	// did not change.
	self.dirty = true;
}

<* Sets the logical size, limited to what a framebuffer can hold. Returns whether it changed. *>
fn bool Window.apply_size(&self, int width, int height)
{
	int limit = math::max(gfx::MAX_DIMENSION * platform::SCALE_UNIT / self.scale.parts, 1);
	width = math::clamp(width, 1, limit);
	height = math::clamp(height, 1, limit);
	if (width == self.width && height == self.height) return false;
	self.width = width;
	self.height = height;
	return true;
}

XdgToplevelListener toplevel_listener @private = {
	.configure = &on_toplevel_configure,
	.close = &on_toplevel_close,
	.configure_bounds = &on_configure_bounds,
	.wm_capabilities = &on_wm_capabilities,
};

fn void on_toplevel_configure(void* data, XdgToplevel* toplevel, int width, int height, WlArray* states) @private
{
	Window* self = data;
	self.pending_width = width;
	self.pending_height = height;
	self.pending_maximized = false;
	self.pending_fixed = false;
	self.pending_fullscreen = false;
	uint[] list = ((uint*)states.data)[:(sz)states.size / (sz)uint::size];
	foreach (state : list)
	{
		switch (state)
		{
			case wl::XDG_TOPLEVEL_STATE_MAXIMIZED:
				self.pending_maximized = true;
				self.pending_fixed = true;
			case wl::XDG_TOPLEVEL_STATE_FULLSCREEN:
				self.pending_fullscreen = true;
				self.pending_fixed = true;
			case wl::XDG_TOPLEVEL_STATE_TILED_LEFT..wl::XDG_TOPLEVEL_STATE_TILED_BOTTOM:
				self.pending_fixed = true;
		}
	}
}

fn void on_toplevel_close(void* data, XdgToplevel* toplevel) @private
{
	((Window*)data).handler.close_requested();
}

<* Announces the usable area before the first configure, so that the window does not open larger. *>
fn void on_configure_bounds(void* data, XdgToplevel* toplevel, int width, int height) @private
{
	Window* self = data;
	self.bounds_width = width;
	self.bounds_height = height;
}

fn void on_wm_capabilities(void* data, XdgToplevel* toplevel, WlArray* capabilities) @private {}

ZxdgToplevelDecorationV1Listener decoration_listener @private = { .configure = &on_decoration_configure };

<* Followed by xdg_surface.configure, which triggers the redraw. *>
fn void on_decoration_configure(void* data, ZxdgToplevelDecorationV1* decoration, uint mode) @private
{
	((Window*)data).decorated = mode == wl::ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE;
}

// ---- Frame pacing ----

WlCallbackListener frame_listener @private = { .done = &on_frame_done };

fn void on_frame_done(void* data, WlCallback* callback, uint time) @private
{
	Window* self = data;
	callback.destroy();
	self.frame_callback = null;

	Clock now = clock::now();
	if (self.chained) self.metrics.callback_interval.add((long)(now - self.last_callback));
	self.last_callback = now;
	self.callback_fresh = true;
	self.metrics.frame_callbacks++;
	self.frames.callback((long)now);
}
