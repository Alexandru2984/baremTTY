<*
 The clipboard ("selection") of the seat, in both directions.

 The compositor announces the clipboard contents as an offer with a list of MIME types. The data
 itself comes from the application that owns it, through a pipe and at its own pace, so the pipe
 is read by the event loop and never waited for.

 Copied text is kept here until another application takes over the clipboard, and is written to
 everyone who asks for it in the same way. What is dragged into the window arrives like a paste.
*>
module bt::platform::wayland;
import std::core::log, libc;
import bt::wl;

<* v3 made drag and drop actions explicit; every current compositor has it. *>
const uint DATA_DEVICE_VERSION @private = 3;
$assert DATA_DEVICE_VERSION <= wl::WL_DATA_DEVICE_MANAGER_VERSION;

<* Accepted types, best first. *>
const ZString[*] TEXT_TYPES @private = { "text/plain;charset=utf-8", "UTF8_STRING", "text/plain" };
const int NO_TEXT @private = TEXT_TYPES.len;
<* Files and addresses, only taken from a drag. *>
const ZString URI_TYPE @private = "text/uri-list";

<* An owner that never stops writing must not use up all memory. *>
const sz MAX_PASTE_SIZE @private = 16 << 20;

const CInt O_CLOEXEC @private = 0x80000;
const CInt O_NONBLOCK @private = 0x800;
const CInt F_SETFL @private = 4;
extern fn CInt pipe2(CInt[2]* ends, CInt flags) @private;

struct Clipboard @private
{
	WlDataDeviceManager* manager;
	WlDataDevice* device;

	<* Announced, but not yet known whether it is the clipboard or a drag. *>
	WlDataOffer* announced;
	<* Best type of `announced`, an index into TEXT_TYPES or NO_TEXT. *>
	int announced_type;
	bool announced_uris;
	WlDataOffer* selection;
	int selection_type;
	<* Above the window, and the type that was accepted, null if there is none. *>
	WlDataOffer* dragged;
	ZString dragged_type;
	<* Both sides agree on what happens, without which it cannot be finished. *>
	bool drag_agreed;
	double drag_x;
	double drag_y;

	<* Transfer in progress. *>
	bool receiving;
	<* Where it comes from if it was dropped and not pasted. *>
	WlDataOffer* dropped;
	bool receiving_uris;
	CInt pipe;
	DString received;

	<* Text offered to others, valid while `source` is set. *>
	WlDataSource* source;
	DString copied;
	Transfer[MAX_TRANSFERS] transfers;
}

const int MAX_TRANSFERS @private = 4;

<* Copied text on its way to another application. *>
struct Transfer @private
{
	bool active;
	CInt pipe;
	DString text;
	sz sent;
}

<* Asks for the clipboard contents. WindowHandler.text_pasted() is called once they arrived. *>
fn void Window.request_paste(&self)
{
	Clipboard* clipboard = &self.clipboard;
	if (!clipboard.selection || clipboard.selection_type == NO_TEXT)
	{
		log::debug("the clipboard contains no text");
		return;
	}
	CInt writer = clipboard.start_transfer();
	if (writer < 0) return;
	clipboard.selection.receive(TEXT_TYPES[clipboard.selection_type], writer);
	// libwayland sends a duplicate. The pipe only ends once no writer is left.
	libc::close(writer);
}

<* Gets ready to receive text, instead of any that is still on its way. Returns the end to write to, or -1. *>
fn CInt Clipboard.start_transfer(&self)
{
	self.cancel_transfer();
	CInt[2] ends;
	if (pipe2(&ends, O_CLOEXEC) != 0)
	{
		log::warn("cannot paste: %s", (ZString)libc::strerror(libc::errno()));
		return -1;
	}
	self.pipe = ends[0];
	self.receiving = true;
	self.received.init(mem);
	return ends[1];
}

<* Called when the pipe is readable or closed. Reads once, so it never blocks. *>
fn void Window.receive_paste(&self)
{
	Clipboard* clipboard = &self.clipboard;
	char[16384] chunk;
	sz count = libc::read((Fd)clipboard.pipe, &chunk, chunk.len);
	if (count < 0)
	{
		if (libc::errno() == Errno.EINTR) return;
		log::warn("cannot read the clipboard: %s", (ZString)libc::strerror(libc::errno()));
		clipboard.cancel_transfer();
		return;
	}
	if (count > 0)
	{
		if (clipboard.received.len() + count > MAX_PASTE_SIZE)
		{
			log::warn("the clipboard holds more than %d MiB, nothing was pasted", MAX_PASTE_SIZE >> 20);
			clipboard.cancel_transfer();
			return;
		}
		clipboard.received.append_string((String)chunk[:count]);
		return;
	}
	// Finish the transfer first: the handler may request the next one.
	DString text = clipboard.received;
	defer text.free();
	clipboard.received = {};
	bool uris = clipboard.receiving_uris;
	bool dropped = clipboard.dropped != null;
	if (dropped) clipboard.dropped.finish();
	clipboard.cancel_transfer();
	if (dropped) self.handler.dropped_at(clipboard.drag_x, clipboard.drag_y);
	if (uris)
	{
		self.handler.uris_dropped(text.str_view());
	}
	else
	{
		self.handler.text_pasted(text.str_view());
	}
}

