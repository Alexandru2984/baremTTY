module bt::tests::images @private;
import std::core::test, std::encoding::base64, std::io, std::collections::list;
import bt::term @public, bt::image, bt::tests::screen;

<* A terminal whose cells are 10 pixels wide and 20 high. *>
fn void start(Terminal* t, int columns = 20, int rows = 10, sz history = 100)
{
	t.init(columns, rows, history);
	t.set_cell_size(10, 20);
}

fn void expect_reply(Terminal* t, String expected, int line = $$LINE)
{
	String reply = t.reply.str_view();
	assert(reply == expected, "line %d: %s instead of %s", line, reply.treplace("\e", "^"), expected.treplace("\e", "^"));
	t.reply.clear();
}

<* Sends pixels that all have the same color, with the given keys. *>
fn void send(Terminal* t, String keys, int width, int height, char[4] color = { 255, 0, 0, 255 }) => @pool()
{
	char[] data = mem::temp_array(char, (sz)width * height * 4);
	foreach (i, &c : data) *c = color[i % 4];
	t.feed(string::tformat("\e_G%s,s=%d,v=%d;%s\e\\", keys, width, height, base64::tencode(data)));
}

fn void send_file(Terminal* t, char kind, String path) => @pool()
{
	t.feed(string::tformat("\e_Gi=1,f=100,t=%c;%s\e\\", kind, base64::tencode(path)));
}

<* The placement in this position of the drawing order. *>
fn Placement* placement(Terminal* t, sz index = 0) => &t.images.placements[index];

fn void expect_placements(Terminal* t, sz images, sz placements, int line = $$LINE)
{
	sz have_images = t.images.images.len();
	sz have_placements = t.images.placements.len();
	assert(have_images == images && have_placements == placements, "line %d: %d images and %d placements", line, have_images, have_placements);
	screen::check_images(t);
}

extern fn CInt getpid();
extern fn CInt symlink(ZString target, ZString path);
extern fn CInt unlink(ZString path);

struct SizeCase
{
	String keys;
	int width;
	int height;
	int columns;
	int rows;
}

struct DeletionCase
{
	String keys;
	<* What is left. *>
	sz images;
	sz placements;
}

<* A PNG file of 3x2 pixels: red, green, blue, then white, black and half transparent red. *>
const char[*] SMALL_PNG = b64"iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAGElEQVR4nGP4z8DwHwwZ/gNJIGAAsxgaAKT1DHVCtaJWAAAAAElFTkSuQmCC";

module bt::tests::images @test;
import std::core::test, std::encoding::base64, std::io, std::math @norecurse, std::os::env, libc;
import bt::term @public, bt::image, bt::gfx, bt::app, bt::tests::screen;

// ---- Decoding ----

fn void pixels_are_converted()
{
	Bitmap rgb = image::from_bytes(x"010203 fffefd", 2, 1, 3)!!;
	defer rgb.free();
	test::eq(rgb.pixels[0], 0xFF010203u);
	test::eq(rgb.pixels[1], 0xFFFFFEFDu);
	test::eq(rgb.opaque, true);
	Bitmap rgba = image::from_bytes(x"ff8000ff ff800080 ffffff00", 3, 1, 4)!!;
	defer rgba.free();
	test::eq(rgba.pixels[0], 0xFFFF8000u);
	test::eq(rgba.pixels[1], 0x80804000u); // premultiplied
	test::eq(rgba.pixels[2], 0u);
	test::eq(rgba.opaque, false);
}

fn void png_files_are_decoded()
{
	Bitmap bitmap = image::from_png(&SMALL_PNG, 1000)!!;
	defer bitmap.free();
	test::eq(bitmap.width, 3);
	test::eq(bitmap.height, 2);
	uint[*] expected = { 0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFFFFFFFF, 0xFF000000, 0x80800000 };
	foreach (i, pixel : expected) test::eq(bitmap.pixels[i], pixel);
	test::eq(bitmap.opaque, false);
}

fn void broken_pictures_are_refused()
{
	// Every possible end, and every byte changed.
	char[SMALL_PNG.len] data = SMALL_PNG;
	for (sz length = 0; length < data.len - 12; length++)
	{
		Bitmap? bitmap = image::from_png(data[:length], 1000);
		assert(@catch(bitmap), "the first %d bytes are a picture", length);
	}
	for (sz i = 0; i < data.len; i++)
	{
		data[i] ^= 0x55;
		if (try bitmap = image::from_png(&data, 1000)) bitmap.free();
		data[i] ^= 0x55;
	}
	test::@error(image::from_png(&SMALL_PNG, 23), image::IMAGE_TOO_LARGE);
	test::@error(image::from_bytes(x"010203", 2, 1, 3), image::INCOMPLETE_IMAGE);
	test::@error(image::area(0, 5), image::INVALID_IMAGE);
	test::@error(image::area(10_001, 1), image::IMAGE_TOO_LARGE);
	test::@error(image::area(uint::max, uint::max), image::IMAGE_TOO_LARGE);
}

