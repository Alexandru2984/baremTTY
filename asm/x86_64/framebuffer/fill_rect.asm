; void bt_fill_rect_sse2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t color)
; void bt_fill_rect_avx2(uint32_t *pixels, size_t width, size_t height, size_t stride, uint32_t color)
;
; Store `color` into width x height pixels. Contract: src/render/reference.c3.
;
;   rdi  first pixel, aligned to 4 bytes
;   rsi  width in pixels         rdx  height in rows
;   rcx  stride in bytes         r8d  color, stored unmodified
;
; Leaf functions: no stack use, no callee-saved registers. Clobber rax, rdi, rdx, r9-r11 and
; xmm0/ymm0. The AVX2 version may only run after bt::cpu::can_use_avx2() and leaves the upper
; YMM halves clean.
;
; Rows of at least one vector start and end with an unaligned store. The two may overlap the
; aligned stores between them, which is harmless because every pixel gets the same value. That
; way no scalar tail loop is needed. Narrower rows are split into 4, 2 and 1 pixels.

        default rel

; Functions start on a cache line so that the position of their loops within a line, and with it
; their speed, does not depend on what the linker places in front of them (docs/benchmarks.md).
        section .text align=64

; %1 vector size in bytes, %2 vector register,
; %3 aligned store, %4 unaligned store, %5 movq, %6 movd, %7 unaligned 16-byte store
%macro FILL_BODY 7
        test    rsi, rsi
        jz      .return
        test    rdx, rdx
        jz      .return

        lea     r9, [rsi * 4]           ; bytes per row
        cmp     r9, %1
        jb      .narrow_row

        align 64                        ; small rectangles spend their time in the whole row loop
.row:
        lea     r10, [rdi + r9 - %1]    ; the last vector of the row
        lea     r11, [r10 - 3 * %1]     ; last start of a group of four vectors
        %4      [rdi], %2
        lea     rax, [rdi + %1]
        and     rax, -%1                ; first aligned address not covered by the head
        cmp     rax, r11
        ja      .single
.quad:
        %3      [rax], %2
        %3      [rax + %1], %2
        %3      [rax + 2 * %1], %2
        %3      [rax + 3 * %1], %2
        add     rax, 4 * %1
        cmp     rax, r11
        jbe     .quad
.single:
        cmp     rax, r10
        jae     .tail
        %3      [rax], %2
        add     rax, %1
        jmp     .single
.tail:
        %4      [r10], %2
        add     rdi, rcx
        dec     rdx
        jnz     .row
        jmp     .return

.narrow_row:
        mov     rax, rdi
        test    esi, 4                  ; never taken by SSE2, where 4 pixels are a full vector
        jz      .two
        %7      [rax], xmm0
        add     rax, 16
.two:
        test    esi, 2
        jz      .one
        %5      [rax], xmm0
        add     rax, 8
.one:
        test    esi, 1
        jz      .next_narrow
        %6      [rax], xmm0
.next_narrow:
        add     rdi, rcx
        dec     rdx
        jnz     .narrow_row
.return:
%endmacro

        global bt_fill_rect_sse2:function
        align 64
bt_fill_rect_sse2:
        movd    xmm0, r8d
        pshufd  xmm0, xmm0, 0
        FILL_BODY 16, xmm0, movdqa, movdqu, movq, movd, movdqu
        ret

        global bt_fill_rect_avx2:function
        align 64
bt_fill_rect_avx2:
        vmovd   xmm0, r8d
        vpbroadcastd ymm0, xmm0
        FILL_BODY 32, ymm0, vmovdqa, vmovdqu, vmovq, vmovd, vmovdqu
        vzeroupper
        ret

        section .note.GNU-stack noalloc noexec nowrite progbits
