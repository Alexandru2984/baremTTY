<*
 Selection of the pixel kernel implementation.

 The assembly entry points are private to this module. The only way to reach them is a
 KernelSet returned by kernels_for(), which checks the CPU first.
*>
module bt::gfx;
import bt::cpu;

<* See src/render/reference.c3 for the contract every kernel has to fulfil. *>
alias RectKernel = fn void(uint* pixels, usz width, usz height, usz stride, uint color);

<* Blends through a mask, see reference_blend_mask(). *>
alias MaskKernel = fn void(uint* pixels, usz width, usz height, usz stride, uint rgb, char* mask, usz mask_stride);

struct KernelSet
{
	String name;
	RectKernel fill_rect;
	RectKernel blend_rect;
	MaskKernel blend_mask;
}

enum CpuPath : (String label)
{
	<* Portable C3, the reference for all others. *>
	C3 { "c3" },
	<* SSE2 is part of the x86-64 baseline. *>
	SSE2 { "sse2" },
	AVX2 { "avx2" },
}

excuse UNSUPPORTED_CPU_PATH;

extern fn void bt_fill_rect_sse2(uint* pixels, usz width, usz height, usz stride, uint color) @cname("bt_fill_rect_sse2") @private;
extern fn void bt_fill_rect_avx2(uint* pixels, usz width, usz height, usz stride, uint color) @cname("bt_fill_rect_avx2") @private;
extern fn void bt_blend_rect_sse2(uint* pixels, usz width, usz height, usz stride, uint argb) @cname("bt_blend_rect_sse2") @private;
extern fn void bt_blend_rect_avx2(uint* pixels, usz width, usz height, usz stride, uint argb) @cname("bt_blend_rect_avx2") @private;
extern fn void bt_blend_mask_sse2(uint* pixels, usz width, usz height, usz stride, uint rgb, char* mask, usz mask_stride) @cname("bt_blend_mask_sse2") @private;
extern fn void bt_blend_mask_avx2(uint* pixels, usz width, usz height, usz stride, uint rgb, char* mask, usz mask_stride) @cname("bt_blend_mask_avx2") @private;

fn CpuPath best_path(uint cpu_features)
{
	return cpu::can_use_avx2(cpu_features) ? CpuPath.AVX2 : CpuPath.SSE2;
}

<* @return? UNSUPPORTED_CPU_PATH : "This CPU or operating system cannot execute the path" *>
fn KernelSet? kernels_for(CpuPath path, uint cpu_features)
{
	switch (path)
	{
		case C3:
			return { path.label, &reference_fill_rect, &reference_blend_rect, &reference_blend_mask };
		case SSE2:
			return { path.label, &bt_fill_rect_sse2, &bt_blend_rect_sse2, &bt_blend_mask_sse2 };
		case AVX2:
			if (!cpu::can_use_avx2(cpu_features)) return UNSUPPORTED_CPU_PATH~;
			return { path.label, &bt_fill_rect_avx2, &bt_blend_rect_avx2, &bt_blend_mask_avx2 };
	}
}