fn void compressed_data_has_the_expected_size()
{
	const char[*] DATA = b64"eJxjZGJmhCEAAKAAGQ=="; // four times 1, 2, 3
	char[] inflated = image::inflate(&DATA, 12)!!;
	defer mem::free(inflated.ptr);
	test::eq((String)inflated, "\x01\x02\x03\x01\x02\x03\x01\x02\x03\x01\x02\x03");
	test::@error(image::inflate(&DATA, 11), image::INVALID_IMAGE);
	test::@error(image::inflate(DATA[:10], 12), image::INVALID_IMAGE);
	char[] shorter = image::inflate(&DATA, 100)!!;
	defer mem::free(shorter.ptr);
	test::eq(shorter.len, 12L);
}

// ---- Scaling ----

fn void scaling_keeps_flat_colors()
{
	uint[35] pixels;
	foreach (&pixel : pixels) *pixel = 0xFF336699;
	uint[] target = mem::alloc_array(uint, 64 * 64);
	defer mem::free(target.ptr);
	int[*] sizes = { 1, 2, 3, 5, 7, 8, 20, 64 };
	foreach (width : sizes)
	{
		foreach (height : sizes)
		{
			foreach (bool nearest : { false, true })
			{
				uint[] part = target[:(sz)width * height];
				gfx::scale_rows(part, width, { &pixels, 7, 5, 7 }, width, height, 0, nearest);
				foreach (pixel : part) assert(pixel == 0xFF336699, "%dx%d: %x", width, height, pixel);
			}
		}
	}
}

fn void scaling_blends_neighbors()
{
	uint[4] pixels = { 0xFF000000, 0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF };
	uint[2] smaller;
	gfx::scale_rows(&smaller, 2, { &pixels, 4, 1, 4 }, 2, 1, 0);
	assert(smaller[0] & 0xFF < 0x40 && smaller[1] & 0xFF > 0xC0, "%x %x", smaller[0], smaller[1]);
	test::eq((smaller[0] & 0xFF) + (smaller[1] & 0xFF), 255u); // symmetrical
	uint[8] larger;
	gfx::scale_rows(&larger, 8, { &pixels, 4, 1, 4 }, 8, 1, 0);
	for (int i = 1; i < 8; i++) assert(larger[i] >= larger[i - 1], "pixel %d is darker", i);
	test::eq(larger[0], 0xFF000000u);
	test::eq(larger[7], 0xFFFFFFFFu);
	uint[8] repeated;
	gfx::scale_rows(&repeated, 8, { &pixels, 4, 1, 4 }, 8, 1, 0, true);
	foreach (i, pixel : repeated) test::eq(pixel, i < 4 ? 0xFF000000u : 0xFFFFFFFFu);
}

fn void rows_can_be_scaled_one_by_one()
{
	uint[13 * 11] pixels;
	foreach (i, &pixel : pixels) *pixel = 0xFF000000 | (uint)i * 7919 % 0xFFFFFF;
	Picture picture = { &pixels, 12, 11, 13 };
	int[2][*] sizes = { { 29, 31 }, { 5, 3 }, { 12, 11 }, { 40, 2 } };
	foreach (size : sizes)
	{
		foreach (bool nearest : { false, true })
		{
			uint[40 * 40] whole;
			uint[40 * 40] parts;
			gfx::scale_rows(whole[:(sz)size[0] * size[1]], size[0], picture, size[0], size[1], 0, nearest);
			for (int y = 0; y < size[1]; y++)
			{
				// Only the first columns.
				gfx::scale_rows(parts[(sz)y * size[0] : size[0] - 1], size[0] - 1, picture, size[0], size[1], y, nearest);
				for (int x = 0; x < size[0] - 1; x++) test::eq(parts[(sz)y * size[0] + x], whole[(sz)y * size[0] + x]);
			}
		}
	}
}

// ---- Protocol ----

fn void a_question_is_answered()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("\e_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\e\\\e[c");
	expect_reply(&t, "\e_Gi=31;OK\e\\\e[?62;22c");
	expect_placements(&t, 0, 0);
	t.feed("\e_Gi=31,s=2,v=1,a=q,f=24;AAAA\e\\");
	expect_reply(&t, "\e_Gi=31;ENODATA:There is less data than the size demands\e\\");
}

fn void answers_can_be_suppressed()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("\e_Gs=1,v=1,f=24;AAAA\e\\"); // no number: nobody asks, and nobody can use it
	expect_reply(&t, "");
	expect_placements(&t, 0, 0);
	t.feed("\e_Gi=1,s=1,v=1,f=24,q=1;AAAA\e\\");
	expect_reply(&t, "");
	t.feed("\e_Gi=1,s=9,v=9,f=24,q=1;AAAA\e\\");
	expect_reply(&t, "\e_Gi=1;ENODATA:There is less data than the size demands\e\\");
	t.feed("\e_Gi=1,s=9,v=9,f=24,q=2;AAAA\e\\");
	expect_reply(&t, "");
	expect_placements(&t, 1, 0);
}

