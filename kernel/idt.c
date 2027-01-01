/* IDT + PIC remap + dispatch. */
#include <types.h>
#include <io.h>
#include <idt.h>

struct idt_entry { uint16_t base_lo, sel; uint8_t zero, flags; uint16_t base_hi; }
    __attribute__((packed));
struct idt_ptr { uint16_t limit; uint32_t base; } __attribute__((packed));

static struct idt_entry idt[48];
static struct idt_ptr    idtp = { sizeof(idt) - 1, (uint32_t)idt };
static irq_handler_t     handlers[48];

void isr_dispatch(uint32_t vec) {
    if (vec < 48 && handlers[vec]) handlers[vec]();
    if (vec >= 40 && vec != 39) outb(0xA0, 0x20);
    if (vec >= 32) outb(0x20, 0x20);
}

void irq_install(int irq, irq_handler_t h) { handlers[32 + irq] = h; }

extern void stub_0(void),  stub_1(void),  stub_2(void),  stub_3(void),  stub_4(void),
            stub_5(void),  stub_6(void),  stub_7(void),  stub_8(void),  stub_9(void),
            stub_10(void), stub_11(void), stub_12(void), stub_13(void), stub_14(void),
            stub_15(void), stub_16(void), stub_17(void), stub_18(void), stub_19(void),
            stub_20(void), stub_21(void), stub_22(void), stub_23(void), stub_24(void),
            stub_25(void), stub_26(void), stub_27(void), stub_28(void), stub_29(void),
            stub_30(void), stub_31(void), stub_32(void), stub_33(void), stub_34(void),
            stub_35(void), stub_36(void), stub_37(void), stub_38(void), stub_39(void),
            stub_40(void), stub_41(void), stub_42(void), stub_43(void), stub_44(void),
            stub_45(void), stub_46(void), stub_47(void);

static void (*const stubs[48])(void) = {
    stub_0, stub_1, stub_2, stub_3, stub_4, stub_5, stub_6, stub_7,
    stub_8, stub_9, stub_10, stub_11, stub_12, stub_13, stub_14, stub_15,
    stub_16, stub_17, stub_18, stub_19, stub_20, stub_21, stub_22, stub_23,
    stub_24, stub_25, stub_26, stub_27, stub_28, stub_29, stub_30, stub_31,
    stub_32, stub_33, stub_34, stub_35, stub_36, stub_37, stub_38, stub_39,
    stub_40, stub_41, stub_42, stub_43, stub_44, stub_45, stub_46, stub_47
};

static void idt_set(int n, uint32_t handler) {
    idt[n].base_lo = handler & 0xFFFF;
    idt[n].sel = 0x08; idt[n].zero = 0; idt[n].flags = 0x8E;
    idt[n].base_hi = handler >> 16;
}

static void pic_remap(void) {
    outb(0x20, 0x11); io_wait(); outb(0xA0, 0x11); io_wait();
    outb(0x21, 0x20); io_wait(); outb(0xA1, 0x28); io_wait();
    outb(0x21, 0x04); io_wait(); outb(0xA1, 0x02); io_wait();
    outb(0x21, 0x01); io_wait(); outb(0xA1, 0x01); io_wait();
    outb(0x21, 0x00); outb(0xA1, 0x00);
}

void idt_init(void) {
    for (int i = 0; i < 48; i++) idt_set(i, (uint32_t)stubs[i]);
    pic_remap();
    __asm volatile("lidt %0" :: "m"(idtp));
}
