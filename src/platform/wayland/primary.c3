<*
 The primary selection: text that is selected with the mouse and pasted with the middle button.

 It works like the clipboard with protocol objects of its own. Transfers in both directions share
 those of the clipboard.
*>
module bt::platform::wayland;
import std::core::log, libc;
import bt::wl;

struct PrimarySelection @private
{
	ZwpPrimarySelectionDeviceManagerV1* manager;
	ZwpPrimarySelectionDeviceV1* device;
	<* Announced, but not yet the selection. *>
	ZwpPrimarySelectionOfferV1* announced;
	<* An index into TEXT_TYPES or NO_TEXT. *>
	int announced_type;
	ZwpPrimarySelectionOfferV1* selection;
	int selection_type;

	<* Text offered to others, valid while `source` is set. *>
	ZwpPrimarySelectionSourceV1* source;
	DString selected;
}

<* Like request_paste(), but for the text selected last. *>
fn void Window.request_primary_paste(&self)
{
	PrimarySelection* primary = &self.primary;
	if (!primary.selection || primary.selection_type == NO_TEXT) return;
	CInt writer = self.clipboard.start_transfer();
	if (writer < 0) return;
	primary.selection.receive(TEXT_TYPES[primary.selection_type], writer);
	libc::close(writer);
}

<* Offers text as the primary selection. Only possible after some input. *>
fn void Window.offer_primary(&self, String text)
{
	PrimarySelection* primary = &self.primary;
	if (!primary.device || !self.seat.input_serial || !text.len) return;
	primary.drop_source();
	primary.selected.init(mem);
	primary.selected.append_string(text);
	primary.source = primary.manager.create_source();
	primary.source.add_listener(&primary_source_listener, self);
	foreach (type : TEXT_TYPES) primary.source.offer(type);
	primary.device.set_selection(primary.source, self.seat.input_serial);
}

fn void PrimarySelection.drop_source(&self)
{
	if (!self.source) return;
	self.source.destroy();
	self.source = null;
	self.selected.free();
}

fn void Window.watch_primary(&self)
{
	if (!self.primary.manager || !self.seat.handle || self.primary.device) return;
	self.primary.device = self.primary.manager.get_device(self.seat.handle);
	self.primary.device.add_listener(&primary_device_listener, &self.primary);
}

fn void PrimarySelection.forget_seat(&self)
{
	self.drop_source();
	drop_primary_offer(&self.announced);
	drop_primary_offer(&self.selection);
	if (self.device) self.device.destroy();
	self.device = null;
}

fn void PrimarySelection.free(&self)
{
	self.forget_seat();
	if (self.manager) self.manager.destroy();
	self.manager = null;
}

fn void drop_primary_offer(ZwpPrimarySelectionOfferV1** offer) @private
{
	if (*offer) (*offer).destroy();
	*offer = null;
}

// ---- Events ----

ZwpPrimarySelectionSourceV1Listener primary_source_listener @private = {
	.send = &on_primary_send,
	.cancelled = &on_primary_cancelled,
};

fn void on_primary_send(void* data, ZwpPrimarySelectionSourceV1* source, ZString mime_type, CInt pipe) @private
{
	Window* self = data;
	self.clipboard.send_text(source == self.primary.source ? self.primary.selected.str_view() : "", pipe);
}

fn void on_primary_cancelled(void* data, ZwpPrimarySelectionSourceV1* source) @private
{
	Window* self = data;
	if (source == self.primary.source) self.primary.drop_source();
}

ZwpPrimarySelectionDeviceV1Listener primary_device_listener @private = {
	.data_offer = &on_primary_offer,
	.selection = &on_primary_selection,
};

ZwpPrimarySelectionOfferV1Listener primary_offer_listener @private = { .offer = &on_primary_type };

fn void on_primary_offer(void* data, ZwpPrimarySelectionDeviceV1* self, ZwpPrimarySelectionOfferV1* offer) @private
{
	PrimarySelection* primary = data;
	drop_primary_offer(&primary.announced);
	primary.announced = offer;
	primary.announced_type = NO_TEXT;
	offer.add_listener(&primary_offer_listener, primary);
}

fn void on_primary_type(void* data, ZwpPrimarySelectionOfferV1* offer, ZString mime_type) @private
{
	PrimarySelection* primary = data;
	if (offer == primary.announced) primary.announced_type = better_type(primary.announced_type, mime_type);
}

fn void on_primary_selection(void* data, ZwpPrimarySelectionDeviceV1* self, ZwpPrimarySelectionOfferV1* offer) @private
{
	PrimarySelection* primary = data;
	drop_primary_offer(&primary.selection);
	primary.selection = offer;
	primary.selection_type = primary.announced_type;
	if (offer == primary.announced) primary.announced = null;
}
