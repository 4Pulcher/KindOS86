#include <types.h>
#include <io.h>
#include <idt.h>
#include <timer.h>
static volatile uint32_t ticks = 0;
static void timer_irq(void) { ticks++; }
uint32_t timer_ticks(void) { return ticks; }
void timer_init(uint32_t hz) {
    irq_install(0, timer_irq);
    uint32_t divisor = 1193182 / hz;
    outb(0x43, 0x36);
    outb(0x40, divisor & 0xFF);
    outb(0x40, (divisor >> 8) & 0xFF);
}