fn void mistakes_are_reported()
{
	const String[2][*] CASES = {
		{ "i=1,I=2,s=1,v=1", "i=1,I=2;EINVAL:Only one of i and I can be given" },
		{ "i=1,f=99,s=1,v=1", "i=1;EINVAL:Unknown format" },
		{ "i=1,f=24", "i=1;EINVAL:The image is malformed" },
		{ "i=1,f=24,s=10001,v=1", "i=1;EFBIG:The image is too large" },
		{ "i=1,f=24,s=9000,v=9000", "i=1;EFBIG:The image is too large" },
		{ "i=1,f=24,s=1,v=1,o=x", "i=1;EINVAL:Unknown compression" },
		{ "i=1,f=100", "i=1;EINVAL:The image is malformed" },
		{ "i=1,f=24,s=1,v=1,t=s", "i=1;ENOTSUP:This way to send images is not supported" },
		{ "i=1,f=24,s=1,v=1,t=f", "i=1;ENOTSUP:This way to send images is not supported" },
		{ "a=p,i=7,p=3", "i=7,p=3;ENOENT:There is no such image" },
		{ "a=p,I=7", "I=7;ENOENT:There is no such image" },
		{ "a=f,i=7", "i=7;ENOTSUP:This action is not supported" },
	};
	foreach (mistake : CASES)
	{
		Terminal t;
		start(&t);
		defer t.free();
		t.feed(string::tformat("\e_G%s;AAAA\e\\", mistake[0]));
		expect_reply(&t, string::tformat("\e_G%s\e\\", mistake[1]));
		expect_placements(&t, 0, 0);
	}
	// Animations are not supported either, but nobody reads answers to the commands that control them.
	Terminal still;
	start(&still);
	defer still.free();
	still.feed("\e_Ga=a,i=7,s=3\e\\");
	expect_reply(&still, "");
	// What is malformed is ignored without an answer.
	const String[*] MALFORMED = { "i", "i=", "i=-", "i=x", "i=1;", "i=4294967296", "1=1", "i=1f=24", "i=99999999999999999999", "a=T T" };
	foreach (text : MALFORMED)
	{
		Terminal t;
		start(&t);
		defer t.free();
		t.feed(string::tformat("\e_G%s\e\\x", text));
		screen::expect(&t, "x");
		expect_placements(&t, 0, 0);
	}
}

fn void images_arrive_in_pieces()
{
	Terminal t;
	start(&t);
	defer t.free();
	String data = base64::tencode(&SMALL_PNG);
	t.feed(string::tformat("\e_Ga=T,f=100,i=3,m=1;%s\e\\", data[:40]));
	expect_placements(&t, 0, 0);
	t.feed(string::tformat("\e_Gm=1;%s\e\\\e_Gm=0;%s\e\\", data[40:40], data[80..]));
	expect_reply(&t, "\e_Gi=3;OK\e\\");
	expect_placements(&t, 1, 1);
	test::eq(t.images.images[0].bitmap.width, 3);

	// Keys may be repeated.
	t.feed(string::tformat("\e_Ga=t,f=100,i=4,m=1;%s\e\\\e_Ga=t,f=100,i=4,m=0;%s\e\\", data[:40], data[40..]));
	expect_reply(&t, "\e_Gi=4;OK\e\\");

	// After a mistake the rest is ignored, up to its end.
	t.feed("\e_Gi=5,f=99,m=1;AAAA\e\\\e_Gm=1;AAAA\e\\\e_Gm=0;AAAA\e\\");
	expect_reply(&t, "\e_Gi=5;EINVAL:Unknown format\e\\");
	t.feed("\e_Gi=5,f=24,s=1,v=1,m=1;AAAA\e\\\e_Gm=1;****\e\\\e_Gm=0;AAAA\e\\");
	expect_reply(&t, "\e_Gi=5;EINVAL:The image is malformed\e\\");
	expect_placements(&t, 2, 1);
}

fn void an_interrupted_image_does_not_spoil_the_next()
{
	Terminal t;
	start(&t);
	defer t.free();
	String data = base64::tencode(&SMALL_PNG);
	t.feed(string::tformat("\e_Ga=T,f=100,i=3,m=1;%s\e\\", data[:40]));
	t.feed(string::tformat("\e_Ga=T,f=100,i=4;%s\e\\", data));
	expect_reply(&t, "\e_Gi=4;OK\e\\");
	t.feed(string::tformat("\e_Ga=T,f=100,i=3,m=1;%s\e\\", data[:40]));
	t.feed("\e_Gi=31,s=1,v=1,a=q,f=24;AAAA\e\\");
	expect_reply(&t, "\e_Gi=31;OK\e\\");
	t.feed(string::tformat("\e_Ga=T,f=100,i=3,m=1;%s\e\\", data[:40]));
	t.feed("\e_Ga=d\e\\");
	test::eq(t.images.load.active, false);
	expect_placements(&t, 1, 0);
}

fn void more_data_than_announced_is_refused()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("\e_Gi=1,f=24,s=1,v=1,m=1;AAAA\e\\");
	for (int i = 0; i < 10; i++) t.feed("\e_Gm=1;AAAA\e\\");
	expect_reply(&t, "\e_Gi=1;EFBIG:The image is too large\e\\");
	test::eq(t.images.load.data.len, 0L);
	t.feed("\e_Gm=0;\e\\");
	test::eq(t.images.load.active, false);
}

