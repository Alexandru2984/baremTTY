module bt::tests::stats @test;
import std::core::test;
import bt::stats;

fn void summary_of_nothing_is_zero()
{
	test::eq(stats::summarize({}).count, 0L);
}

fn void summary_of_odd_and_even_counts()
{
	long[5] odd = { 9, 1, 5, 3, 100 };
	Summary s = stats::summarize(&odd);
	test::eq(s.min, 1L);
	test::eq(s.median, 5L);
	test::eq(s.max, 100L);
	test::eq(s.p95, 100L);
	test::eq(s.mad, 4L); // deviations 4 4 0 2 95

	long[4] even = { 4, 1, 3, 2 };
	test::eq(stats::summarize(&even).median, 2L);
}

fn void p95_uses_nearest_rank()
{
	long[100] samples;
	foreach (i, &sample : samples) *sample = 100 - i;
	test::eq(stats::summarize(&samples).p95, 95L);
}

fn void recorder_keeps_the_latest_samples()
{
	Recorder recorder;
	test::eq(recorder.last(), 0L);
	for (long i = 0; i < stats::WINDOW_SIZE + 10; i++) recorder.add(i);
	Summary s = recorder.summary();
	test::eq(s.count, stats::WINDOW_SIZE);
	test::eq(s.min, 10L);
	test::eq(recorder.last(), stats::WINDOW_SIZE + 9);
	test::eq(recorder.summary().min, 10L); // summarizing does not disturb the samples
}
