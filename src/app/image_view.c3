<*
 Drawing of images. Like text they are drawn row by row, so scrolling and output next to an image cost no more
 than they do without one. Rows of images that are not shown in their own size are kept once they are scaled.
*>
module bt::app;
import std::math @norecurse, std::collections::list;
import bt::gfx, bt::term, bt::image;

<* For the scaled rows, more than two screens with 3840x2160 pixels. *>
const sz MAX_STRIP_BYTES @private = 80 << 20;
const int MAX_STRIPS @private = 2048;

<* Some rows of pixels of a scaled image. *>
struct Strip @private
{
	ulong image;
	Area source;
	int width;
	int height;
	bool nearest;
	int first;
	int rows;
	<* The columns from the left edge on. *>
	int columns;
	uint[] pixels;
	ulong used;
}

struct StripCache
{
	List{Strip} strips;
	sz bytes;
	ulong clock;
	<* The number of images that were removed from the panes, when it was cleaned up. *>
	ulong removed;
	<* Other panes are shown since then. *>
	bool stale;
}

fn void StripCache.free(&self)
{
	foreach (&strip : self.strips) mem::free(strip.pixels.ptr);
	self.strips.free();
	*self = {};
}

fn void StripCache.remove(&self, sz index)
{
	Strip* strip = &self.strips[index];
	self.bytes -= strip.pixels.len * 4;
	mem::free(strip.pixels.ptr);
	self.strips.remove_unordered_at(index);
}

<* Drops the rows of images that do not exist any more or belong to a pane that is not shown. *>
fn void StripCache.clean(&self, Pane*[] shown)
{
	ulong removed;
	foreach (pane : shown) removed += pane.terminal.images.removed;
	if (!self.stale && self.removed == removed) return;
	self.stale = false;
	self.removed = removed;
	for (sz i = self.strips.len(); i-- > 0;)
	{
		bool used;
		foreach (pane : shown) used |= pane.terminal.images.has(self.strips[i].image);
		if (!used) self.remove(i);
	}
}

<* Returns the rows described by `wanted`, with at least as many columns. *>
fn Picture StripCache.get(&self, Image* image, Strip wanted)
{
	Strip* found;
	foreach (&strip : self.strips)
	{
		if (strip.image == wanted.image && strip.first == wanted.first && strip.rows == wanted.rows && strip.columns >= wanted.columns
			&& strip.width == wanted.width && strip.height == wanted.height && strip.nearest == wanted.nearest
			&& strip.source.x == wanted.source.x && strip.source.y == wanted.source.y
			&& strip.source.width == wanted.source.width && strip.source.height == wanted.source.height)
		{
			found = strip;
			break;
		}
	}
	if (!found)
	{
		sz size = (sz)wanted.columns * wanted.rows;
		while (self.strips.len() && (self.bytes + size * 4 > MAX_STRIP_BYTES || self.strips.len() >= MAX_STRIPS))
		{
			sz oldest;
			foreach (i, &strip : self.strips) if (strip.used < self.strips[oldest].used) oldest = i;
			self.remove(oldest);
		}
		wanted.pixels = mem::alloc_array(uint, size);
		gfx::scale_rows(wanted.pixels, wanted.columns, part_of(image, wanted.source), wanted.width, wanted.height, wanted.first, wanted.nearest);
		self.bytes += size * 4;
		self.strips.push(wanted);
		found = &self.strips[^1];
	}
	found.used = ++self.clock;
	return { found.pixels.ptr, found.columns, found.rows, found.columns };
}

fn Picture part_of(Image* image, Area area) @private
{
	Bitmap* bitmap = &image.bitmap;
	return { &bitmap.pixels[(sz)area.y * bitmap.width + area.x], area.width, area.height, bitmap.width };
}

<* An image in the size it is shown with, and where. *>
struct ShownImage @private
{
	Image* image;
	Area source;
	int width;
	int height;
	bool nearest;
	<* The upper left corner, seen from the row that is drawn. *>
	int x;
	int y;
}

<* Draws what is in the current row of an image, from the column of pixels `from` up to but excluding `to`. *>
fn void View.draw_shown_image(&self, Canvas* canvas, ShownImage* shown, int from, int to)
{
	int first = math::max(-shown.y, 0);
	int rows = math::min(shown.height, self.cell_height - shown.y) - first;
	from = math::max(from, -shown.x, 0);
	to = math::min(to, shown.width, canvas.target.width - shown.x);
	if (rows <= 0 || from >= to) return;
	Picture picture;
	if (shown.width == shown.source.width && shown.height == shown.source.height)
	{
		picture = part_of(shown.image, shown.source);
		picture.pixels += (sz)first * picture.stride;
	}
	else
	{
		picture = self.strips.get(shown.image, {
			.image = shown.image.serial,
			.source = shown.source,
			.width = shown.width,
			.height = shown.height,
			.nearest = shown.nearest,
			.first = first,
			.rows = rows,
			.columns = math::min(shown.width, math::max(to, canvas.target.width)),
		});
	}
	picture.pixels += from;
	picture.width = to - from;
	picture.height = rows;
	canvas.draw_picture(shown.x + from, shown.y + first, picture, shown.image.bitmap.opaque);
}

<* Draws the parts of images in a line whose z-index is in the given range. *>
fn void View.draw_images(&self, Canvas* canvas, Terminal* terminal, sz line, int lowest, int highest)
{
	bool alternate = terminal.in_alternate();
	foreach (&placement : terminal.images.placements)
	{
		if (placement.z < lowest) continue;
		if (placement.z > highest) return;
		if (placement.virtual || placement.image.alternate != alternate || line < placement.line) continue;
		Extent extent = terminal.extent_of(placement);
		sz row = line - placement.line;
		if (row >= extent.rows || row < placement.first_row || row >= placement.end_row) continue;
		ShownImage shown = {
			.image = placement.image,
			.source = placement.source,
			.width = extent.width,
			.height = extent.height,
			.nearest = placement.nearest,
			.x = placement.column * self.cell_width + extent.offset_x,
			.y = extent.offset_y - (int)row * self.cell_height,
		};
		self.draw_shown_image(canvas, &shown, 0, extent.width);
	}
}

<* Draws the images that text asks for. They keep their shape and are in the middle of the cells they get. *>
fn void View.draw_placeholders(&self, Canvas* canvas, Terminal* terminal, Cell[] cells)
{
	ImageCell left;
	Placement* placement;
	foreach (x, &cell : cells)
	{
		if (!terminal.is_placeholder(cell.codepoint))
		{
			left = {};
			continue;
		}
		ImageCell part = terminal.image_cell(*cell, left);
		if (!left.valid || part.image != left.image) placement = terminal.virtual_placement(part.image);
		left = part;
		if (!placement || part.row >= placement.rows || part.column >= placement.columns) continue;
		Area* source = &placement.source;
		int box_width = placement.columns * self.cell_width;
		int box_height = placement.rows * self.cell_height;
		int width = box_width;
		int height = math::max((int)((long)box_width * source.height / source.width), 1);
		if (height > box_height)
		{
			height = box_height;
			width = math::max((int)((long)box_height * source.width / source.height), 1);
		}
		int margin = (box_width - width) / 2;
		ShownImage shown = {
			.image = placement.image,
			.source = placement.source,
			.width = width,
			.height = height,
			.nearest = placement.nearest,
			.x = ((int)x - part.column) * self.cell_width + margin,
			.y = (box_height - height) / 2 - part.row * self.cell_height,
		};
		self.draw_shown_image(canvas, &shown, part.column * self.cell_width - margin, (part.column + 1) * self.cell_width - margin);
	}
}
