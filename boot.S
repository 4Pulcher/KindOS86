.set MB_PAGE_ALIGN,   1<<0
.set MB_MEMORY_INFO,  1<<1
.set MB_VIDEO_INFO,   1<<2
.set MB_MAGIC,        0x1BADB002
.set MB_FLAGS, MB_PAGE_ALIGN | MB_MEMORY_INFO | MB_VIDEO_INFO
.set MB_CHECKSUM, -(MB_MAGIC + MB_FLAGS)

.section .multiboot
.align 4
.long MB_MAGIC
.long MB_FLAGS
.long MB_CHECKSUM
.long 1
.long 1024
.long 768
.long 32

.section .bss
.align 16
stack_bottom:
.skip 32768
stack_top:

.section .text
.global _start
_start:
    mov $stack_top, %esp
    push %ebx
    push %eax
    cli
    call kmain
.hang:
    hlt
    jmp .hang
