; void bt_blend_rect_sse2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t argb)
; void bt_blend_rect_avx2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t argb)
;
; Composite the constant color 0xAARRGGBB, not premultiplied, over opaque XRGB8888 pixels.
; Contract and exact arithmetic: src/render/reference.c3.
;
;   rdi  first pixel, aligned to 4 bytes
;   rsi  width in pixels         rdx  height in rows
;   rcx  stride in bytes         r8d  argb
;
; Leaf functions: no stack use, no callee-saved registers. Clobber rax, rdi, rdx, r9, r10 and
; xmm0-xmm6/ymm0-ymm6. The AVX2 version may only run after bt::cpu::can_use_avx2() and leaves
; the upper YMM halves clean.
;
; Each channel is widened to 16 bits and computed as
;
;   t      = source * alpha + 128 + destination * (255 - alpha)     (at most 65153)
;   result = (t * 257) >> 16                                        (pmulhuw)
;
; The second line equals (t + (t >> 8)) >> 8, the rounding division by 255 of the reference:
; t * 257 / 65536 = (t + t / 256) / 256, and dropping the fraction of t / 256 before the outer
; floor cannot change the result. `source * alpha + 128` is the same for all pixels.
;
; Unlike a fill, blending a pixel twice is wrong, so the row tail never overlaps.

        default rel

        section .rodata align=32
round_bias:     times 16 dw 128
mul_257:        times 16 dw 257
opaque_alpha:   times 8 dd 0xFF000000

; Functions start on a cache line so that the position of their loops within a line, and with it
; their speed, does not depend on what the linker places in front of them (docs/benchmarks.md).
        section .text align=64

        global bt_blend_rect_sse2:function
        align 64
bt_blend_rect_sse2:
        test    rsi, rsi
        jz      .return
        test    rdx, rdx
        jz      .return

        mov     eax, r8d
        shr     eax, 24                 ; alpha
        mov     r9d, 255
        sub     r9d, eax                ; 255 - alpha

        pxor    xmm2, xmm2
        movd    xmm5, eax
        pshuflw xmm5, xmm5, 0
        punpcklqdq xmm5, xmm5           ; alpha in every word
        movd    xmm1, r9d
        pshuflw xmm1, xmm1, 0
        punpcklqdq xmm1, xmm1           ; 255 - alpha in every word
        movd    xmm0, r8d
        pshufd  xmm0, xmm0, 0
        punpcklbw xmm0, xmm2
        pmullw  xmm0, xmm5
        paddw   xmm0, [round_bias]      ; source * alpha + 128
        movdqa  xmm3, [mul_257]
        movdqa  xmm4, [opaque_alpha]

; Blends the pixels in xmm5. The low variant handles at most two and ignores the upper half.
%macro BLEND_SSE2_LOW 0
        punpcklbw xmm5, xmm2
        pmullw  xmm5, xmm1
        paddw   xmm5, xmm0
        pmulhuw xmm5, xmm3
        packuswb xmm5, xmm5
        por     xmm5, xmm4
%endmacro

.row:
        mov     rax, rdi
        mov     r10, rsi
        sub     r10, 4
        jb      .tail
.quad:
        movdqu  xmm5, [rax]
        movdqa  xmm6, xmm5
        punpcklbw xmm5, xmm2
        punpckhbw xmm6, xmm2
        pmullw  xmm5, xmm1
        pmullw  xmm6, xmm1
        paddw   xmm5, xmm0
        paddw   xmm6, xmm0
        pmulhuw xmm5, xmm3
        pmulhuw xmm6, xmm3
        packuswb xmm5, xmm6
        por     xmm5, xmm4
        movdqu  [rax], xmm5
        add     rax, 16
        sub     r10, 4
        jae     .quad
.tail:                                  ; the low bits of r10 still equal those of the width
        test    r10d, 2
        jz      .last
        movq    xmm5, [rax]
        BLEND_SSE2_LOW
        movq    [rax], xmm5
        add     rax, 8
.last:
        test    r10d, 1
        jz      .next
        movd    xmm5, [rax]
        BLEND_SSE2_LOW
        movd    [rax], xmm5
.next:
        add     rdi, rcx
        dec     rdx
        jnz     .row
.return:
        ret

; Blends the pixels in register 5 of the given width (xmm or ymm), using register 6.
%macro BLEND_AVX2 1
        vpunpckhbw %1 %+ 6, %1 %+ 5, %1 %+ 2
        vpunpcklbw %1 %+ 5, %1 %+ 5, %1 %+ 2
        vpmullw %1 %+ 6, %1 %+ 6, %1 %+ 1
        vpmullw %1 %+ 5, %1 %+ 5, %1 %+ 1
        vpaddw  %1 %+ 6, %1 %+ 6, %1 %+ 0
        vpaddw  %1 %+ 5, %1 %+ 5, %1 %+ 0
        vpmulhuw %1 %+ 6, %1 %+ 6, %1 %+ 3
        vpmulhuw %1 %+ 5, %1 %+ 5, %1 %+ 3
        vpackuswb %1 %+ 5, %1 %+ 5, %1 %+ 6
        vpor    %1 %+ 5, %1 %+ 5, %1 %+ 4
%endmacro

        global bt_blend_rect_avx2:function
        align 64
bt_blend_rect_avx2:
        test    rsi, rsi
        jz      .return
        test    rdx, rdx
        jz      .return

        mov     eax, r8d
        shr     eax, 24                 ; alpha
        mov     r9d, 255
        sub     r9d, eax                ; 255 - alpha

        vpxor   xmm2, xmm2, xmm2
        vmovd   xmm5, eax
        vpbroadcastw ymm5, xmm5
        vmovd   xmm1, r9d
        vpbroadcastw ymm1, xmm1
        vmovd   xmm0, r8d
        vpbroadcastd ymm0, xmm0
        vpunpcklbw ymm0, ymm0, ymm2
        vpmullw ymm0, ymm0, ymm5
        vpaddw  ymm0, ymm0, [round_bias] ; source * alpha + 128
        vmovdqa ymm3, [mul_257]
        vmovdqa ymm4, [opaque_alpha]

.row:
        mov     rax, rdi
        mov     r10, rsi
        sub     r10, 8
        jb      .tail
.octet:
        vmovdqu ymm5, [rax]
        BLEND_AVX2 ymm
        vmovdqu [rax], ymm5
        add     rax, 32
        sub     r10, 8
        jae     .octet
.tail:                                  ; the low bits of r10 still equal those of the width
        test    r10d, 4
        jz      .two
        vmovdqu xmm5, [rax]
        BLEND_AVX2 xmm
        vmovdqu [rax], xmm5
        add     rax, 16
.two:
        test    r10d, 2
        jz      .last
        vmovq   xmm5, [rax]
        BLEND_AVX2 xmm
        vmovq   [rax], xmm5
        add     rax, 8
.last:
        test    r10d, 1
        jz      .next
        vmovd   xmm5, [rax]
        BLEND_AVX2 xmm
        vmovd   [rax], xmm5
.next:
        add     rdi, rcx
        dec     rdx
        jnz     .row
        vzeroupper
.return:
        ret

        section .note.GNU-stack noalloc noexec nowrite progbits
