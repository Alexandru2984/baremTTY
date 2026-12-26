<* Robust summary statistics for timing samples. *>
module bt::stats;
import std::math, std::sort;

struct Summary
{
	sz count;
	long min;
	long median;
	long p95;
	long max;
	<* Median absolute deviation from the median. *>
	long mad;
}

<*
 Summarizes the samples. Reorders `samples` in place and overwrites them with deviations.
 An empty input yields an all-zero summary.
*>
fn Summary summarize(long[] samples)
{
	if (!samples.len) return {};
	sort::quicksort(samples);
	Summary result = {
		.count = samples.len,
		.min = samples[0],
		.median = median_of_sorted(samples),
		.p95 = samples[(samples.len * 95 + 99) / 100 - 1],
		.max = samples[^1],
	};
	foreach (&sample : samples) *sample = math::abs(*sample - result.median);
	sort::quicksort(samples);
	result.mad = median_of_sorted(samples);
	return result;
}

fn long median_of_sorted(long[] sorted) @private
{
	sz middle = sorted.len / 2;
	if (sorted.len % 2) return sorted[middle];
	return sorted[middle - 1] + (sorted[middle] - sorted[middle - 1]) / 2;
}

const sz WINDOW_SIZE = 512;

<* Keeps the most recent samples in a fixed buffer, so recording never allocates. *>
struct Recorder
{
	long[WINDOW_SIZE] samples;
	sz total;
}

fn void Recorder.add(&self, long value)
{
	self.samples[self.total++ % WINDOW_SIZE] = value;
}

fn long Recorder.last(&self) => self.total ? self.samples[(self.total - 1) % WINDOW_SIZE] : 0;

fn Summary Recorder.summary(&self)
{
	long[WINDOW_SIZE] copy = self.samples;
	return summarize(copy[:math::min(self.total, WINDOW_SIZE)]);
}
