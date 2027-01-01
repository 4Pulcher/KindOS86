/* objc_msgSend for i386, NeXT-style ABI, no cache (strcmp method lookup).
 * Handles two method-list flavors a given clang may emit:
 *   classic:  method_t { const char *name; const char *types; void *imp; }
 *   relative: flagged by bit 31 of entsizeAndFlags; each field is an
 *             int32 offset relative to the field's own address
 *             (name = *(int32*)ent + ent, imp = *(int32*)(ent+8) + ent+8).
 * Entry stride always comes from the low 16 bits of entsizeAndFlags.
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

    movl    (%ebx), %eax        /* entsizeAndFlags */
    andl    $0x0000FFFF, %eax
    jz      L_super             /* entsize 0: unusable list */
    pushl   %eax                /* entry stride */
    leal    8(%ebx), %edi       /* first method_t */

L_method_loop:
    movl    (%ebx), %eax        /* entsizeAndFlags */
    testl   $0x80000000, %eax   /* relative-list flag */
    jnz     L_rel_name

    pushl   12(%ebp)            /* selector arg */
    pushl   (%edi)              /* method name (absolute pointer) */
    call    sel_eq              /* int sel_eq(const char*, const char*) */
    addl    $8, %esp
    testl   %eax, %eax
    jnz     L_found
    jmp     L_next

L_rel_name:
    movl    (%edi), %eax        /* int32 offset relative to the name field */
    leal    (%edi,%eax), %eax
    pushl   12(%ebp)            /* selector arg */
    pushl   %eax                /* method name (computed) */
    call    sel_eq
    addl    $8, %esp
    testl   %eax, %eax
    jnz     L_found_rel

L_next:
    movl    (%ebx), %eax
    andl    $0x0000FFFF, %eax
    addl    %eax, %edi
    decl    %ecx
    jnz     L_method_loop
    popl    %eax                /* drop stride */
    jmp     L_super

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
    movl    8(%edi), %eax       /* IMP (absolute) */
    jmp     L_tail
L_found_rel:
    movl    8(%edi), %eax       /* int32 offset relative to the imp field */
    leal    8(%edi,%eax), %eax
L_tail:
    popl    %ecx                /* drop stride */
    popl    %edi
    popl    %esi
    popl    %ebx
    popl    %ebp                /* stack back to [ret][self][sel][args...] */
    jmp     *%eax               /* tail call */
