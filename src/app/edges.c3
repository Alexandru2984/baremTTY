<* Resizing the window with the pointer. *>
module bt::app;
import bt::platform;

<* Distance from the window edge, in logical pixels, that starts an interactive resize. *>
const double RESIZE_MARGIN @private = 6;

excuse NOTHING_HIT;

<*
 The window has no decorations of its own and some compositors, GNOME among them, do not add
 any, so the edges act as resize handles.
*>
fn ResizeEdge? resize_edge_at(double x, double y, int width, int height)
{
	bool left = x < RESIZE_MARGIN;
	bool right = x >= width - RESIZE_MARGIN;
	bool top = y < RESIZE_MARGIN;
	bool bottom = y >= height - RESIZE_MARGIN;
	if (top) return left ? ResizeEdge.TOP_LEFT : right ? ResizeEdge.TOP_RIGHT : ResizeEdge.TOP;
	if (bottom) return left ? ResizeEdge.BOTTOM_LEFT : right ? ResizeEdge.BOTTOM_RIGHT : ResizeEdge.BOTTOM;
	if (left) return LEFT;
	if (right) return RIGHT;
	return NOTHING_HIT~;
}

<* Name of the image in cursor themes. *>
fn ZString resize_cursor(ResizeEdge edge)
{
	switch (edge)
	{
		case TOP:          return "n-resize";
		case BOTTOM:       return "s-resize";
		case LEFT:         return "w-resize";
		case RIGHT:        return "e-resize";
		case TOP_LEFT:     return "nw-resize";
		case TOP_RIGHT:    return "ne-resize";
		case BOTTOM_LEFT:  return "sw-resize";
		case BOTTOM_RIGHT: return "se-resize";
	}
}
