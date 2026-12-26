<*
 A fuzzer without outside dependencies. It feeds generated and mutated inputs to one target and
 keeps those that reach new code. The same seed always gives the same inputs.

 usage: baremtty-fuzz TARGET [--runs=N] [--seconds=N] [--seed=N] [--corpus=DIR] [--save=DIR] [FILE...]

 With files it only runs these, which reproduces a crash. The inputs run in a child process. If that
 one dies, the input is reduced to what is needed for the crash and saved as `crash-TARGET-HASH`.

 Coverage needs a build by tests/fuzz/build.sh. In any other build the inputs are just random.
*>
module fuzz;
import std::io, std::os::posix, std::sort, std::math @norecurse, std::time, libc;

<* One byte for each basic block, set to 1 by the instrumentation when the block runs. *>
const MAP_SIZE = 1 << 17;
char[MAP_SIZE] coverage @export("baremtty_coverage");

const sz MAX_INPUT = 1 << 16;
const int MAX_KEPT = 20_000;
const CInt RUN_SECONDS = 10;
const int MAX_REDUCTIONS = 3000;

alias RunFn = fn void(char[] input);
alias GenerateFn = fn void(Random* random, DString* out);

struct Target
{
	String name;
	RunFn run;
	GenerateFn generate;
}

<* What the child tells its parent. *>
struct Shared
{
	long runs;
	long blocks;
	long kept;
	sz length;
	char[MAX_INPUT] input;
}

struct Job
{
	Target target;
	long runs;
	long seconds;
	ulong seed;
	String corpus;
	String save;
	Shared* shared;
	char[][] kept;
}

extern fn CInt fork();
extern fn CInt waitpid(CInt pid, CInt* status, CInt options);
extern fn CUInt alarm(CUInt seconds);
extern fn void _exit(CInt status);
extern fn CInt dup2(CInt from, CInt to);
extern fn CInt open_file(ZString path, CInt flags) @cname("open");
<* Part of every sanitizer runtime. *>
extern fn usz allocated_bytes() @cname("__sanitizer_get_current_allocated_bytes") @weak;

fn int main(String[] args) => @pool()
{
	Job job = { .runs = 20_000, .seed = 1 };
	String[] files = mem::temp_array(String, args.len);
	sz file_count;
	bool known;
	foreach (i, arg : args)
	{
		if (!i) continue;
		String value;
		if (try position = arg.index_of_char('=')) value = arg[position + 1..];
		switch
		{
			case i == 1:
				foreach (target : TARGETS)
				{
					if (target.name != arg) continue;
					job.target = target;
					known = true;
				}
			case arg.starts_with("--runs="):    job.runs = value.to_long()!!;
			case arg.starts_with("--seconds="): job.seconds = value.to_long()!!;
			case arg.starts_with("--seed="):    job.seed = value.to_ulong()!!;
			case arg.starts_with("--corpus="):  job.corpus = value;
			case arg.starts_with("--save="):    job.save = value;
			case arg.starts_with("--"):         known = false;
			default:                            files[file_count++] = arg;
		}
	}
	if (!known)
	{
		io::eprintn("usage: baremtty-fuzz TARGET [--runs=N] [--seconds=N] [--seed=N] [--corpus=DIR] [--save=DIR] [FILE...]");
		foreach (target : TARGETS) io::eprintfn("  %s", target.name);
		return 2;
	}
	void* memory = posix::mmap(null, Shared::size, posix::PROT_READ | posix::PROT_WRITE, posix::MAP_SHARED | posix::MAP_ANONYMOUS, -1, 0);
	assert(memory != posix::MAP_FAILED);
	job.shared = memory;

	if (file_count)
	{
		int failed;
		foreach (path : files[:file_count])
		{
			char[] input = file::load_temp(path)!!;
			bool survived = job.survives(input, false);
			io::printfn("%s %s", survived ? "PASS" : "FAIL", path);
			if (!survived) failed = 1;
		}
		return failed;
	}

	CInt pid = fork();
	if (!pid)
	{
		job.work();
		libc::exit(0);
	}
	CInt status;
	waitpid(pid, &status, 0);
	Shared* shared = job.shared;
	io::printfn("%s: %d runs, %d blocks reached, %d inputs kept, seed %d", job.target.name, shared.runs, shared.blocks, shared.kept, job.seed);
	if (!status) return 0;
	job.reduce();
	return 1;
}

// ---- In the child ----

fn void Job.work(&self)
{
	Shared* shared = self.shared;
	Random random = { self.seed };
	self.kept = mem::new_array(char[], MAX_KEPT);
	defer
	{
		foreach (input : self.kept[:shared.kept]) mem::free(input);
		mem::free(self.kept);
	}
	if (self.corpus.len) self.load_corpus();
	Clock end = clock::now() + (NanoDuration)(self.seconds * 1_000_000_000);
	DString input;
	input.init(mem);
	defer input.free();
	while (self.seconds ? clock::now() < end : shared.runs < self.runs)
	{
		input.clear();
		if (shared.kept && random.below(4))
		{
			input.append_string((String)self.kept[(sz)random.below((uint)shared.kept)]);
			self.mutate(&random, &input);
		}
		else
		{
			self.target.generate(&random, &input);
		}
		self.try_input(((char[])input.str_view())[:math::min(input.len(), MAX_INPUT)]);
	}
}

