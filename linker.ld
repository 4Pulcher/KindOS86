ENTRY(_start)
SECTIONS
{
    . = 1M;

    .text : ALIGN(4K) {
        KEEP(*(.multiboot))
        *(.text*)
    }

    /* Objective-C class list emitted by clang; collect all name variants */
    .objc_classlist : ALIGN(4) {
        __start_objc_classlist = .;
        KEEP(*(.objc_classlist))
        KEEP(*(__objc_classlist))
        KEEP(*(.data.objc_classlist))
        __stop_objc_classlist = .;
    }

    .rodata : ALIGN(4K) {
        *(.rodata*)
        *(.objc*)    /* selrefs, ivars, data, const, methname, ... (all metadata) */
    }

    .data : ALIGN(4K) {
        __data_start = .;
        *(.data*)
        __data_end = .;
    }

    .bss : ALIGN(4K) {
        __bss_start = .;
        *(COMMON)
        *(.bss*)
        __bss_end = .;
    }

    /DISCARD/ : { *(.eh_frame) *(.comment) *(.note*) }
}
