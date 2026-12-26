<* The screens: their scale for compositors that do not tell the one of the window, and their refresh rate. *>
module bt::platform::wayland;
import std::core::log, std::math;
import bt::wl, bt::platform;

const int MAX_OUTPUTS @private = 16;
<* v2 announces the scale, v3 has a release request. *>
const uint OUTPUT_MIN_VERSION @private = 2;
const uint OUTPUT_MAX_VERSION @private = 3;
$assert OUTPUT_MAX_VERSION <= wl::WL_OUTPUT_VERSION;
<* From this version on, wl_surface itself tells the best scale. *>
const uint PREFERRED_SCALE_VERSION @private = 6;

struct Output @private
{
	WlOutput* handle;
	uint global_name;
	uint version;
	int scale;
	<* In mHz, 0 if unknown. *>
	int refresh;
	<* The window is on it, at least in part. *>
	bool entered;
	Window* window;
}

fn bool Window.add_output(&self, WlRegistry* registry, uint name, uint version)
{
	if (version < OUTPUT_MIN_VERSION) return false;
	foreach (&output : self.outputs)
	{
		if (output.handle) continue;
		uint bound = math::min(version, OUTPUT_MAX_VERSION);
		*output = { .global_name = name, .version = bound, .scale = 1, .window = self };
		output.handle = registry.bind(name, &wl::wl_output_interface, bound);
		output.handle.add_listener(&output_listener, output);
		return true;
	}
	return false;
}

fn void Output.free(&self)
{
	if (self.handle)
	{
		if (self.version >= 3)
		{
			self.handle.release();
		}
		else
		{
			wl::wl_proxy_destroy(self.handle);
		}
	}
	*self = {};
}

<* The refresh rate of the screen that shows the window, in mHz. The fastest one if there are several. *>
fn int Window.refresh_rate(&self)
{
	int rate;
	foreach (&output : self.outputs) if (output.entered) rate = math::max(rate, output.refresh);
	return rate;
}

<* Uses the largest scale of all screens the window is on, unless the compositor has a better answer. *>
fn void Window.follow_outputs(&self)
{
	if (self.fractional_scale || self.compositor_version >= PREFERRED_SCALE_VERSION) return;
	int factor;
	foreach (&output : self.outputs) if (output.entered) factor = math::max(factor, output.scale);
	if (factor) self.set_scale(platform::whole_scale(factor));
}

fn void Window.mark_output(&self, WlOutput* handle, bool entered)
{
	foreach (&output : self.outputs) if (output.handle && output.handle == handle) output.entered = entered;
	self.follow_outputs();
}

fn void on_surface_enter(void* data, WlSurface* surface, WlOutput* output) @private => ((Window*)data).mark_output(output, true);
fn void on_surface_leave(void* data, WlSurface* surface, WlOutput* output) @private => ((Window*)data).mark_output(output, false);

WlOutputListener output_listener @private = {
	.geometry = &on_output_geometry,
	.mode = &on_output_mode,
	.done = &on_output_done,
	.scale = &on_output_scale,
};

fn void on_output_mode(void* data, WlOutput* self, uint flags, int width, int height, int refresh) @private
{
	if (flags & wl::WL_OUTPUT_MODE_CURRENT) ((Output*)data).refresh = refresh;
}

fn void on_output_scale(void* data, WlOutput* self, int factor) @private
{
	if (factor > 0 && factor <= MAX_SCALE) ((Output*)data).scale = factor;
}

fn void on_output_done(void* data, WlOutput* self) @private => ((Output*)data).window.follow_outputs();
fn void on_output_geometry(void* data, WlOutput* self, int x, int y, int width, int height, int subpixel, ZString make, ZString model, int transform) @private {}