fn void compressed_images_are_accepted()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("\e_Gi=1,f=24,s=2,v=2,o=z;eJxjZGJmhCEAAKAAGQ==\e\\");
	expect_reply(&t, "\e_Gi=1;OK\e\\");
	t.feed("\e_Gi=2,f=100,S=81,o=z;eJzrDPBz5+WS4mJgYOD19HAJAtLMQMzEwQYk55akSQEpCU8Xx5CKOck/zh/4IM8j+Y/ZUyGBYbOEFMOSrzylTlsXhQHVMHi6+rmsc0poAgCyexSY\e\\");
	expect_reply(&t, "\e_Gi=2;OK\e\\");
	expect_placements(&t, 2, 0);
	t.feed("\e_Gi=3,f=100,o=z;AAAA\e\\\e_Gi=3,f=100,S=4000000000,o=z;AAAA\e\\");
	expect_reply(&t, "\e_Gi=3;EINVAL:The image is malformed\e\\\e_Gi=3;EFBIG:The image is too large\e\\");
}

fn void the_terminal_chooses_numbers()
{
	Terminal t;
	start(&t);
	defer t.free();
	send(&t, "i=1", 1, 1);
	send(&t, "I=13", 1, 1);
	send(&t, "I=13", 2, 2);
	expect_reply(&t, "\e_Gi=1;OK\e\\\e_Gi=2,I=13;OK\e\\\e_Gi=3,I=13;OK\e\\");
	t.feed("\e_Ga=p,I=13,p=5\e\\"); // the newest one
	expect_reply(&t, "\e_Gi=3,I=13,p=5;OK\e\\");
	test::eq(placement(&t).image.bitmap.width, 2);
	expect_placements(&t, 3, 1);
	// The same number replaces an image with all its placements.
	send(&t, "i=3", 1, 1);
	expect_placements(&t, 3, 0);
}

fn void features_can_be_asked_for()
{
	const String[2][*] CASES = {
		{ "e=T,U=1,C=1", "i=9,e=T,C=1,U=1;OK" },
		{ "e=T,f=100,t=d,o=z,z=-3,k=2,m=1", "i=9,e=T,f=100,k=2,o=z,z=-3;OK" },
		{ "e=T,f=16,t=s,C=2,U=3", "i=9,e=T;OK" },
		{ "e=p,k=2,P=1,x=5", "i=9,e=p,k=2,x=5;OK" },
		{ "e=d,d=I,z=1", "i=9,e=d,d=I,z=1;OK" },
		{ "e=d,d=f", "i=9,e=d;OK" },
		{ "e=f,r=1", "i=9;OK" },
	};
	foreach (question : CASES)
	{
		Terminal t;
		start(&t);
		defer t.free();
		t.feed(string::tformat("\e_Ga=q,i=9,%s\e\\", question[0]));
		expect_reply(&t, string::tformat("\e_G%s\e\\", question[1]));
	}
}

fn void other_strings_are_ignored()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("a\e_hello\e\\b\e_\e\\c\e^Ga=T\e\\d\eXG\e\\e");
	screen::expect(&t, "abcde");
	expect_reply(&t, "");
	// Too long to be an image: skipped as a whole.
	t.feed("\e_Gi=1,s=1,v=1,f=24;");
	char[4096] letters;
	foreach (&c : letters) *c = 'A';
	for (int i = 0; i < 300; i++) t.feed(&letters);
	t.feed("\e\\f");
	screen::expect(&t, "abcdef");
	expect_reply(&t, "");
	assert(t.parser.string.len <= 2 * term::MAX_STRING, "%d bytes are kept", t.parser.string.len);
}

// ---- Placements ----

fn void the_cursor_moves_behind_an_image()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("ab");
	send(&t, "a=T,i=1", 25, 41); // 3 columns, 3 rows
	t.feed("c");
	screen::expect(&t, "ab||     c");
	test::eq(placement(&t).line, 0L);
	test::eq(placement(&t).column, 2);
	Extent extent = t.extent_of(placement(&t));
	test::eq(extent.columns, 3);
	test::eq(extent.rows, 3);
	t.feed("\e[H\e_Ga=p,i=1,C=1\e\\d");
	test::eq(t.cursor.x, 1);
	test::eq(t.cursor.y, 0);
	// As wide as the screen: the text goes on in the next row.
	t.feed("\e[5H\e_Ga=p,i=1,c=20,r=2\e\\");
	test::eq(t.cursor.x, 0);
	test::eq(t.cursor.y, 6);
}

