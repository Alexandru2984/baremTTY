<*
 The pictures of a terminal and where they are shown. A placement belongs to a line, by the number that
 this line keeps while the screen scrolls, so most output does not have to care about pictures. Only
 what moves lines in another way has to tell.

 Both screens have pictures of their own, as in kitty, so that a full-screen program cannot
 remove those that a shell has left behind.
*>
module bt::term;
import std::math, std::collections::list;
import bt::image;

<* For the pixels of all images of a terminal. The oldest ones make room for new ones. *>
const sz MAX_IMAGE_BYTES = 256 << 20;
const int MAX_IMAGES @private = 4096;
const int MAX_PLACEMENTS @private = 4096;
<* In cells, for each side of a placement. More than a picture with the largest size needs. *>
const int MAX_SPAN @private = 2000;
<* In pixels, if nobody knows better. *>
const int FALLBACK_CELL_WIDTH @private = 10;
const int FALLBACK_CELL_HEIGHT @private = 20;
<* Images with a z-index below this one are also behind the backgrounds of cells. *>
const int BEHIND_BACKGROUNDS = int::min / 2;

struct Image
{
	<* Different for all images of all terminals. *>
	ulong serial;
	<* By which programs refer to it, 0 if they cannot. *>
	uint id;
	uint number;
	Bitmap bitmap;
	bool alternate;
	int placements;
	<* Tells which one was not used for the longest time. *>
	ulong used;
}

<* A rectangle in pixels of a picture. *>
struct Area
{
	int x;
	int y;
	int width;
	int height;
}

struct Placement
{
	Image* image;
	<* 0 if there is none. *>
	uint id;
	<* Not shown itself. Cells with the placeholder character show parts of it. *>
	bool virtual;
	<* The cell with the upper left corner. *>
	sz line;
	int column;
	Area source;
	<* Within the first cell, in pixels. *>
	int offset_x;
	int offset_y;
	<* The size the program wants, 0 for what fits. *>
	int columns;
	int rows;
	<* Of a cell when it was created. *>
	int cell_width;
	int cell_height;
	int z;
	<* Without smoothing. *>
	bool nearest;
	<* The scrolling region has cut off the rows of cells before `first_row` and those from `end_row` on. *>
	int first_row;
	int end_row;
}

<* The size of a placement in pixels and cells. *>
struct Extent
{
	int offset_x;
	int offset_y;
	int width;
	int height;
	int columns;
	int rows;
}

struct ImageStore
{
	List{Image*} images;
	<* From the one at the back to the one in front. *>
	List{Placement} placements;
	sz bytes;
	sz max_bytes;
	ulong clock;
	int virtual_count;
	<* How many images were removed so far. *>
	ulong removed;
	<* The earliest line at which a placement in the primary screen ends. *>
	sz first_end;
	ImageLoad load;
}

ulong next_serial @private = 1;

fn void ImageStore.init(&self)
{
	*self = { .max_bytes = MAX_IMAGE_BYTES, .first_end = sz::max };
	self.images.init(mem);
	self.placements.init(mem);
}

fn void ImageStore.free_all(&self)
{
	self.load.free();
	foreach (image : self.images) free_image(image);
	self.images.free();
	self.placements.free();
}

fn void free_image(Image* image) @private
{
	image.bitmap.free();
	mem::free(image);
}

<* Whether an image with this Image.serial still exists. *>
fn bool ImageStore.has(&self, ulong serial)
{
	foreach (image : self.images) if (image.serial == serial) return true;
	return false;
}

// ---- Geometry ----

fn int Terminal.image_cell_width(&self) => self.cell_width ?: FALLBACK_CELL_WIDTH;
fn int Terminal.image_cell_height(&self) => self.cell_height ?: FALLBACK_CELL_HEIGHT;

fn int cells(long pixels, int size) @private => (int)math::min((pixels + size - 1) / size, (long)int::max / 2);

fn int proportional(long side, int numerator, int denominator) @private
{
	return (int)math::clamp((side * numerator + denominator / 2) / denominator, 1L, 1L << 28);
}

<*
 How large a placement is with the current size of cells. If the program has only given the number of columns
 or rows, the other one follows from the shape of the picture. Without any, the picture has its own size,
 and shrinks or grows with the cells later.
