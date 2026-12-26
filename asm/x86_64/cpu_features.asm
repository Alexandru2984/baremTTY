; uint32_t bt_cpu_features(void)
;
; System V AMD64. No arguments, result in eax. Clobbers rcx, rdx, rsi, rdi; rbx is
; callee-saved and overwritten by CPUID, so it is preserved in rsi.
;
; Reports raw facts and leaves the policy to the caller (src/cpu/cpu.c3):
;   bit 0  CPU implements AVX
;   bit 1  CPU implements AVX2
;   bit 2  OS saves and restores XMM and YMM state (OSXSAVE set and XCR0[2:1] == 11b)

        default rel

FEATURE_AVX       equ 1 << 0
FEATURE_AVX2      equ 1 << 1
FEATURE_YMM_STATE equ 1 << 2

        section .text

        global bt_cpu_features:function
bt_cpu_features:
        mov     rsi, rbx
        xor     edi, edi                ; edi accumulates the result

        xor     eax, eax
        cpuid
        mov     r8d, eax                ; highest supported basic leaf
        cmp     eax, 1
        jb      .done

        mov     eax, 1
        xor     ecx, ecx
        cpuid
        mov     r9d, ecx                ; leaf 1 ecx: bit 27 OSXSAVE, bit 28 AVX

        bt      r9d, 28
        jnc     .check_os
        or      edi, FEATURE_AVX

.check_os:
        bt      r9d, 27                 ; XGETBV raises #UD unless OSXSAVE is set
        jnc     .check_leaf7
        xor     ecx, ecx
        xgetbv
        and     eax, 110b
        cmp     eax, 110b
        jne     .check_leaf7
        or      edi, FEATURE_YMM_STATE

.check_leaf7:
        cmp     r8d, 7
        jb      .done
        mov     eax, 7
        xor     ecx, ecx
        cpuid
        bt      ebx, 5
        jnc     .done
        or      edi, FEATURE_AVX2

.done:
        mov     rbx, rsi
        mov     eax, edi
        ret

        section .note.GNU-stack noalloc noexec nowrite progbits