<* Puts text into the clipboard. Only possible after some input, the compositor insists on it. *>
fn void Window.copy_text(&self, String text)
{
	Clipboard* clipboard = &self.clipboard;
	if (!clipboard.device || !self.seat.input_serial || !text.len) return;
	clipboard.drop_source();
	clipboard.copied.init(mem);
	clipboard.copied.append_string(text);
	clipboard.source = clipboard.manager.create_data_source();
	clipboard.source.add_listener(&data_source_listener, clipboard);
	foreach (type : TEXT_TYPES) clipboard.source.offer(type);
	clipboard.device.set_selection(clipboard.source, self.seat.input_serial);
}

fn void Clipboard.drop_source(&self)
{
	if (!self.source) return;
	self.source.destroy();
	self.source = null;
	self.copied.free();
}

<* Writes as much as the pipe takes. Called again when there is room for more. *>
fn void Transfer.continue_sending(&self)
{
	while (self.sent < self.text.len())
	{
		String rest = self.text.str_view()[self.sent..];
		sz count = libc::write((Fd)self.pipe, rest.ptr, rest.len);
		if (count < 0)
		{
			CInt error = libc::errno();
			if (error == Errno.EINTR) continue;
			if (error == Errno.EAGAIN) return;
			break; // the receiver has lost interest
		}
		self.sent += count;
	}
	self.stop();
}

fn void Transfer.stop(&self)
{
	if (!self.active) return;
	libc::close(self.pipe);
	self.text.free();
	*self = {};
}

fn void Clipboard.cancel_transfer(&self)
{
	if (self.receiving) libc::close(self.pipe);
	self.receiving = false;
	self.receiving_uris = false;
	self.received.free();
	drop_offer(&self.dropped);
}

<* Needs both the manager and the seat, whose order of announcement is not defined. *>
fn void Window.watch_clipboard(&self)
{
	if (!self.clipboard.manager || !self.seat.handle || self.clipboard.device) return;
	self.clipboard.device = self.clipboard.manager.get_data_device(self.seat.handle);
	self.clipboard.device.add_listener(&data_device_listener, &self.clipboard);
}

<* Releases everything that depends on the seat. *>
fn void Clipboard.forget_seat(&self)
{
	self.cancel_transfer();
	self.drop_source();
	drop_offer(&self.announced);
	drop_offer(&self.selection);
	drop_offer(&self.dragged);
	if (self.device) self.device.release();
	self.device = null;
}

fn void Clipboard.free(&self)
{
	self.forget_seat();
	foreach (&transfer : self.transfers) transfer.stop();
	if (self.manager) self.manager.destroy();
	self.manager = null;
}

fn void drop_offer(WlDataOffer** offer) @private
{
	if (*offer) (*offer).destroy();
	*offer = null;
}

// ---- Events ----

WlDataSourceListener data_source_listener @private = {
	.target = &on_source_target,
	.send = &on_source_send,
	.cancelled = &on_source_cancelled,
	.dnd_drop_performed = &on_source_drop,
	.dnd_finished = &on_source_drop,
	.action = &on_source_action,
};

fn void on_source_send(void* data, WlDataSource* source, ZString mime_type, CInt pipe) @private
{
	Clipboard* clipboard = data;
	clipboard.send_text(clipboard.copied.str_view(), pipe);
}

<* Starts to write text to a pipe, which is closed at the end. *>
fn void Clipboard.send_text(&self, String text, CInt pipe)
{
	foreach (&transfer : self.transfers)
	{
		if (transfer.active) continue;
		libc::fcntl((Fd)pipe, F_SETFL, O_NONBLOCK);
		*transfer = { .active = true, .pipe = pipe };
		transfer.text.init(mem);
		transfer.text.append_string(text);
		transfer.continue_sending();
		return;
	}
	libc::close(pipe);
}

