module bt::tests::cpu @test;
import std::core::test, std::io;
import bt::cpu;

fn void avx2_needs_cpu_and_os_support()
{
	test::eq(cpu::can_use_avx2(0), false);
	test::eq(cpu::can_use_avx2(cpu::FEATURE_AVX2), false);
	test::eq(cpu::can_use_avx2(cpu::FEATURE_AVX | cpu::FEATURE_AVX2), false);
	test::eq(cpu::can_use_avx2(cpu::FEATURE_AVX | cpu::FEATURE_YMM_STATE), false);
	test::eq(cpu::can_use_avx2(cpu::FEATURE_AVX2 | cpu::FEATURE_YMM_STATE), false);
	test::eq(cpu::can_use_avx2(cpu::FEATURE_AVX | cpu::FEATURE_AVX2 | cpu::FEATURE_YMM_STATE), true);
}

<* The kernel derives /proc/cpuinfo from the same CPUID and XCR0 state. *>
fn void detection_matches_kernel()
{
	// procfs reports a size of zero, which std's whole-file helpers rely on: read by line.
	File cpuinfo = file::open("/proc/cpuinfo", "r")!!;
	defer (void)cpuinfo.close();
	bool found_flags;
	bool kernel_avx2;
	while (try line = io::treadline(&cpuinfo))
	{
		if (!line.starts_with("flags")) continue;
		found_flags = true;
		foreach (flag : line.tsplit(" ")) if (flag == "avx2") kernel_avx2 = true;
		break;
	}
	test::eq(found_flags, true);
	test::eq(cpu::can_use_avx2(cpu::detect()), kernel_avx2);
}

fn void detection_is_stable()
{
	uint first = cpu::detect();
	for (int i = 0; i < 100; i++) test::eq(cpu::detect(), first);
}
