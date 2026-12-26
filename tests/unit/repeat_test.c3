module bt::tests::repeat @private;
import std::time;

fn Clock at(long milliseconds, long nanoseconds = 0) => (Clock)(milliseconds * 1_000_000 + nanoseconds);

module bt::tests::repeat @test;
import std::core::test;
import bt::input;

fn void a_held_key_repeats_after_the_delay()
{
	KeyRepeat repeat;
	repeat.press(30, at(0));
	test::eq(repeat.timeout(at(0)), -1); // the compositor did not send its settings yet
	repeat.configure(25, 600);
	repeat.press(30, at(1000));
	test::eq(repeat.timeout(at(1000)), 600);
	test::eq(repeat.due(at(1599)), false);
	test::eq(repeat.timeout(at(1599, 1)), 1); // rounded up, so that the loop does not spin
	test::eq(repeat.due(at(1600)), true);
	test::eq(repeat.due(at(1600)), false);
	test::eq(repeat.timeout(at(1600)), 40);
	test::eq(repeat.due(at(1640)), true);
}

fn void only_the_latest_key_repeats()
{
	KeyRepeat repeat;
	repeat.configure(25, 600);
	repeat.press(30, at(0));
	repeat.press(31, at(100));
	repeat.release(30);
	test::eq(repeat.active, true);
	test::eq(repeat.key, 31U);
	test::eq(repeat.due(at(650)), false);
	repeat.release(31);
	test::eq(repeat.timeout(at(700)), -1);
	test::eq(repeat.due(at(5000)), false);
}

fn void a_stall_causes_no_burst()
{
	KeyRepeat repeat;
	repeat.configure(25, 600);
	repeat.press(30, at(0));
	test::eq(repeat.due(at(5000)), true);
	test::eq(repeat.due(at(5000)), false);
	test::eq(repeat.timeout(at(5000)), 40);
}

fn void a_rate_of_zero_disables_repeating()
{
	KeyRepeat repeat;
	repeat.configure(25, 600);
	repeat.press(30, at(0));
	repeat.configure(0, 600);
	test::eq(repeat.timeout(at(0)), -1);
	repeat.press(30, at(0));
	test::eq(repeat.due(at(5000)), false);
}
