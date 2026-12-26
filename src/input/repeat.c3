<*
 Decides when a held key produces another event. It neither reads the clock nor sleeps, both are
 up to the event loop.
*>
module bt::input;
import std::time, std::math;

struct KeyRepeat
{
	<* Nanoseconds until the first repetition and between later ones. No repetition if 0. *>
	long delay;
	long interval;

	bool active;
	uint key;
	Clock next;
}

<* @param rate : "Repetitions per second, 0 turns repeating off" *>
fn void KeyRepeat.configure(&self, int rate, int delay_ms)
{
	self.interval = rate > 0 ? 1_000_000_000L / rate : 0;
	self.delay = math::max(delay_ms, 0) * 1_000_000L;
	if (!self.interval) self.stop();
}

<* The latest key pressed is the one that repeats. *>
fn void KeyRepeat.press(&self, uint key, Clock now)
{
	if (!self.interval) return;
	self.active = true;
	self.key = key;
	self.next = now + (NanoDuration)self.delay;
}

fn void KeyRepeat.release(&self, uint key)
{
	if (key == self.key) self.stop();
}

fn void KeyRepeat.stop(&self)
{
	self.active = false;
}

<* Returns whether `key` has to be repeated now, and schedules the next time. *>
fn bool KeyRepeat.due(&self, Clock now)
{
	if (!self.active || now < self.next) return false;
	self.next = self.next + (NanoDuration)self.interval;
	// After a stall, do not make up for the missed repetitions with a burst.
	if (self.next < now) self.next = now + (NanoDuration)self.interval;
	return true;
}

<* Time until the next repetition for poll(): milliseconds rounded up, or -1 for none. *>
fn int KeyRepeat.timeout(&self, Clock now)
{
	if (!self.active) return -1;
	if (now >= self.next) return 0;
	long nanoseconds = (long)(self.next - now);
	return (int)math::min((nanoseconds + 999_999) / 1_000_000, (long)int::max);
}
