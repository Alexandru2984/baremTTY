<* Selection of the pixel kernel implementation. *>
module bt::gfx;

<* See src/render/reference.c3 for the contract every kernel has to fulfil. *>
alias RectKernel = fn void(uint* pixels, usz width, usz height, usz stride, uint color);

struct KernelSet
{
	String name;
	RectKernel fill_rect;
	RectKernel blend_rect;
}

const KernelSet REFERENCE_KERNELS = {
	.name = "c3",
	.fill_rect = &reference_fill_rect,
	.blend_rect = &reference_blend_rect,
};