*>
fn Extent Terminal.extent_of(&self, Placement* placement)
{
	int cell_width = self.image_cell_width();
	int cell_height = self.image_cell_height();
	Area* source = &placement.source;
	Extent extent = {
		.offset_x = (int)((long)placement.offset_x * cell_width / placement.cell_width),
		.offset_y = (int)((long)placement.offset_y * cell_height / placement.cell_height),
	};
	int wanted_width = math::max(placement.columns * cell_width - extent.offset_x, 1);
	int wanted_height = math::max(placement.rows * cell_height - extent.offset_y, 1);
	switch
	{
		case placement.columns && placement.rows:
			extent.width = wanted_width;
			extent.height = wanted_height;
		case placement.columns != 0:
			extent.width = wanted_width;
			extent.height = proportional(wanted_width, source.height, source.width);
		case placement.rows != 0:
			extent.height = wanted_height;
			extent.width = proportional(wanted_height, source.width, source.height);
		case cell_width == placement.cell_width && cell_height == placement.cell_height:
			extent.width = source.width;
			extent.height = source.height;
		case (long)cell_width * placement.cell_height < (long)cell_height * placement.cell_width:
			extent.width = math::max((int)((long)source.width * cell_width / placement.cell_width), 1);
			extent.height = math::max((int)((long)source.height * cell_width / placement.cell_width), 1);
		default:
			extent.width = math::max((int)((long)source.width * cell_height / placement.cell_height), 1);
			extent.height = math::max((int)((long)source.height * cell_height / placement.cell_height), 1);
	}
	extent.columns = placement.columns ?: cells((long)extent.offset_x + extent.width, cell_width);
	extent.rows = placement.rows ?: cells((long)extent.offset_y + extent.height, cell_height);
	return extent;
}

<* The lines a placement covers, both included. The first one is the larger one if nothing is left of it. *>
fn void Terminal.lines_of(&self, Placement* placement, sz* first, sz* last)
{
	*first = placement.line + placement.first_row;
	*last = placement.line + math::min(self.extent_of(placement).rows, placement.end_row) - 1;
}

<* The size of cells has changed, and with it the lines that images cover. *>
fn void Terminal.set_cell_size(&self, int width, int height)
{
	if (width == self.cell_width && height == self.cell_height) return;
	self.cell_width = width;
	self.cell_height = height;
	if (self.images.placements.len()) self.forget_images();
	self.touch_all();
}

fn void Terminal.find_first_end(&self)
{
	ImageStore* store = &self.images;
	store.first_end = sz::max;
	foreach (&placement : store.placements)
	{
		if (placement.virtual || placement.image.alternate) continue;
		sz first;
		sz last;
		self.lines_of(placement, &first, &last);
		store.first_end = math::min(store.first_end, last);
	}
}

<* The rows of a placement have to be drawn again. *>
fn void Terminal.touch_placement(&self, Placement* placement)
{
	if (placement.image.alternate != self.in_alternate()) return;
	if (placement.virtual || self.view)
	{
		self.touch_all();
		return;
	}
	sz first;
	sz last;
	self.lines_of(placement, &first, &last);
	sz bottom = math::min(last - self.grid.pushed, (sz)self.rows - 1);
	for (sz y = math::max(first - self.grid.pushed, (sz)0); y <= bottom; y++) self.refresh_row((int)y);
}

// ---- Adding and removing ----

<* The image a program means. Several ones can have the same number, then it is the newest one. *>
fn Image* Terminal.find_image(&self, uint id, uint number = 0)
{
	bool alternate = self.in_alternate();
	Image* found;
	foreach (image : self.images.images)
	{
		if (image.alternate != alternate) continue;
		if (id ? image.id == id : number && image.number == number) found = image;
	}
	return found;
}

<*
 Takes over the pixels of a new image. Older ones make room for it if necessary, first those that are not
 shown anywhere.
 @require bitmap.bytes() <= self.images.max_bytes