<* Runs an input and keeps it if it is the first one to reach some block. *>
fn void Job.try_input(&self, char[] input)
{
	Shared* shared = self.shared;
	shared.length = input.len;
	shared.input[:input.len] = input[..];
	alarm(RUN_SECONDS);
	usz before = &allocated_bytes ? allocated_bytes() : 0;
	self.target.run(input);
	usz after = &allocated_bytes ? allocated_bytes() : 0;
	// The arena of the temp allocator may grow, but nothing else survives a run.
	assert(after < before + 4_000_000, "%d bytes were not freed", after - before);
	alarm(0);
	shared.runs++;
	long blocks;
	foreach (c : coverage) blocks += c;
	if (blocks <= shared.blocks || shared.kept == self.kept.len) return;
	shared.blocks = blocks;
	char[] copy = mem::new_array(char, input.len);
	copy[..] = input[..];
	self.kept[(sz)shared.kept++] = copy;
	if (self.save.len) @pool() { file::save(string::tformat("%s/%016x", self.save, hash(input)), input)!!; };
}

fn void Job.load_corpus(&self) => @pool()
{
	PathList files = path::ls(tmem, path::new(tmem, self.corpus)!!)!!;
	String[] names = mem::temp_array(String, files.len());
	foreach (i, path : files) names[i] = (String)path;
	sort::quicksort(names, fn int(String a, String b) => a.compare_to(b));
	foreach (name : names) self.try_input(file::load_temp(string::tformat("%s/%s", self.corpus, path::new(tmem, name)!!.basename()))!!);
}

fn void Job.mutate(&self, Random* random, DString* input)
{
	const char[*] VALUES = { 0, 1, 7, 10, 13, 24, 27, 0x7F, 0x80, 0xFF, ';', ':', '?', '[', ']', '\\', '9' };
	for (uint i = 0; i <= random.below(6); i++)
	{
		sz length = input.len();
		sz from = (sz)random.below((uint)length + 1);
		sz count = math::min((sz)random.below(16) + 1, length - from);
		switch (random.below(7))
		{
			case 0:
				if (count) input.set(from, (char)random.next());
			case 1:
				if (count) input.set(from, VALUES[random.below(VALUES.len)]);
			case 2:
				input.insert_char_at(from, VALUES[random.below(VALUES.len)]);
			case 3:
				if (count) input.delete(from, count);
			case 4:
				if (count) @pool() { input.insert_chars_at(from, input.str_view()[from:count].tcopy()); };
			case 5:
				// The end of another input.
				char[] other = self.kept[(sz)random.below((uint)self.shared.kept)];
				input.chop(from);
				input.append_string((String)other[(sz)random.below((uint)other.len + 1)..]);
			default:
				DString more;
				more.init(mem);
				self.target.generate(random, &more);
				input.insert_chars_at(from, more.str_view());
				more.free();
		}
	}
}

// ---- After a crash ----

<* Runs an input in a process of its own. *>
fn bool Job.survives(&self, char[] input, bool quiet)
{
	CInt pid = fork();
	if (!pid)
	{
		if (quiet) dup2(open_file("/dev/null", 1), 2);
		self.try_input(input[:math::min(input.len, MAX_INPUT)]);
		libc::exit(0);
	}
	CInt status;
	waitpid(pid, &status, 0);
	return !status;
}

<* Removes as much as possible from the input that was running when the child died, and saves the rest. *>
fn void Job.reduce(&self)
{
	char[] input = mem::new_array(char, self.shared.length);
	input[..] = self.shared.input[:self.shared.length];
	char[] all = input;
	defer mem::free(all);
	if (self.survives(input, true))
	{
		io::printfn("%s: the last input alone does not fail, so run the seed again", self.target.name);
		return;
	}
	int attempts;
	char[] shorter = mem::new_array(char, input.len);
	defer mem::free(shorter);
	for (sz size = input.len / 2; size > 0; size /= 2)
	{
		for (sz from = 0; from + size <= input.len && attempts < MAX_REDUCTIONS;)
		{
			sz length = input.len - size;
			shorter[:from] = input[:from];
			shorter[from : length - from] = input[from + size..];
			attempts++;
			if (self.survives(shorter[:length], true))
			{
				from += size;
				continue;
			}
			input[:length] = shorter[:length];
			input = input[:length];
		}
	}
	@pool()
	{
		String path = string::tformat("crash-%s-%016x", self.target.name, hash(input));
		file::save(path, input)!!;
		self.survives(input, false);
		io::printfn("%s: failed, %d bytes are in %s", self.target.name, input.len, path);
	};
}

fn ulong hash(char[] data)
{
	ulong value = 0xcbf29ce484222325;
	foreach (c : data) value = (value ^ c) * 0x100000001b3;
	return value;
}

// ---- Random numbers ----

<* SplitMix64: stable across versions of the standard library, so that seeds keep their meaning. *>
struct Random
{
	ulong state;
}

fn ulong Random.next(&self)
{
	self.state += 0x9E3779B97F4A7C15;
	ulong z = self.state;
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
	z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
	return z ^ (z >> 31);
}

<* From 0 up to, but not including, the limit. *>
fn uint Random.below(&self, uint limit) => limit ? (uint)((self.next() >> 32) * limit >> 32) : 0;

fn String Random.pick(&self, String[] options) => options[self.below((uint)options.len)];