fn void the_size_follows_from_what_is_given()
{
	Terminal t;
	start(&t, 100, 50);
	defer t.free();
	send(&t, "i=1", 100, 40);
	SizeCase[*] cases = {
		{ "", 100, 40, 10, 2 },
		{ "X=5,Y=7", 100, 40, 11, 3 },
		{ "c=20", 200, 80, 20, 4 },
		{ "r=4", 200, 80, 20, 4 },
		{ "c=5,r=10", 50, 200, 5, 10 },
		{ "c=5,r=10,X=5,Y=7", 45, 193, 5, 10 },
		{ "x=10,y=10,w=30,h=20", 30, 20, 3, 1 },
		{ "x=90,y=30,w=300,h=200", 10, 10, 1, 1 },
		{ "c=4,w=10,h=10", 40, 40, 4, 2 },
	};
	foreach (&expected : cases)
	{
		t.feed(string::tformat("\e_Ga=p,i=1,p=1,C=1,q=1,%s\e\\", expected.keys));
		Extent extent = t.extent_of(placement(&t));
		assert(extent.width == expected.width && extent.height == expected.height && extent.columns == expected.columns && extent.rows == expected.rows,
			"%s: %dx%d pixels, %dx%d cells", expected.keys, extent.width, extent.height, extent.columns, extent.rows);
	}
	t.reply.clear();
	t.feed("\e_Ga=p,i=1,x=100\e\\\e_Ga=p,i=1,c=2001\e\\");
	expect_reply(&t, "\e_Gi=1;EINVAL:Nothing of the image is to be shown\e\\\e_Gi=1;EINVAL:The image would cover too many cells\e\\");
	expect_placements(&t, 1, 1);
}

fn void images_change_with_the_size_of_cells()
{
	Terminal t;
	start(&t, 100, 50);
	defer t.free();
	send(&t, "a=T,i=1,C=1", 100, 40);
	t.feed("\e_Ga=p,i=1,c=20,C=1,q=1\e\\\e_Ga=p,i=1,c=5,r=5,C=1,q=1\e\\");
	int[2][3] small = { { 50, 20 }, { 100, 40 }, { 25, 50 } };
	int[2][3] normal = { { 100, 40 }, { 200, 80 }, { 50, 100 } };
	// Narrower cells: the picture keeps its shape and covers no more cells than before.
	int[2][3] narrow = { { 50, 20 }, { 100, 40 }, { 25, 100 } };
	t.set_cell_size(5, 10);
	foreach (i, size : small) test::eq(t.extent_of(placement(&t, i)).width, size[0]);
	foreach (i, size : small) test::eq(t.extent_of(placement(&t, i)).height, size[1]);
	t.set_cell_size(5, 20);
	foreach (i, size : narrow) test::eq(t.extent_of(placement(&t, i)).height, size[1]);
	t.set_cell_size(10, 20);
	foreach (i, size : normal) test::eq(t.extent_of(placement(&t, i)).height, size[1]);
}

fn void a_placement_with_the_same_number_moves()
{
	Terminal t;
	start(&t);
	defer t.free();
	send(&t, "i=1", 10, 20);
	t.feed("\e_Ga=p,i=1,p=2\e\\\e[4;5H\e_Ga=p,i=1,p=2\e\\\e_Ga=p,i=1,p=3\e\\\e_Ga=p,i=1\e\\\e_Ga=p,i=1\e\\");
	expect_placements(&t, 1, 4);
	test::eq(placement(&t).line, 3L);
	test::eq(placement(&t).column, 4);
}

fn void images_are_ordered_by_depth()
{
	Terminal t;
	start(&t);
	defer t.free();
	send(&t, "i=2", 1, 1);
	send(&t, "i=1", 1, 1);
	t.feed("\e_Ga=p,i=2,z=1\e\\\e_Ga=p,i=2\e\\\e_Ga=p,i=1\e\\\e_Ga=p,i=2,z=-5\e\\\e_Ga=p,i=1,z=1\e\\");
	int[2][*] expected = { { 2, -5 }, { 1, 0 }, { 2, 0 }, { 1, 1 }, { 2, 1 } };
	foreach (i, pair : expected)
	{
		test::eq(placement(&t, i).image.id, (uint)pair[0]);
		test::eq(placement(&t, i).z, pair[1]);
	}
}

// ---- Scrolling and erasing ----

fn void images_scroll_into_the_history()
{
	Terminal t;
	start(&t, 20, 5, 10);
	defer t.free();
	t.feed("\e[4H");
	send(&t, "a=T,i=1", 10, 60); // one row more than there is room for
	test::eq(t.grid.history, 1L);
	test::eq(placement(&t).line, 3L);
	test::eq(t.cursor.y, 4);
	for (int i = 0; i < 14; i++) t.feed("\n");
	expect_placements(&t, 1, 1); // the last row is the first of the history
	t.feed("\n");
	expect_placements(&t, 0, 0);
	test::eq(t.images.bytes, 0L);
}

fn void images_can_be_taller_than_the_screen()
{
	Terminal t;
	start(&t, 20, 5, 100);
	defer t.free();
	t.feed("a\r\n");
	send(&t, "a=T,i=1", 10, 20 * 17);
	t.feed("b");
	test::eq(t.grid.history, 13L);
	test::eq(placement(&t).line, 1L);
	test::eq(t.grid.pushed + t.cursor.y, 17L);
	screen::expect(&t, "a||||||||||||||||| b", -13);
	// Without a history only the end is left, and nothing if the cursor has to go below.
	t.feed("\e[?1049h\e_Ga=d,d=A\e\\");
	send(&t, "a=T,i=2", 10, 20 * 17);
	test::eq(placement(&t, 1).line, -12L);
	expect_placements(&t, 2, 2);
	send(&t, "a=T,i=3,c=20,r=5", 10, 10);
	expect_placements(&t, 2, 2);
}