*>
fn Image* Terminal.add_image(&self, uint id, uint number, Bitmap bitmap)
{
	ImageStore* store = &self.images;
	while (store.images.len() && (store.bytes + bitmap.bytes() > store.max_bytes || store.images.len() >= MAX_IMAGES))
	{
		Image* oldest = store.images[0];
		foreach (image : store.images)
		{
			bool hidden = !image.placements;
			if (hidden == !oldest.placements ? image.used < oldest.used : hidden) oldest = image;
		}
		self.remove_image(oldest);
	}
	Image* image = mem::new(Image, { next_serial++, id, number, bitmap, self.in_alternate(), 0, ++store.clock });
	store.images.push(image);
	store.bytes += bitmap.bytes();
	return image;
}

<* A number that no image has, for programs that let the terminal choose. *>
fn uint Terminal.unused_image_id(&self)
{
	uint id = 1;
	while (self.find_image(id)) id++;
	return id;
}

fn void Terminal.remove_image(&self, Image* image)
{
	ImageStore* store = &self.images;
	for (sz i = store.placements.len(); i-- > 0;)
	{
		if (store.placements[i].image == image) self.remove_placement(i);
	}
	foreach (i, other : store.images)
	{
		if (other != image) continue;
		store.images.remove_at(i);
		break;
	}
	store.bytes -= image.bitmap.bytes();
	store.removed++;
	free_image(image);
}

<* Leaves the image alone, also if this was its last placement. *>
fn void Terminal.remove_placement(&self, sz index)
{
	ImageStore* store = &self.images;
	Placement* placement = &store.placements[index];
	self.touch_placement(placement);
	if (placement.virtual) store.virtual_count--;
	placement.image.placements--;
	store.placements.remove_at(index);
}

fn void Terminal.add_placement(&self, Placement placement)
{
	ImageStore* store = &self.images;
	// In front of all others with the same z-index, except for images with a higher number.
	sz index = store.placements.len();
	for (; index > 0; index--)
	{
		Placement* other = &store.placements[index - 1];
		if (other.z < placement.z || (other.z == placement.z && other.image.id <= placement.image.id)) break;
	}
	store.placements.insert_at(index, placement);
	placement.image.placements++;
	placement.image.used = ++store.clock;
	if (placement.virtual) store.virtual_count++;
	self.touch_placement(&placement);
	if (!placement.virtual && !placement.image.alternate)
	{
		sz first;
		sz last;
		self.lines_of(&placement, &first, &last);
		store.first_end = math::min(store.first_end, last);
	}
}

<* Chooses placements to be removed. *>
alias PlacementTest = fn bool(Terminal* terminal, Placement* placement, void* context);

<*
 Removes the chosen placements of a screen.
 @param free_images : "Also the pixels of the images that had their last placement there. Images without a number go anyway"
*>
fn void Terminal.remove_placements(&self, bool alternate, PlacementTest chosen, void* context, bool free_images)
{
	ImageStore* store = &self.images;
	for (sz i = store.placements.len(); i-- > 0;)
	{
		// Removing an image can remove several placements.
		if (i >= store.placements.len()) continue;
		Placement* placement = &store.placements[i];
		Image* image = placement.image;
		if (image.alternate != alternate || !chosen(self, placement, context)) continue;
		self.remove_placement(i);
		if (!image.placements && (free_images || !image.id)) self.remove_image(image);
	}
}

<* Whether some part of a placement is in the rows from `first` to `last` of the screen, whatever the user looks at. *>
fn bool Terminal.covers_rows(&self, Placement* placement, sz first, sz last)
{
	if (placement.virtual) return false;
	sz start;
	sz end;
	self.lines_of(placement, &start, &end);
	sz pushed = placement.image.alternate ? self.alternate.pushed : self.primary.pushed;
	return start <= end && end - pushed >= first && start - pushed <= last;
}

fn bool is_on_screen(Terminal* terminal, Placement* placement, void* context) @private
{
	return terminal.covers_rows(placement, 0, (sz)terminal.rows - 1);
}

fn bool is_before_screen(Terminal* terminal, Placement* placement, void* context) @private
{
	return !placement.virtual && !terminal.covers_rows(placement, 0, sz::max);
}

