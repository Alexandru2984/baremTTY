<* Bindings for the ABI conformance probe in tests/native/abi_probe.asm. *>
module bt::tests::abi;

const uint VIOLATION_RBX   = 1 << 0;
const uint VIOLATION_YMM   = 1 << 8;

extern fn uint probe(void* function, void* a = null, usz b = 0, usz c = 0, usz d = 0, uint e = 0, void* f = null, usz g = 0) @cname("bt_abi_probe");
extern fn uint observes_ymm() @cname("bt_abi_observes_ymm");
extern fn void bad_rbx() @cname("bt_abi_bad_rbx");
extern fn void dirty_ymm() @cname("bt_abi_dirty_ymm");