fn void an_image_survives_its_older_placements()
{
	Terminal t;
	start(&t, 20, 5, 0);
	defer t.free();
	send(&t, "a=T,i=1,C=1", 10, 60);
	t.feed("\e[5H\e_Ga=p,i=1,p=2\e\\\n\n\e_Ga=p,i=1,r=5,c=1\e\\"); // scrolls all others away
	expect_placements(&t, 1, 1);
	test::eq(placement(&t).rows, 5);
}

fn void images_move_with_the_scrolling_region()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("\e[3;8r");
	t.feed("\e[4H");
	send(&t, "a=T,i=1,C=1", 10, 40); // rows 3 and 4
	t.feed("\e[1H\e_Ga=p,i=1,C=1\e\\\e[7H\e_Ga=p,i=1,c=1,r=3,C=1\e\\"); // above, and across the lower margin
	t.feed("\e[2S");
	test::eq(placement(&t, 0).line, 1L);
	test::eq(placement(&t, 0).first_row, 1); // the first row was cut off
	test::eq(placement(&t, 1).line, 0L);
	test::eq(placement(&t, 2).line, 6L);
	t.feed("\e[T"); // what is cut off does not come back
	test::eq(placement(&t, 0).line, 2L);
	test::eq(placement(&t, 0).first_row, 1);
	t.feed("\e[5T");
	expect_placements(&t, 1, 2);
}

fn void images_below_the_region_stay()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.feed("\e[9H");
	send(&t, "a=T,i=1,C=1", 10, 20);
	t.feed("\e[2H\e_Ga=p,i=1,p=1,C=1\e\\\e[1;8r\e[8H\n\n\n");
	test::eq(t.grid.history, 3L);
	test::eq(placement(&t, 0).line - t.grid.pushed, 8L);
	test::eq(placement(&t, 1).line - t.grid.pushed, -2L);
}

fn void clearing_the_screen_removes_images()
{
	Terminal t;
	start(&t, 20, 5, 10);
	defer t.free();
	send(&t, "a=T,i=1", 10, 20);
	t.feed("\n\n\n\n\n\n\r\e_Ga=p,i=1\e\\");
	t.feed("\e[H\e[K\e[J\e[1J\e[X\e[P\e[L\e[M"); // these are only for text
	expect_placements(&t, 1, 2);
	t.feed("\e[2J");
	expect_placements(&t, 1, 1);
	t.feed("\e[3J");
	expect_placements(&t, 0, 0);
	send(&t, "a=T,i=1", 10, 20);
	send(&t, "i=2", 10, 20);
	t.feed("\ec");
	expect_placements(&t, 1, 0);
}

fn void both_screens_have_their_own_images()
{
	Terminal t;
	start(&t);
	defer t.free();
	send(&t, "a=T,i=1", 10, 20);
	t.feed("\e[?1049h\e_Ga=p,i=1\e\\");
	t.reply.clear();
	send(&t, "a=T,i=1", 30, 20);
	send(&t, "a=T,i=2", 30, 20);
	expect_placements(&t, 3, 3);
	t.feed("\e_Ga=d,d=A\e\\");
	expect_placements(&t, 1, 1);
	send(&t, "a=T,i=2", 30, 20);
	t.feed("\n\n\n\n\n\n\n\n\n\n\n"); // there is no history to go to
	expect_placements(&t, 1, 1);
	send(&t, "a=T,i=2", 30, 20);
	t.feed("\e[?1049l");
	test::eq(t.find_image(1).bitmap.width, 10);
	t.feed("\e[?1049h");
	expect_placements(&t, 1, 1);
}

fn void only_rows_with_changes_are_drawn_again()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.drawn();
	t.feed("\e[3H");
	ulong before = t.drawn();
	send(&t, "a=T,i=1,C=1", 10, 40);
	for (int y = 0; y < 10; y++) test::eq(t.changed_since(y, before), y == 2 || y == 3);
	before = t.drawn();
	t.feed("\e_Ga=d,d=i,i=1\e\\");
	for (int y = 0; y < 10; y++) test::eq(t.changed_since(y, before), y == 2 || y == 3);
}

// ---- Deleting ----

