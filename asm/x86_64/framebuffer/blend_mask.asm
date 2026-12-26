; void bt_blend_mask_sse2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t rgb,
;                         const uint8_t *mask, size_t mask_stride)
; void bt_blend_mask_avx2(...)
;
; Composite the color 0xRRGGBB over opaque XRGB8888 pixels through a mask with one byte per pixel.
; This draws the letters. Contract and exact arithmetic: src/render/reference.c3.
;
;   rdi  first pixel, aligned to 4 bytes
;   rsi  width in pixels         rdx  height in rows
;   rcx  stride in bytes         r8d  rgb
;   r9   first byte of the mask  [rsp + 8]  bytes from one row of the mask to the next
;
; Leaf functions: no stack use beyond the argument, no callee-saved registers. Clobber rax, rdi, rdx,
; r8-r11 and xmm0-xmm12/ymm0-ymm12. The AVX2 version may only run after bt::cpu::can_use_avx2() and
; leaves the upper YMM halves clean.
;
; Each channel is computed in 16 bits, exactly like in blend_rect.asm but with an alpha of its own for
; every pixel:
;
;   t      = source * alpha + destination * (255 - alpha) + 128     (at most 65153)
;   result = (t * 257) >> 16                                        (pmulhuw)
;
; Letters are 8 to 20 pixels wide, so most time is spent on row ends. They take steps of 4, 2 and 1
; pixels, because blending a pixel twice is wrong and nothing outside of the mask may be read. There
; is no shortcut for empty parts of the mask: at the edges of letters such a branch is
; mispredicted so often that it costs more than it saves.

        default rel

        section .rodata align=32
round_bias:     times 16 dw 128
mul_257:        times 16 dw 257
words_255:      times 16 dw 255
opaque_alpha:   times 8 dd 0xFF000000
; Repeats each of eight bytes four times. Both lanes hold a copy of all eight.
spread:         db 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3
                db 4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7

        section .text align=64

; Common registers of both versions:
;   0  source in words     1  round_bias    2  zero    3  mul_257    4  opaque_alpha   12  words_255
;   5  destination         7  alpha, four equal bytes for each pixel, the result is in 5
;   rax  pixels   r8  mask   r10  pixels left, minus the step of the main loop

; Blends up to two pixels and ignores the upper half.
%macro BLEND_SSE2_LOW 0
        punpcklbw xmm7, xmm2
        punpcklbw xmm5, xmm2
        movdqa  xmm6, xmm7
        pxor    xmm6, xmm12             ; 255 - alpha
        pmullw  xmm7, xmm0
        pmullw  xmm5, xmm6
        paddw   xmm5, xmm7
        paddw   xmm5, xmm1
        pmulhuw xmm5, xmm3
        packuswb xmm5, xmm5
        por     xmm5, xmm4
%endmacro

        global bt_blend_mask_sse2:function
        align 64
bt_blend_mask_sse2:
        test    rsi, rsi
        jz      .return
        test    rdx, rdx
        jz      .return

        mov     r11, [rsp + 8]
        pxor    xmm2, xmm2
        movd    xmm0, r8d
        pshufd  xmm0, xmm0, 0
        punpcklbw xmm0, xmm2
        movdqa  xmm1, [round_bias]
        movdqa  xmm3, [mul_257]
        movdqa  xmm4, [opaque_alpha]
        movdqa  xmm12, [words_255]

.row:
        mov     rax, rdi
        mov     r8, r9
        mov     r10, rsi
        sub     r10, 4
        jb      .tail
.quad:
        movd    xmm7, [r8]
        punpcklbw xmm7, xmm7
        punpcklwd xmm7, xmm7
        movdqu  xmm5, [rax]
        movdqa  xmm8, xmm7
        movdqa  xmm9, xmm5
        punpcklbw xmm7, xmm2            ; alpha of the first two pixels
        punpckhbw xmm8, xmm2            ; and of the others
        punpcklbw xmm5, xmm2
        punpckhbw xmm9, xmm2
        movdqa  xmm6, xmm7
        movdqa  xmm10, xmm8
        pxor    xmm6, xmm12
        pxor    xmm10, xmm12
        pmullw  xmm7, xmm0
        pmullw  xmm8, xmm0
        pmullw  xmm5, xmm6
        pmullw  xmm9, xmm10
        paddw   xmm5, xmm7
        paddw   xmm9, xmm8
        paddw   xmm5, xmm1
        paddw   xmm9, xmm1
        pmulhuw xmm5, xmm3
        pmulhuw xmm9, xmm3
        packuswb xmm5, xmm9
        por     xmm5, xmm4
        movdqu  [rax], xmm5
        add     rax, 16
        add     r8, 4
        sub     r10, 4
        jae     .quad
.tail:                                  ; the low bits of r10 still equal those of the width
        test    r10d, 2
        jz      .last
        pxor    xmm7, xmm7
        pinsrw  xmm7, [r8], 0
        punpcklbw xmm7, xmm7
        punpcklwd xmm7, xmm7
        movq    xmm5, [rax]
        BLEND_SSE2_LOW
        movq    [rax], xmm5
        add     rax, 8
        add     r8, 2
