; uint32_t bt_abi_probe(void *function, void *a, size_t b, size_t c, size_t d, uint32_t e, void *f, size_t g)
;
; Test-only. Calls function(a, b, c, d, e, f, g), the last one on the stack, with sentinels in every callee-saved register and
; garbage in every register the System V AMD64 ABI leaves undefined, then reports violations:
;   bit 0 rbx   bit 1 rbp   bit 2 r12   bit 3 r13   bit 4 r14   bit 5 r15
;   bit 6 rsp   bit 7 direction flag set   bit 8 upper YMM state left dirty

        default rel

%define SENTINEL(n) 0x5AFE0000C0DE0000 + n

        section .bss
saved_rsp: resq 1

        section .text

        global bt_abi_probe:function
bt_abi_probe:
        push    rbp
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        sub     rsp, 24                 ; one argument, and 16-byte alignment for the call

        mov     rax, rdi                ; shift the arguments down by one
        mov     rdi, rsi
        mov     rsi, rdx
        mov     rdx, rcx
        mov     rcx, r8
        mov     r8, 0xBAADF00D00000000  ; the upper half of a uint32_t argument is undefined
        mov     r9d, r9d
        or      r8, r9

        mov     r10, [rsp + 88]
        mov     [rsp], r10
        mov     r9, [rsp + 80]
        mov     r10, 0xBAADF00DBAADF00D
        mov     r11, r10
        mov     rbx, SENTINEL(0)
        mov     rbp, SENTINEL(1)
        mov     r12, SENTINEL(2)
        mov     r13, SENTINEL(3)
        mov     r14, SENTINEL(4)
        mov     r15, SENTINEL(5)
        mov     [saved_rsp], rsp
        call    rax

        xor     esi, esi                ; esi accumulates violations

%macro CHECK 3                          ; register, expected operand, bit
        mov     rax, %2
        cmp     %1, rax
        je      %%ok
        or      esi, 1 << %3
%%ok:
%endmacro
        CHECK   rbx, SENTINEL(0), 0
        CHECK   rbp, SENTINEL(1), 1
        CHECK   r12, SENTINEL(2), 2
        CHECK   r13, SENTINEL(3), 3
        CHECK   r14, SENTINEL(4), 4
        CHECK   r15, SENTINEL(5), 5
        CHECK   rsp, [saved_rsp], 6
        mov     rsp, [saved_rsp]        ; survive a corrupted stack pointer long enough to report it

        pushfq
        pop     rax
        bt      eax, 10
        jnc     .direction_ok
        or      esi, 1 << 7
        cld
.direction_ok:

        call    bt_abi_observes_ymm     ; does not touch esi
        test    eax, eax
        jz      .done
        mov     ecx, 1                  ; XINUSE; bit 2 is set while any upper YMM half is live
        xgetbv
        bt      eax, 2
        jnc     .done
        or      esi, 1 << 8

.done:
        mov     eax, esi
        add     rsp, 24
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        pop     rbp
        ret

; uint32_t bt_abi_observes_ymm(void): whether XGETBV can report the XINUSE bitmap, without which
; a dirty upper YMM half goes unnoticed. Some CPUs with AVX2 and Valgrind cannot.
        global bt_abi_observes_ymm:function
bt_abi_observes_ymm:
        mov     r8, rbx
        xor     r9d, r9d
        mov     eax, 1
        xor     ecx, ecx
        cpuid
        bt      ecx, 27                 ; OSXSAVE
        jnc     .return
        xor     eax, eax
        cpuid
        cmp     eax, 0Dh
        jb      .return
        mov     eax, 0Dh
        mov     ecx, 1
        cpuid
        bt      eax, 2                  ; XGETBV with ecx = 1 is supported
        jnc     .return
        mov     r9d, 1
.return:
        mov     eax, r9d
        mov     rbx, r8
        ret

; Deliberately broken callees that prove the probe detects violations.
        global bt_abi_bad_rbx:function
bt_abi_bad_rbx:
        inc     rbx
        ret

        global bt_abi_dirty_ymm:function
bt_abi_dirty_ymm:
        vpcmpeqd ymm0, ymm0, ymm0
        ret

        section .note.GNU-stack noalloc noexec nowrite progbits
