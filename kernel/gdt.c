#include <types.h>
#include <gdt.h>
static struct { uint16_t limit_lo, base_lo; uint8_t base_mid, access, gran, base_hi; }
    gdt[3] = {
        { 0, 0, 0, 0,        0, 0 },
        { 0xFFFF, 0, 0, 0x9A, 0xCF, 0 },
        { 0xFFFF, 0, 0, 0x92, 0xCF, 0 },
    };
static struct { uint16_t limit; uint32_t base; uint16_t sel; }
    __attribute__((packed)) gdtp = { sizeof(gdt) - 1, (uint32_t)gdt, 0x08 };
void gdt_init(void) {
    __asm volatile(
        "lgdt %0\n"
        "mov $0x10, %%ax\n"
        "mov %%ax, %%ds\n mov %%ax, %%es\n mov %%ax, %%ss\n mov %%ax, %%fs\n mov %%ax, %%gs\n"
        "ljmp $0x08, $1f\n1:\n"
        :: "m"(gdtp) : "eax");
}
