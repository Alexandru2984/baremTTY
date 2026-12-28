<*
 The graphics protocol of kitty: `APC G keys ; data ST` transmits images, places them on the screen and
 removes them (https://sw.kovidgoyal.net/kitty/graphics-protocol/). Animations and placements relative to
 others are answered with an error.
*>
module bt::term;
import std::math, std::encoding::base64;
import bt::image;

<* The protocol wants pieces of 4096 bytes. Some programs send everything at once. *>
const sz MAX_GRAPHICS_STRING @private = (1 << 20) + 1024;
<* For compressed data, whose result has a limit of its own. *>
const sz MAX_COMPRESSED @private = 64 << 20;
<* Takes the place of images in text, see placeholders.c3. *>
const uint PLACEHOLDER = 0x10EEEE;

excuse UNREADABLE_FILE;

<*
 Reads a file that a program has named instead of sending its contents. It has to fail in the same way for every
 reason, because the program may run on another machine and must not learn anything about files here.
 @param temporary : "The file was only made for this and is removed"
 @param size : "How many bytes to read, 0 for all of them"
*>
alias ImageFileReader = fn char[]?(String path, bool temporary, sz offset, sz size);

<* The keys of a command. All are letters. *>
struct GraphicsCommand @private
{
	uint['z' + 1] values;
	<* Bit n: the key 'A' + n was given. *>
	ulong given;
}

fn uint GraphicsCommand.get(&self, char key, uint fallback = 0) => self.has(key) ? self.values[key] : fallback;
fn bool GraphicsCommand.has(&self, char key) => self.given >> (key - 'A') & 1 != 0;
<* The value as a number of cells or pixels. *>
fn int GraphicsCommand.count(&self, char key) => (int)math::min(self.get(key), (uint)int::max);

fn ulong key_bit(char key) @private => 1UL << (key - 'A');

<* @return "false if it is malformed" *>
fn bool GraphicsCommand.parse(&self, String text)
{
	while (text.len)
	{
		if (text[0] == ',')
		{
			text = text[1..];
			continue;
		}
		if (text.len < 3 || !text[0].is_alpha() || text[1] != '=') return false;
		char key = text[0];
		text = text[2..];
		self.given |= key_bit(key);
		switch (key)
		{
			case 'a':
			case 'd':
			case 'e':
			case 'o':
			case 't':
				self.values[key] = text[0];
				text = text[1..];
			default:
				bool negative = text[0] == '-';
				if (negative) text = text[1..];
				ulong value;
				sz digits;
				while (digits < text.len && text[digits].is_digit() && value <= uint::max) value = value * 10 + text[digits++] - '0';
				if (!digits || value > uint::max || (negative && value > 1UL << 31)) return false;
				self.values[key] = negative ? -(uint)value : (uint)value;
				text = text[digits..];
		}
		if (text.len && text[0] != ',') return false;
	}
	return true;
}

<* An image whose data arrives in pieces. *>
struct ImageLoad
{
	bool active;
	<* The rest of the pieces is ignored. *>
	bool failed;
	GraphicsCommand command;
	char[] data;
	sz length;
	sz limit;
}

fn void ImageLoad.free(&self)
{
	if (self.data.len) mem::free(self.data.ptr);
	*self = {};
}

<*
 Whether a command is the next piece and not a new image, because the program was interrupted. Following
 pieces have no keys but m and q, or repeat all.
*>
fn bool ImageLoad.continued_by(&self, GraphicsCommand* command)
{
	char action = (char)command.get('a', 't');
	if (action != 't' && action != 'T' && action != self.command.get('a', 't')) return false;
	const ulong OWN = 1UL << ('m' - 'A') | 1UL << ('q' - 'A');
	if (command.given & ~(OWN | key_bit('a')) == 0) return true;
	if ((command.given ^ self.command.given) & ~OWN != 0) return false;
	foreach (key, value : command.values) if (key != 'm' && key != 'q' && value != self.command.values[key]) return false;
	return true;
}

<* Appends base64 text. *>
fn void? ImageLoad.add(&self, String text)
{
	while (text.len && text[^1] == '=') text = text[:text.len - 1];
	sz size = base64::decode_len(text.len, base64::NO_PAD)!;
	if (self.length + size > self.limit) return image::IMAGE_TOO_LARGE~;
	if (self.length + size > self.data.len)
	{
		sz larger = math::min(math::max(2 * self.data.len, self.length + size, (sz)8192), self.limit);
		self.data = ((char*)mem::realloc(self.data.ptr, larger))[:larger];
	}
	base64::decode_into(self.data[self.length : size], text, base64::NO_PAD)!;
	self.length += size;
}

<* The contents of an APC string after the G. *>
fn void Terminal.graphics_command(&self, String text)
{
	String payload = "";
	if (try separator = text.index_of_char(';'))
	{
		payload = text[separator + 1..];
		text = text[:separator];
	}
	GraphicsCommand command;
	if (!command.parse(text)) return;
	self.last.valid = false;
	ImageLoad* load = &self.images.load;
	if (load.active)
	{
		if (load.continued_by(&command))
		{
			if (command.has('q')) load.command.values['q'] = command.get('q');
			load.command.given |= command.given & key_bit('q');
			self.receive_image(payload, command.get('m') != 0);
			return;
		}
		load.free();
	}
	if (command.get('i') && command.get('I'))
	{
		self.answer_graphics(&command, "EINVAL:Only one of i and I can be given");
		return;
	}
	char action = (char)command.get('a', 't');
	switch (action)
	{
		case 'q':
			if (command.has('e'))
			{
				self.report_graphics_features(&command);
				return;
			}
			self.begin_image(&command, payload);
		case 't':
		case 'T':
			self.begin_image(&command, payload);
		case 'p':
			Image* image = self.find_image(command.get('i'), command.get('I'));
			if (!image)
			{
				self.answer_graphics(&command, "ENOENT:There is no such image");
				return;
			}
			self.answer_graphics(&command, self.place_image(&command, image), image.id);
		case 'd':
			self.delete_images(&command);
		case 'a':
			// Controls an animation. Nobody expects an answer, and icat leaves it to the shell. The first frame stays.
			return;
		default:
			self.answer_graphics(&command, "ENOTSUP:This action is not supported");
	}
}

<* Answers go only to programs that identify the image, as they cannot know otherwise what the answer is about. *>
fn void Terminal.answer_graphics(&self, GraphicsCommand* command, String message, uint id = 0)
{
	uint quiet = command.get('q');
	if (quiet > 1 || (quiet == 1 && message == "OK")) return;
	uint number = command.get('I');
	if (!id) id = command.get('i');
	if (!command.get('i') && !number) return;
	DString* reply = &self.reply;
	reply.append_string("\x1b_G");
	if (id) reply.appendf("i=%d", id);
	if (number) reply.appendf(id ? ",I=%d" : "I=%d", number);
	if (command.get('p')) reply.appendf(",p=%d", command.get('p'));
	reply.appendf(";%s\x1b\\", message);
}

// ---- Receiving ----

fn int bytes_per_pixel(GraphicsCommand* command) @private
{
	switch (command.get('f', 32))
	{
		case 24: return 3;
		case 32: return 4;
		default: return 0;
	}
}

fn void Terminal.begin_image(&self, GraphicsCommand* command, String payload)
{
	ImageLoad* load = &self.images.load;
	*load = { .active = true, .command = *command, .limit = MAX_COMPRESSED };
	bool compressed = command.get('o') == 'z';
	if (command.has('o') && !compressed)
	{
		self.fail_image("EINVAL:Unknown compression");
		return;
	}
	int channels = bytes_per_pixel(command);
	if (!channels && command.get('f') != 100)
	{
		self.fail_image("EINVAL:Unknown format");
		return;
	}
	if (channels)
	{
		sz? pixels = image::area(command.get('s'), command.get('v'));
		if (catch err = pixels)
		{
			self.fail_image(describe(err));
			return;
		}
		if (pixels * 4 > self.images.max_bytes)
		{
			self.fail_image(describe(image::IMAGE_TOO_LARGE));
			return;
		}
		// Some programs send a little more than necessary.
		if (!compressed) load.limit = pixels * channels + 16;
	}
	char medium = (char)command.get('t', 'd');
	if (medium == 'd')
	{
		self.receive_image(payload, command.get('m') != 0);
		return;
	}
	if ((medium != 't' && medium != 'f') || !self.read_image_file || (medium == 'f' && !self.allow_image_files))
	{
		self.fail_image("ENOTSUP:This way to send images is not supported");
		load.active = false;
		return;
	}
	if (catch err = self.load_image_file(command, payload))
	{
		self.fail_image(describe(err));
		load.active = false;
		return;
	}
	self.finish_image();
}

fn void? Terminal.load_image_file(&self, GraphicsCommand* command, String payload)
{
	ImageLoad* load = &self.images.load;
	load.limit = MAX_STRING;
	load.add(payload)!;
	String path = (String)load.data[:load.length];
	foreach (c : path) if (!c) return UNREADABLE_FILE~;
	// S is the size of the PNG file then, and not that of the compressed one.
	sz size = command.has('o') && !bytes_per_pixel(command) ? 0 : command.get('S');
	char[] contents = self.read_image_file(path, command.get('t') == 't', command.get('O'), size)!;
	mem::free(load.data.ptr);
	load.data = contents;
	load.length = contents.len;
}

fn String describe(fault reason) @private
{
	switch (reason)
	{
		case UNREADABLE_FILE:         return "EBADF:Failed to read image file";
		case image::IMAGE_TOO_LARGE:  return "EFBIG:The image is too large";
		case image::INCOMPLETE_IMAGE: return "ENODATA:There is less data than the size demands";
		default:                      return "EINVAL:The image is malformed";
	}
}

<* Answers with an error and ignores the pieces that still come. *>
fn void Terminal.fail_image(&self, String message)
{
	ImageLoad* load = &self.images.load;
	self.answer_graphics(&load.command, message);
	GraphicsCommand command = load.command;
	load.free();
	*load = { .active = command.get('m') != 0, .failed = true, .command = command };
}

fn void Terminal.receive_image(&self, String payload, bool more)
{
	ImageLoad* load = &self.images.load;
	if (load.failed)
	{
		if (!more) load.free();
		return;
	}
	if (catch err = load.add(payload))
	{
		self.fail_image(describe(err));
		load.active = more;
		return;
	}
	if (!more) self.finish_image();
}

fn void Terminal.finish_image(&self)
{
	ImageLoad* load = &self.images.load;
	GraphicsCommand command = load.command;
	Bitmap? bitmap = decode_image(&command, load.data[:load.length], self.images.max_bytes);
	load.free();
	if (catch err = bitmap)
	{
		self.answer_graphics(&command, describe(err));
		return;
	}
	char action = (char)command.get('a', 't');
	if (action == 'q')
	{
		bitmap.free();
		self.answer_graphics(&command, "OK");
		return;
	}
	uint id = command.get('i');
	uint number = command.get('I');
	if (id)
	{
		if (Image* old = self.find_image(id)) self.remove_image(old);
	}
	else if (number)
	{
		id = self.unused_image_id();
	}
	Image* image = self.add_image(id, number, bitmap);
	String message = action == 'T' ? self.place_image(&command, image) : "OK";
	// Nobody could ever show it.
	if (!image.id && !image.placements) self.remove_image(image);
	self.answer_graphics(&command, message, id);
}

fn Bitmap? decode_image(GraphicsCommand* command, char[] data, sz max_bytes) @private
{
	uint width = command.get('s');
	uint height = command.get('v');
	int channels = bytes_per_pixel(command);
	char[] inflated;
	defer if (inflated.len) mem::free(inflated.ptr);
	if (command.get('o') == 'z')
	{
		sz size = channels ? image::area(width, height)! * channels : command.get('S');
		if (!size) return image::INVALID_IMAGE~;
		if (size > (channels ? max_bytes : MAX_COMPRESSED)) return image::IMAGE_TOO_LARGE~;
		inflated = image::inflate(data, size)!;
		data = inflated;
	}
	return channels ? image::from_bytes(data, width, height, channels) : image::from_png(data, max_bytes);
}

// ---- Showing ----

<* Shows an image at the cursor, which then moves behind it. Returns the answer. *>
fn String Terminal.place_image(&self, GraphicsCommand* command, Image* image)
{
	if (command.get('P') || command.get('Q')) return "ENOTSUP:Relative placements are not supported";
	int x = command.count('x');
	int y = command.count('y');
	Bitmap* bitmap = &image.bitmap;
	if (x >= bitmap.width || y >= bitmap.height) return "EINVAL:Nothing of the image is to be shown";
	Cursor* cursor = &self.cursor;
	Placement placement = {
		.image = image,
		.id = image.id ? command.get('p') : 0,
		.virtual = command.get('U') == 1,
		.line = self.grid.pushed + cursor.y,
		.column = cursor.x,
		.source = {
			x, y,
			math::min(command.count('w') ?: int::max, bitmap.width - x),
			math::min(command.count('h') ?: int::max, bitmap.height - y),
		},
		.offset_x = math::min(command.count('X'), self.image_cell_width() - 1),
		.offset_y = math::min(command.count('Y'), self.image_cell_height() - 1),
		.columns = command.count('c'),
		.rows = command.count('r'),
		.cell_width = self.image_cell_width(),
		.cell_height = self.image_cell_height(),
		.z = (int)command.get('z'),
		.nearest = command.get('k') == 2,
		.end_row = int::max,
	};
	Extent extent;
	if (placement.columns <= MAX_SPAN && placement.rows <= MAX_SPAN) extent = self.extent_of(&placement);
	if (!extent.rows || extent.rows > MAX_SPAN || extent.columns > MAX_SPAN) return "EINVAL:The image would cover too many cells";
	if (placement.virtual)
	{
		// The placeholders were written for this size.
		placement.columns = extent.columns;
		placement.rows = extent.rows;
	}
	// The second placement with a number replaces the first one.
	if (image.id && (placement.id || placement.virtual))
	{
		foreach (i, &other : self.images.placements)
		{
			if (other.image != image || other.id != placement.id || (!placement.id && !other.virtual)) continue;
			self.remove_placement(i);
			break;
		}
	}
	if (self.images.placements.len() >= MAX_PLACEMENTS) return "ENOSPC:There are too many placements";
	if (!placement.virtual && command.get('C') != 1)
	{
		// The room is made first: only images that are entirely in the scrolling region move with it.
		bool in_region = cursor.y >= self.top && cursor.y <= self.bottom;
		// Scrolling must not remove the image together with an older placement.
		image.placements++;
		int down = self.move_behind(&extent);
		image.placements--;
		int row = cursor.y - down;
		placement.line = self.grid.pushed + row;
		if (in_region && self.top) placement.first_row = math::max(self.top - row, 0);
	}
	// The room for a large one can push itself out of the history.
	sz earliest = self.in_alternate() ? 0 : -self.grid.history;
	if (placement.virtual || self.covers_rows(&placement, earliest, sz::max)) self.add_placement(placement);
	return "OK";
}

<*
 Moves the cursor to the right of the last row of an image, and scrolls if there is not enough room for it.
 Returns how far the cursor is below the first row then.
*>
fn int Terminal.move_behind(&self, Extent* extent)
{
	Cursor* cursor = &self.cursor;
	cursor.wrap_pending = false;
	cursor.x += extent.columns;
	int down = extent.rows - 1;
	if (cursor.x >= self.columns)
	{
		cursor.x = 0;
		down++;
	}
	bool in_region = cursor.y <= self.bottom;
	int room = (in_region ? self.bottom : self.rows - 1) - cursor.y;
	cursor.y += math::min(down, room);
	if (!in_region) return math::min(down, room);
	// Not more than the height of the region is scrolled at once.
	for (int rest = down - room; rest > 0; rest -= self.bottom + 1) self.scroll(math::min(rest, self.bottom + 1));
	return down;
}

// ---- Deleting ----

<* What a command to delete images is about. *>
struct Deletion @private
{
	char what;
	Image* image;
	uint placement;
	<* Counted from 0. *>
	sz column;
	sz row;
	int z;
	uint first_id;
	uint last_id;
}

fn void Terminal.delete_images(&self, GraphicsCommand* command)
{
	char what = (char)command.get('d', 'a');
	bool free_images = what.is_upper();
	what = what.to_lower();
	Deletion deletion = {
		.what = what,
		.placement = command.get('p'),
		.column = (sz)command.get('x') - 1,
		.row = (sz)command.get('y') - 1,
		.z = (int)command.get('z'),
		.first_id = command.get('x'),
		.last_id = command.get('y'),
	};
	switch (what)
	{
		case 'c':
			deletion.column = self.cursor.x;
			deletion.row = self.cursor.y;
		case 'i':
		case 'n':
			deletion.image = what == 'i' ? self.find_image(command.get('i')) : self.find_image(0, command.get('I'));
			if (!deletion.image) return;
			if (free_images && !deletion.placement)
			{
				self.remove_image(deletion.image);
				return;
			}
		case 'r':
			if (!free_images) break;
			for (sz i = self.images.images.len(); i-- > 0;)
			{
				Image* image = self.images.images[i];
				if (image.alternate == self.in_alternate() && deletion.has_id(image)) self.remove_image(image);
			}
			return;
	}
	self.remove_placements(self.in_alternate(), &is_to_be_deleted, &deletion, free_images);
}

fn bool Deletion.has_id(&self, Image* image) => image.id && image.id >= self.first_id && image.id <= self.last_id;

fn bool is_to_be_deleted(Terminal* terminal, Placement* placement, void* context) @private
{
	Deletion* deletion = context;
	switch (deletion.what)
	{
		case 'i':
		case 'n':
			return placement.image == deletion.image && (!deletion.placement || placement.id == deletion.placement);
		case 'r':
			return deletion.has_id(placement.image);
	}
	if (placement.virtual) return false;
	bool in_row = terminal.covers_rows(placement, deletion.row, deletion.row);
	bool in_column = deletion.column >= placement.column && deletion.column < (sz)placement.column + terminal.extent_of(placement).columns;
	switch (deletion.what)
	{
		case 'a': return terminal.covers_rows(placement, 0, (sz)terminal.rows - 1);
		case 'c':
		case 'p': return in_row && in_column;
		case 'q': return in_row && in_column && placement.z == deletion.z;
		case 'x': return in_column;
		case 'y': return in_row;
		case 'z': return placement.z == deletion.z;
		default:  return false;
	}
}

// ---- Questions ----

<* Answers which keys of a command would have an effect. *>
fn void Terminal.report_graphics_features(&self, GraphicsCommand* command)
{
	char action = (char)command.get('e');
	String actions = "tTqpd";
	if (!actions.contains_char(action))
	{
		self.answer_graphics(command, "OK");
		return;
	}
	if (command.get('q') || !command.get('i')) return;
	DString* reply = &self.reply;
	reply.appendf("\x1b_Gi=%d,e=%c", command.get('i'), action);
	String keys = "cCdfhkoOprsStUvwxXyYz";
	foreach (key : keys)
	{
		uint value = command.get(key);
		if (!value || !self.supports_graphics(action, key, value)) continue;
		switch (key)
		{
			case 'd':
			case 'o':
			case 't': reply.appendf(",%c=%c", key, (char)value);
			case 'z': reply.appendf(",z=%d", (int)value);
			default:  reply.appendf(",%c=%d", key, value);
		}
	}
	reply.append_string(";OK\x1b\\");
}

fn bool Terminal.supports_graphics(&self, char action, char key, uint value)
{
	bool shows = action == 'T' || action == 'p';
	bool sends = action == 't' || action == 'T' || action == 'q';
	switch (key)
	{
		// Values that are the same as none are left out.
		case 'f': return sends && (value == 24 || value == 100);
		case 't': return sends && self.read_image_file && (value == 't' || (value == 'f' && self.allow_image_files));
		case 'o': return sends && value == 'z';
		case 's':
		case 'v':
		case 'S':
		case 'O': return sends;
		case 'C':
		case 'U': return shows && value == 1;
		case 'k': return shows && value <= 2;
		case 'c':
		case 'r': return shows && value <= MAX_SPAN;
		case 'w':
		case 'h':
		case 'X':
		case 'Y': return shows;
		case 'd':
			String known = "AcCiInNpPqQrRxXyYzZ";
			return action == 'd' && known.contains_char((char)value);
		case 'p':
		case 'x':
		case 'y':
		case 'z': return shows || action == 'd';
		default:  return false;
	}
}
