<*
 Scaling of pictures. Every new pixel is the mean of the old ones around it, weighted by their distance: when a
 picture grows this is bilinear interpolation, and when it shrinks no pixel is skipped.
*>
module bt::gfx;
import std::math;

<* A part of a picture with premultiplied alpha, 0xAARRGGBB. *>
struct Picture
{
	uint* pixels;
	int width;
	int height;
	<* From one row to the next, in pixels. *>
	sz stride;
}

<* Which old pixels a new one is made of. *>
struct Mixture @private
{
	int first;
	int count;
	<* Position of the first weight. *>
	int weights;
}

<*
 Computes rows of the picture as it looks with the size `width` x `height`, and of these the first
 columns, as many as fill `target`.

 @param columns : "Pixels in each row of `target`"
 @param nearest : "Repeats or skips pixels instead"
 @require picture.width > 0 && picture.height > 0 && picture.stride >= picture.width
 @require columns > 0 && columns <= width && target.len % columns == 0
 @require first_row >= 0 && first_row + target.len / columns <= height
*>
fn void scale_rows(uint[] target, int columns, Picture picture, int width, int height, int first_row, bool nearest = false) => @pool()
{
	int rows = (int)(target.len / columns);
	if (!rows) return;
	if (nearest)
	{
		for (int y = 0; y < rows; y++)
		{
			uint* from = picture.pixels + nearest_pixel((sz)first_row + y, picture.height, height) * picture.stride;
			uint[] row = target[(sz)y * columns : columns];
			foreach (x, &pixel : row) *pixel = from[nearest_pixel(x, picture.width, width)];
		}
		return;
	}

	float[] across_weights;
	Mixture[] across = mix(0, columns, picture.width, width, &across_weights);
	float[] down_weights;
	Mixture[] down = mix(first_row, rows, picture.height, height, &down_weights);

	// Every old row gets the new width and is then added to the new rows it is a part of. Many old rows can make
	// one new row, so they are not all kept.
	float[<4>][] sums = mem::temp_array(float[<4>], target.len);
	foreach (&sum : sums) *sum = (float[<4>])0.5f;
	float[<4>][] line = mem::temp_array(float[<4>], columns);
	int earliest;
	for (int y = down[0].first; y < down[rows - 1].first + down[rows - 1].count; y++)
	{
		uint* from = picture.pixels + y * picture.stride;
		foreach (x, &mixture : across)
		{
			uint* pixels = from + mixture.first;
			float* weights = &across_weights[mixture.weights];
			float[<4>] sum;
			for (int i = 0; i < mixture.count; i++) sum += to_channels(pixels[i]) * (float[<4>])weights[i];
			line[x] = sum;
		}
		while (down[earliest].first + down[earliest].count <= y) earliest++;
		for (int row = earliest; row < rows && down[row].first <= y; row++)
		{
			float[<4>] weight = (float[<4>])down_weights[down[row].weights + y - down[row].first];
			float[<4>]* to = &sums[(sz)row * columns];
			foreach (x, channels : line) to[x] += channels * weight;
		}
	}
	foreach (i, sum : sums) target[i] = to_pixel(sum);
}

fn sz nearest_pixel(sz position, int old, int new) @private @inline => (2 * position + 1) * old / (2 * (sz)new);

macro float[<4>] to_channels(uint pixel) @private => (float[<4>])(int[<4>])bitcast(pixel, char[<4>]);

macro uint to_pixel(float[<4>] channels) @private => bitcast((char[<4>])(int[<4>])channels, uint);

<* The mixtures for `count` new pixels from `start` on, when `old` pixels become `new` ones. In temporary memory. *>
fn Mixture[] mix(int start, int count, int old, int new, float[]* all_weights) @private
{
	double ratio = (double)old / new;
	double reach = math::max(ratio, 1.0);
	int most = (int)math::ceil(2 * reach) + 2;
	Mixture[] mixtures = mem::temp_array(Mixture, count);
	float[] weights = mem::temp_array(float, (sz)count * most);
	int used;
	foreach (i, &mixture : mixtures)
	{
		double center = ((double)start + (double)i + 0.5) * ratio;
		int first = math::max((int)math::floor(center - reach + 0.5), 0);
		int end = math::min((int)math::floor(center + reach + 0.5), old);
		first = math::min(first, old - 1);
		end = math::clamp(end, first + 1, first + most);
		*mixture = { first, end - first, used };
		double sum = 0;
		for (int x = first; x < end; x++) sum += math::max(1 - math::abs((double)x + 0.5 - center) / reach, 0.0);
		for (int x = first; x < end; x++)
		{
			double weight = sum > 0 ? math::max(1 - math::abs((double)x + 0.5 - center) / reach, 0.0) / sum : 1.0 / (double)(end - first);
			weights[used++] = (float)weight;
		}
	}
	*all_weights = weights;
	return mixtures;
}