<* Somebody else owns the clipboard now. *>
fn void on_source_cancelled(void* data, WlDataSource* source) @private
{
	Clipboard* clipboard = data;
	if (source == clipboard.source) clipboard.drop_source();
}

fn void on_source_target(void* data, WlDataSource* source, ZString mime_type) @private {}
fn void on_source_drop(void* data, WlDataSource* source) @private {}
fn void on_source_action(void* data, WlDataSource* source, uint action) @private {}

WlDataDeviceListener data_device_listener @private = {
	.data_offer = &on_data_offer,
	.enter = &on_drag_enter,
	.leave = &on_drag_leave,
	.motion = &on_drag_motion,
	.drop = &on_drop,
	.selection = &on_selection,
};

WlDataOfferListener data_offer_listener @private = {
	.offer = &on_offer_type,
	.source_actions = &on_source_actions,
	.action = &on_offer_action,
};

fn void on_data_offer(void* data, WlDataDevice* self, WlDataOffer* offer) @private
{
	Clipboard* clipboard = data;
	drop_offer(&clipboard.announced);
	clipboard.announced = offer;
	clipboard.announced_type = NO_TEXT;
	clipboard.announced_uris = false;
	offer.add_listener(&data_offer_listener, clipboard);
}

fn void on_offer_type(void* data, WlDataOffer* offer, ZString mime_type) @private
{
	Clipboard* clipboard = data;
	if (offer != clipboard.announced) return;
	clipboard.announced_type = better_type(clipboard.announced_type, mime_type);
	if (mime_type.str_view() == URI_TYPE.str_view()) clipboard.announced_uris = true;
}

fn int better_type(int known, ZString offered) @private
{
	foreach (int i, type : TEXT_TYPES) if (i < known && type.str_view() == offered.str_view()) return i;
	return known;
}

fn void on_selection(void* data, WlDataDevice* self, WlDataOffer* offer) @private
{
	Clipboard* clipboard = data;
	drop_offer(&clipboard.selection);
	clipboard.selection = offer;
	clipboard.selection_type = clipboard.announced_type;
	if (offer == clipboard.announced) clipboard.announced = null;
}

fn void on_drag_enter(void* data, WlDataDevice* self, uint serial, WlSurface* surface, WlFixed x, WlFixed y, WlDataOffer* offer) @private
{
	Clipboard* clipboard = data;
	drop_offer(&clipboard.dragged);
	clipboard.dragged = offer;
	clipboard.dragged_type = null;
	clipboard.drag_agreed = false;
	clipboard.drag_x = x.to_double();
	clipboard.drag_y = y.to_double();
	// Null if the drag belongs to the same client, which never starts any.
	if (!offer || offer != clipboard.announced) return;
	clipboard.announced = null;
	if (clipboard.announced_uris)
	{
		clipboard.dragged_type = URI_TYPE;
	}
	else if (clipboard.announced_type != NO_TEXT)
	{
		clipboard.dragged_type = TEXT_TYPES[clipboard.announced_type];
	}
	offer.accept(serial, clipboard.dragged_type);
	uint copy = clipboard.dragged_type ? wl::WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY : wl::WL_DATA_DEVICE_MANAGER_DND_ACTION_NONE;
	offer.set_actions(copy, copy);
}

fn void on_drag_leave(void* data, WlDataDevice* self) @private
{
	drop_offer(&((Clipboard*)data).dragged);
}

<* The button was released above the window. The offer is needed until everything has arrived. *>
fn void on_drop(void* data, WlDataDevice* self) @private
{
	Clipboard* clipboard = data;
	WlDataOffer* offer = clipboard.dragged;
	defer drop_offer(&clipboard.dragged);
	if (!offer || !clipboard.dragged_type || !clipboard.drag_agreed) return;
	CInt writer = clipboard.start_transfer();
	if (writer < 0) return;
	offer.receive(clipboard.dragged_type, writer);
	libc::close(writer);
	clipboard.receiving_uris = clipboard.dragged_type == URI_TYPE;
	clipboard.dropped = offer;
	clipboard.dragged = null;
}

fn void on_offer_action(void* data, WlDataOffer* offer, uint action) @private
{
	Clipboard* clipboard = data;
	if (offer == clipboard.dragged) clipboard.drag_agreed = action != wl::WL_DATA_DEVICE_MANAGER_DND_ACTION_NONE;
}

fn void on_drag_motion(void* data, WlDataDevice* self, uint time, WlFixed x, WlFixed y) @private
{
	Clipboard* clipboard = data;
	clipboard.drag_x = x.to_double();
	clipboard.drag_y = y.to_double();
}

fn void on_source_actions(void* data, WlDataOffer* offer, uint actions) @private {}
