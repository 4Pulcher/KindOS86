/* objc_msgSend for i386, NeXT-style ABI, no cache (strcmp method lookup).
 * cdecl: stack at entry = [ret][self][sel][args...]
 * Method IMPs expect the same layout, so a tail-jmp preserves everything.
 */
.text
.globl objc_msgSend
objc_msgSend:
    pushl   %ebp
    movl    %esp, %ebp
    pushl   %ebx
    pushl   %esi
    pushl   %edi

    movl    8(%ebp), %eax       /* self */
    testl   %eax, %eax
    jz      L_return_nil        /* nil receiver -> nil */

    movl    (%eax), %edx        /* class (self->isa) */
    testl   %edx, %edx
    jz      L_return_nil

L_walk:
    /* class_t 32-bit: isa(0) super(4) cache(8..15) data(16) */
    movl    16(%edx), %esi       /* ro */
    testl   %esi, %esi
    jz      L_super

    /* class_ro_t: flags(0) instanceStart(4) instanceSize(8) ivarLayout(12)
       name(16) baseMethods(20) ... */
    movl    20(%esi), %ebx      /* method list */
    testl   %ebx, %ebx
    jz      L_super

    movl    4(%ebx), %ecx       /* method count */
    testl   %ecx, %ecx
    jz      L_super
    leal    8(%ebx), %edi       /* first method_t { name, types, imp } */

L_method_loop:
    pushl   12(%ebp)            /* selector arg */
    pushl   (%edi)              /* method name */
    call    sel_eq              /* int sel_eq(const char*, const char*) */
    addl    $8, %esp
    testl   %eax, %eax
    jnz     L_found
    addl    $12, %edi
    decl    %ecx
    jnz     L_method_loop

L_super:
    movl    4(%edx), %edx       /* class->super */
    testl   %edx, %edx
    jnz     L_walk

L_return_nil:
    xorl    %eax, %eax
    popl    %edi
    popl    %esi
    popl    %ebx
    popl    %ebp
    ret

L_found:
    movl    8(%edi), %eax       /* IMP */
    popl    %edi
    popl    %esi
    popl    %ebx
    popl    %ebp                /* stack back to [ret][self][sel][args...] */
    jmp     *%eax               /* tail call */
