<*
 CPU feature detection. The raw CPUID/XGETBV probing is done in
 asm/x86_64/cpu_features.asm; the decision about what may be executed is made here.
*>
module bt::cpu;

<* Feature bits as reported by the assembly probe. *>
const uint FEATURE_AVX       = 1 << 0;
const uint FEATURE_AVX2      = 1 << 1;
const uint FEATURE_YMM_STATE = 1 << 2;

extern fn uint bt_cpu_features() @cname("bt_cpu_features") @private;

fn uint detect() => bt_cpu_features();

<*
 AVX2 needs the instruction set itself, AVX for the VEX encoding, and an operating system
 that preserves the upper halves of the YMM registers across context switches.
*>
fn bool can_use_avx2(uint features)
{
	const uint REQUIRED = FEATURE_AVX | FEATURE_AVX2 | FEATURE_YMM_STATE;
	return features & REQUIRED == REQUIRED;
}