fn bool is_forgotten(Terminal* terminal, Placement* placement, void* context) @private
{
	return !placement.virtual && !terminal.covers_rows(placement, -terminal.primary.history, sz::max);
}

// ---- What happens to the text ----

<* The screen was cleared. *>
fn void Terminal.remove_visible_images(&self)
{
	if (self.images.placements.len()) self.remove_placements(self.in_alternate(), &is_on_screen, null, true);
}

<* The history was cleared. *>
fn void Terminal.remove_history_images(&self)
{
	if (!self.images.placements.len()) return;
	self.remove_placements(false, &is_before_screen, null, true);
	self.find_first_end();
}

<* A program that uses the alternate screen begins with an empty one. *>
fn void Terminal.remove_alternate_images(&self)
{
	ImageStore* store = &self.images;
	for (sz i = store.images.len(); i-- > 0;) if (store.images[i].alternate) self.remove_image(store.images[i]);
}

<*
 A row of the primary screen has moved into the history, and all others up, except for those below the scrolling region.
 Images there stay where they are, as do those that reach into it from there.
*>
fn void Terminal.images_pushed(&self)
{
	ImageStore* store = &self.images;
	Grid* grid = &self.primary;
	if (self.bottom < self.rows - 1)
	{
		sz region_end = grid.pushed - 1 + self.bottom;
		foreach (&placement : store.placements)
		{
			if (placement.virtual || placement.image.alternate) continue;
			sz first;
			sz last;
			self.lines_of(placement, &first, &last);
			if (last > region_end) placement.line++;
		}
		self.find_first_end();
	}
	if (store.first_end < grid.pushed - grid.history) self.forget_images();
}

<* Removes the images whose lines do not exist any more. *>
fn void Terminal.forget_images(&self)
{
	self.remove_placements(false, &is_forgotten, null, true);
	self.find_first_end();
}

<*
 Rows from `top` to `bottom` have moved up by `count` rows without leaving anything behind, or down if it
 is negative. Images that are entirely between them move too and are cut off at the margins.
*>
fn void Terminal.images_rotated(&self, int top, int bottom, int count)
{
	ImageStore* store = &self.images;
	bool alternate = self.in_alternate();
	bool whole_screen = !top && bottom == self.rows - 1;
	sz pushed = self.grid.pushed;
	for (sz i = store.placements.len(); i-- > 0;)
	{
		if (i >= store.placements.len()) continue;
		Placement* placement = &store.placements[i];
		Image* image = placement.image;
		if (image.alternate != alternate || !self.covers_rows(placement, 0, (sz)self.rows - 1)) continue;
		sz first;
		sz last;
		self.lines_of(placement, &first, &last);
		if (!whole_screen && (first - pushed < top || last - pushed > bottom)) continue;
		placement.line -= count;
		if (!whole_screen)
		{
			placement.first_row = (int)math::max((sz)placement.first_row, pushed + top - placement.line);
			placement.end_row = (int)math::min((sz)placement.end_row, pushed + bottom + 1 - placement.line);
		}
		if (self.covers_rows(placement, 0, (sz)self.rows - 1)) continue;
		self.remove_placement(i);
		if (!image.placements) self.remove_image(image);
	}
	if (!alternate) self.find_first_end();
}

<* The cells of the primary screen that images are attached to, relative to the screen and in the order of the text. *>
fn Mark[] Terminal.image_marks(&self)
{
	Mark[] marks = mem::temp_array(Mark, self.images.placements.len());
	sz count;
	foreach (i, &placement : self.images.placements)
	{
		if (placement.virtual || placement.image.alternate) continue;
		Mark mark = { placement.column, (int)(placement.line - self.primary.pushed), (int)i };
		sz place = count++;
		for (; place > 0 && mark.is_before(marks[place - 1]); place--) marks[place] = marks[place - 1];
		marks[place] = mark;
	}
	return marks[:count];
}

<* Puts the images where Grid.resize() has moved their cells. *>
fn void Terminal.follow_marks(&self, Mark[] marks)
{
	foreach (mark : marks)
	{
		Placement* placement = &self.images.placements[mark.owner];
		placement.column = mark.x;
		placement.line = self.primary.pushed + mark.y;
	}
	if (marks.len) self.forget_images();
}
