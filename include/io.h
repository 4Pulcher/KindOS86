#ifndef KOS_IO_H
#define KOS_IO_H

#include <types.h>

static inline void outb(uint16_t port, uint8_t val) {
    __asm volatile("outb %0,%1"::"a"(val),"Nd"(port));
}
static inline uint8_t inb(uint16_t port) {
    uint8_t v;
    __asm volatile("inb %1,%0":"=a"(v):"Nd"(port));
    return v;
}
static inline void io_wait(void) { outb(0x80, 0); }
static inline void cli(void) { __asm volatile("cli"); }
static inline void sti(void) { __asm volatile("sti"); }
static inline void hlt(void) { __asm volatile("hlt"); }

#endif
