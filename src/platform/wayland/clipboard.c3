<*
 Receiving text from the clipboard ("selection") of the seat.

 The compositor announces the clipboard contents as an offer with a list of MIME types. The data
 itself comes from the application that owns it, through a pipe and at its own pace, so the pipe
 is read by the event loop and never waited for.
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

<* An owner that never stops writing must not use up all memory. *>
const sz MAX_PASTE_SIZE @private = 16 << 20;

const CInt O_CLOEXEC @private = 0x80000;
extern fn CInt pipe2(CInt[2]* ends, CInt flags) @private;

struct Clipboard @private
{
	WlDataDeviceManager* manager;
	WlDataDevice* device;

	<* Announced, but not yet known whether it is the clipboard or a drag. *>
	WlDataOffer* announced;
	<* Best type of `announced`, an index into TEXT_TYPES or NO_TEXT. *>
	int announced_type;
	WlDataOffer* selection;
	int selection_type;
	WlDataOffer* dragged;

	<* Transfer in progress. *>
	bool receiving;
	CInt pipe;
	DString received;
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
	clipboard.cancel_transfer();
	CInt[2] ends;
	if (pipe2(&ends, O_CLOEXEC) != 0)
	{
		log::warn("cannot paste: %s", (ZString)libc::strerror(libc::errno()));
		return;
	}
	clipboard.selection.receive(TEXT_TYPES[clipboard.selection_type], ends[1]);
	// libwayland sends a duplicate. The pipe only ends once no writer is left.
	libc::close(ends[1]);
	clipboard.pipe = ends[0];
	clipboard.receiving = true;
	clipboard.received.init(mem);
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
	clipboard.cancel_transfer();
	self.handler.text_pasted(text.str_view());
}

fn void Clipboard.cancel_transfer(&self)
{
	if (self.receiving) libc::close(self.pipe);
	self.receiving = false;
	self.received.free();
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
	drop_offer(&self.announced);
	drop_offer(&self.selection);
	drop_offer(&self.dragged);
	if (self.device) self.device.release();
	self.device = null;
}

fn void Clipboard.free(&self)
{
	self.forget_seat();
	if (self.manager) self.manager.destroy();
	self.manager = null;
}

fn void drop_offer(WlDataOffer** offer) @private
{
	if (*offer) (*offer).destroy();
	*offer = null;
}

// ---- Events ----

WlDataDeviceListener data_device_listener @private = {
	.data_offer = &on_data_offer,
	.enter = &on_drag_enter,
	.leave = &on_drag_leave,
	.motion = &on_drag_motion,
	.drop = &on_drag_leave,
	.selection = &on_selection,
};

WlDataOfferListener data_offer_listener @private = {
	.offer = &on_offer_type,
	.source_actions = &on_offer_actions,
	.action = &on_offer_actions,
};

fn void on_data_offer(void* data, WlDataDevice* self, WlDataOffer* offer) @private
{
	Clipboard* clipboard = data;
	drop_offer(&clipboard.announced);
	clipboard.announced = offer;
	clipboard.announced_type = NO_TEXT;
	offer.add_listener(&data_offer_listener, clipboard);
}

fn void on_offer_type(void* data, WlDataOffer* offer, ZString mime_type) @private
{
	Clipboard* clipboard = data;
	if (offer != clipboard.announced) return;
	foreach (int i, type : TEXT_TYPES)
	{
		if (i < clipboard.announced_type && type.str_view() == mime_type.str_view()) clipboard.announced_type = i;
	}
}

fn void on_selection(void* data, WlDataDevice* self, WlDataOffer* offer) @private
{
	Clipboard* clipboard = data;
	drop_offer(&clipboard.selection);
	clipboard.selection = offer;
	clipboard.selection_type = clipboard.announced_type;
	if (offer == clipboard.announced) clipboard.announced = null;
}

// Drag and drop is not supported. An offer that is never accepted is refused, but it still has
// to be destroyed.

fn void on_drag_enter(void* data, WlDataDevice* self, uint serial, WlSurface* surface, WlFixed x, WlFixed y, WlDataOffer* offer) @private
{
	Clipboard* clipboard = data;
	drop_offer(&clipboard.dragged);
	clipboard.dragged = offer;
	if (offer == clipboard.announced) clipboard.announced = null;
}

fn void on_drag_leave(void* data, WlDataDevice* self) @private
{
	drop_offer(&((Clipboard*)data).dragged);
}

fn void on_drag_motion(void* data, WlDataDevice* self, uint time, WlFixed x, WlFixed y) @private {}
fn void on_offer_actions(void* data, WlDataOffer* offer, uint actions) @private {}