.last:
        test    r10d, 1
        jz      .next
        movzx   r8d, byte [r8]
        movd    xmm7, r8d
        punpcklbw xmm7, xmm7
        punpcklwd xmm7, xmm7
        movd    xmm5, [rax]
        BLEND_SSE2_LOW
        movd    [rax], xmm5
.next:
        add     rdi, rcx
        add     r9, r11
        dec     rdx
        jnz     .row
.return:
        ret

; Blends the pixels in register 5 of the given width (xmm or ymm).
%macro BLEND_AVX2 1
        vpunpckhbw %1 %+ 8, %1 %+ 7, %1 %+ 2
        vpunpcklbw %1 %+ 7, %1 %+ 7, %1 %+ 2
        vpunpckhbw %1 %+ 9, %1 %+ 5, %1 %+ 2
        vpunpcklbw %1 %+ 5, %1 %+ 5, %1 %+ 2
        vpxor   %1 %+ 10, %1 %+ 8, %1 %+ 12
        vpxor   %1 %+ 6, %1 %+ 7, %1 %+ 12
        vpmullw %1 %+ 8, %1 %+ 8, %1 %+ 0
        vpmullw %1 %+ 7, %1 %+ 7, %1 %+ 0
        vpmullw %1 %+ 9, %1 %+ 9, %1 %+ 10
        vpmullw %1 %+ 5, %1 %+ 5, %1 %+ 6
        vpaddw  %1 %+ 9, %1 %+ 9, %1 %+ 8
        vpaddw  %1 %+ 5, %1 %+ 5, %1 %+ 7
        vpaddw  %1 %+ 9, %1 %+ 9, %1 %+ 1
        vpaddw  %1 %+ 5, %1 %+ 5, %1 %+ 1
        vpmulhuw %1 %+ 9, %1 %+ 9, %1 %+ 3
        vpmulhuw %1 %+ 5, %1 %+ 5, %1 %+ 3
        vpackuswb %1 %+ 5, %1 %+ 5, %1 %+ 9
        vpor    %1 %+ 5, %1 %+ 5, %1 %+ 4
%endmacro

; The same for up to two pixels.
%macro BLEND_AVX2_LOW 0
        vpunpcklbw xmm7, xmm7, xmm2
        vpunpcklbw xmm5, xmm5, xmm2
        vpxor   xmm6, xmm7, xmm12
        vpmullw xmm7, xmm7, xmm0
        vpmullw xmm5, xmm5, xmm6
        vpaddw  xmm5, xmm5, xmm7
        vpaddw  xmm5, xmm5, xmm1
        vpmulhuw xmm5, xmm5, xmm3
        vpackuswb xmm5, xmm5, xmm5
        vpor    xmm5, xmm5, xmm4
%endmacro

        global bt_blend_mask_avx2:function
        align 64
bt_blend_mask_avx2:
        test    rsi, rsi
        jz      .return
        test    rdx, rdx
        jz      .return

        mov     r11, [rsp + 8]
        vpxor   xmm2, xmm2, xmm2
        vmovd   xmm0, r8d
        vpbroadcastd ymm0, xmm0
        vpunpcklbw ymm0, ymm0, ymm2
        vmovdqa ymm1, [round_bias]
        vmovdqa ymm3, [mul_257]
        vmovdqa ymm4, [opaque_alpha]
        vmovdqa ymm11, [spread]
        vmovdqa ymm12, [words_255]

.row:
        mov     rax, rdi
        mov     r8, r9
        mov     r10, rsi
        sub     r10, 8
        jb      .tail
.octet:
        vpbroadcastq ymm7, [r8]
        vpshufb ymm7, ymm7, ymm11
        vmovdqu ymm5, [rax]
        BLEND_AVX2 ymm
        vmovdqu [rax], ymm5
        add     rax, 32
        add     r8, 8
        sub     r10, 8
        jae     .octet
.tail:                                  ; the low bits of r10 still equal those of the width
        test    r10d, 4
        jz      .two
        vmovd   xmm7, [r8]
        vpshufb xmm7, xmm7, xmm11
        vmovdqu xmm5, [rax]
        BLEND_AVX2 xmm
        vmovdqu [rax], xmm5
        add     rax, 16
        add     r8, 4
.two:
        test    r10d, 2
        jz      .last
        vpinsrw xmm7, xmm2, [r8], 0
        vpshufb xmm7, xmm7, xmm11
        vmovq   xmm5, [rax]
        BLEND_AVX2_LOW
        vmovq   [rax], xmm5
        add     rax, 8
        add     r8, 2
.last:
        test    r10d, 1
        jz      .next
        vpinsrb xmm7, xmm2, [r8], 0
        vpshufb xmm7, xmm7, xmm11
        vmovd   xmm5, [rax]
        BLEND_AVX2_LOW
        vmovd   [rax], xmm5
.next:
        add     rdi, rcx
        add     r9, r11
        dec     rdx
        jnz     .row
        vzeroupper
.return:
        ret

        section .note.GNU-stack noalloc noexec nowrite progbits
