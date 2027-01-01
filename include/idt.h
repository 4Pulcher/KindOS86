#ifndef KOS_IDT_H
#define KOS_IDT_H

#include <types.h>

#define IRQ0  32
#define IRQ1  33
#define IRQ12 44

typedef void (*irq_handler_t)(void);
void idt_init(void);
void irq_install(int irq, irq_handler_t h);

#endif
