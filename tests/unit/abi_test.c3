module bt::tests::abi_test @test;
import std::io, std::core::test;
import bt::cpu @public;
import bt::tests::abi;

fn void probe_detects_violations()
{
	test::eq(abi::probe(&abi::bad_rbx), abi::VIOLATION_RBX);
	if (!cpu::can_use_avx2(cpu::detect()) || !abi::observes_ymm())
	{
		io::eprintn("SKIPPED: this machine cannot show whether upper YMM halves are clean");
		return;
	}
	test::eq(abi::probe(&abi::dirty_ymm), abi::VIOLATION_YMM);
}

fn void cpu_probe_conforms()
{
	test::eq(abi::probe(&cpu::bt_cpu_features), 0U);
}