fn void images_are_deleted_by_many_criteria()
{
	// In a screen with: 1 at (1,1) with 2x2 cells, 2 at (5,1) with z=3, 2 again at (5,5), 3 without a placement, 4 virtual.
	DeletionCase[*] cases = {
		{ "", 4, 1 },
		{ "d=a", 4, 1 },
		{ "d=A", 2, 1 },
		{ "d=i,i=1", 4, 3 },
		{ "d=I,i=1", 3, 3 },
		{ "d=I,i=3", 3, 4 },
		{ "d=I,i=4", 3, 3 },
		{ "d=i,i=2", 4, 2 },
		{ "d=i,i=2,p=7", 4, 3 },
		{ "d=I,i=2,p=7", 4, 3 },
		{ "d=I,i=2,p=8", 4, 4 },
		{ "d=n,I=5", 4, 4 },
		{ "d=c", 4, 3 },
		{ "d=C", 3, 3 },
		{ "d=p,x=5,y=5", 4, 3 },
		{ "d=p,x=4,y=5", 4, 4 },
		{ "d=q,x=5,y=1,z=3", 4, 3 },
		{ "d=q,x=5,y=1,z=2", 4, 4 },
		{ "d=x,x=5", 4, 2 },
		{ "d=y,y=1", 4, 2 },
		{ "d=y,y=2", 4, 3 },
		{ "d=z,z=3", 4, 3 },
		{ "d=r,x=2,y=4", 4, 1 },
		{ "d=R,x=2,y=4", 1, 1 },
		{ "d=f,i=1", 4, 4 },
		{ "d=~", 4, 4 },
	};
	foreach (&deletion : cases)
	{
		Terminal t;
		start(&t);
		defer t.free();
		send(&t, "i=1,a=T,C=1", 20, 40);
		send(&t, "i=2,q=1", 10, 20);
		t.feed("\e[1;5H\e_Ga=p,i=2,z=3,p=7\e\\\e[5;5H\e_Ga=p,i=2\e\\");
		send(&t, "i=3", 10, 20);
		send(&t, "i=4,a=T,U=1,c=2,r=2", 10, 20);
		t.feed("\e[2;2H");
		t.reply.clear();
		expect_placements(&t, 4, 4);
		t.feed(string::tformat("\e_Ga=d,%s\e\\", deletion.keys));
		assert(t.images.images.len() == deletion.images && t.images.placements.len() == deletion.placements,
			"%s: %d images and %d placements are left", deletion.keys, t.images.images.len(), t.images.placements.len());
		screen::check_images(&t);
		expect_reply(&t, "");
	}
}

fn void old_images_make_room()
{
	Terminal t;
	start(&t);
	defer t.free();
	t.images.max_bytes = 1000;
	send(&t, "i=1,a=T", 10, 10);
	send(&t, "i=2", 10, 10);
	send(&t, "i=3", 10, 10); // 2 is not shown anywhere
	assert(t.find_image(1) && !t.find_image(2) && t.find_image(3));
	t.feed("\e_Ga=p,i=3\e\\");
	send(&t, "i=4,a=T", 10, 10);
	assert(!t.find_image(1) && t.find_image(3) && t.find_image(4));
	expect_placements(&t, 2, 2);
	t.reply.clear();
	send(&t, "i=5", 16, 16);
	expect_reply(&t, "\e_Gi=5;EFBIG:The image is too large\e\\");
	expect_placements(&t, 2, 2);
}

// ---- Changing the size of the window ----

fn void images_follow_their_text()
{
	Terminal t;
	start(&t, 10, 5, 20);
	defer t.free();
	t.feed("0123456789abcdefgh\e[7D");
	send(&t, "a=T,i=1,C=1", 10, 20); // on the b, the second character of the second row
	t.feed("\r\n\e[4C\e_Ga=p,i=1,C=1\e\\"); // in a blank row
	t.feed("\r\nxy\e[3C\e_Ga=p,i=1,C=1\e\\"); // three cells behind the text
	t.feed("\r\n\e[6C\e_Ga=p,i=1,C=1\e\\\e[A\r"); // below everything
	Position[4] first = { { 1, 1 }, { 4, 2 }, { 5, 3 }, { 6, 4 } };
	foreach (i, cell : first) assert(placement(&t, i).column == cell.x && placement(&t, i).line == cell.y, "image %d", i);

	t.resize(5, 8); // 01234 56789 abcde fgh
	Position[4] narrow = { { 1, 2 }, { 4, 4 }, { 5, 5 }, { 6, 6 } };
	foreach (i, cell : narrow)
	{
		sz line = placement(&t, i).line - t.grid.pushed + t.grid.history;
		assert(placement(&t, i).column == cell.x && line == cell.y, "image %d is at %d,%d", i, placement(&t, i).column, line);
	}
	t.resize(30, 8); // all in one line
	Position[4] wide = { { 11, 0 }, { 4, 1 }, { 5, 2 }, { 6, 3 } };
	foreach (i, cell : wide)
	{
		sz line = placement(&t, i).line - t.grid.pushed + t.grid.history;
		assert(placement(&t, i).column == cell.x && line == cell.y, "image %d is at %d,%d", i, placement(&t, i).column, line);
	}
	screen::check_images(&t);
}

fn void images_of_forgotten_lines_are_removed()
{
	Terminal t;
	start(&t, 10, 3, 3);
	defer t.free();
	send(&t, "a=T,i=1", 10, 20);
	t.feed("\r\n0123456789\r\n0123456789\r\n0123456789\r\n0123456789");
	expect_placements(&t, 1, 1);
	t.resize(5, 3);
	expect_placements(&t, 0, 0);

	// With larger cells the same picture ends earlier.
	t.feed("\r");
	send(&t, "a=T,i=1,c=1", 10, 100);
	t.feed("\r\n\n\n\n\n");
	expect_placements(&t, 1, 1);
	t.set_cell_size(10, 100);
	expect_placements(&t, 0, 0);
}

// ---- Images as text ----

fn void placeholders_continue_their_neighbors()
{
	Terminal t;
	start(&t);
	defer t.free();
	// U+0305 is 0, U+030D is 1, U+030E is 2.
	t.feed("\e[38;5;42m\U0010EEEE\u030D\u030E\u0305\U0010EEEE\U0010EEEE\u030D\U0010EEEE\u030E\U0010EEEE\e[31m\U0010EEEE\e[38;2;1;2;3m\U0010EEEE\u0305\u0305\u030Dx");
	uint[3][*] expected = {
		{ 42, 1, 2 }, { 42, 1, 3 }, { 42, 1, 4 }, // all of one row
		{ 42, 2, 0 }, { 42, 2, 1 }, // another row
		{ 1, 0, 0 }, // another image
		{ 0x01010203, 0, 0 },
	};
	ImageCell left;
	foreach (x, part : expected)
	{
		Cell cell = t.grid.line(0).at((int)x);
		assert(t.is_placeholder(cell.codepoint), "cell %d", x);
		left = t.image_cell(cell, left);
		assert(left.image == part[0] && (uint)left.row == part[1] && (uint)left.column == part[2], "cell %d: %d, %d, %d", x, left.image, left.row, left.column);
	}
	test::eq(t.is_placeholder(t.grid.line(0).at((int)expected.len).codepoint), false);
	test::eq(term::number_of_mark(0x1D244), 296);
	test::eq(term::number_of_mark(0x1D245), -1);
	test::eq(term::number_of_mark('a'), -1);

	DString text;
	defer text.free();
	t.start_selection(t.point_at(0, 0), LINE);
	t.copy_selection(&text);
	test::eq(text.str_view(), "x");
}

fn void virtual_placements_wait_for_text()
{
	Terminal t;
	start(&t);
	defer t.free();
	send(&t, "a=T,U=1,i=1,c=4,r=2,q=2", 10, 20);
	send(&t, "a=T,U=1,i=1,c=5,r=3,q=2", 10, 20);
	test::eq(t.cursor.x, 0);
	expect_placements(&t, 1, 1);
	test::eq(t.virtual_placement(1).columns, 5);
	assert(!t.virtual_placement(2));
	t.feed("\e[2J\e_Ga=d,d=A\e\\\e_Ga=d,d=c\e\\");
	expect_placements(&t, 1, 1);
	t.feed("\e_Ga=d,d=I,i=1\e\\");
	expect_placements(&t, 0, 0);
}

// ---- Files ----

fn void only_files_made_for_images_are_read()
{
	const String OK = "\e_Gi=1;OK\e\\";
	const String REFUSED = "\e_Gi=1;EBADF:Failed to read image file\e\\";
	Terminal t;
	start(&t);
	defer t.free();
	t.read_image_file = &app::read_image_file;
	String marked = string::tformat("/tmp/baremtty-test-%d-tty-graphics-protocol", getpid());
	String other = string::tformat("/tmp/baremtty-test-%d-other", getpid());
	file::save(marked, &SMALL_PNG)!!;
	file::save(other, &SMALL_PNG)!!;
	defer unlink(other.zstr_tcopy());

	send_file(&t, 't', marked);
	expect_reply(&t, OK);
	assert(!file::exists(marked), "a temporary file has to be removed");
	send_file(&t, 't', marked);
	expect_reply(&t, REFUSED);
	send_file(&t, 't', other);
	expect_reply(&t, REFUSED);
	// Also through a link with the right name.
	symlink(other.zstr_tcopy(), marked.zstr_tcopy());
	send_file(&t, 't', marked);
	expect_reply(&t, REFUSED);
	unlink(marked.zstr_tcopy());
	assert(file::exists(other));

	send_file(&t, 'f', other);
	expect_reply(&t, "\e_Gi=1;ENOTSUP:This way to send images is not supported\e\\");
	t.allow_image_files = true;
	send_file(&t, 'f', other);
	expect_reply(&t, OK);
	assert(file::exists(other), "only temporary files are removed");
	foreach (path : (String[]) { "/tmp", "/proc/self/maps", "/dev/null", "/dev/zero", "/nowhere", "", "relative", "/etc/passwd\0.png" })
	{
		send_file(&t, 'f', path);
		String reply = t.reply.str_view();
		assert(reply == REFUSED, "%s: %s", path, reply[1..]);
		t.reply.clear();
	}
	// A part of a file.
	String name = base64::tencode(other);
	t.feed(string::tformat("\e_Gi=1,f=24,s=1,v=1,t=f,S=3,O=1;%s\e\\", name));
	expect_reply(&t, OK);
	test::eq(t.find_image(1).bitmap.pixels[0], 0xFF504E47u); // PNG
	t.feed(string::tformat("\e_Gi=1,f=24,s=1,v=1,t=f,S=3000,O=1;%s\e\\\e_Gi=1,f=24,s=1,v=1,t=f,O=3000;%s\e\\", name, name));
	expect_reply(&t, string::tformat("%s%s", REFUSED, REFUSED));
}
