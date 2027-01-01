/* PS/2 mouse: free-roaming pointer, click-to-focus. */
#include <types.h>
#include <io.h>
#include <idt.h>
#include <fb.h>
#include <vm.h>

static int mx = 512, my = 384, cycle = 0;
static int8_t packet[4];
static int wheel_mode = 0;
static uint8_t buttons = 0;

static void wait_w(void) { for (int i = 0; i < 100000 && (inb(0x64) & 2); i++); }
static void wait_r(void) { for (int i = 0; i < 100000 && !(inb(0x64) & 1); i++); }

static void mouse_write(uint8_t b) {
    wait_w(); outb(0x64, 0xD4);
    wait_w(); outb(0x60, b);
}

static void mouse_irq(void) {
    uint8_t st = inb(0x64);
    if (!(st & 1)) return;
    uint8_t data = inb(0x60);
    if (!(st & 0x20)) return;
    if (cycle == 0 && !(data & 0x08)) return;
    packet[cycle++] = data;
    int expect = wheel_mode ? 4 : 3;
    if (cycle < expect) return;
    cycle = 0;
    int dx = packet[1] - ((packet[0] << 4) & 0x100);
    int dy = -((packet[2] - ((packet[0] << 3) & 0x100)));
    mx += dx; my += dy;
    if (mx < 0) mx = 0; if (my < 0) my = 0;
    if (mx >= fb_width())  mx = fb_width() - 1;
    if (my >= fb_height()) my = fb_height() - 1;
    pointer_move(mx, my);
    uint8_t newb = packet[0] & 0x07;
    if ((newb & 1) && !(buttons & 1)) {
        Vm *vm = vm_at_point(mx, my);
        if (vm) focus_click(vm);
    }
    buttons = newb;
}

void mouse_init(void) {
    uint8_t cfg;
    wait_w(); outb(0x64, 0xA8);
    wait_w(); outb(0x64, 0x20);
    wait_r(); cfg = inb(0x60);
    cfg |= 0x02; cfg &= (uint8_t)~0x20;
    wait_w(); outb(0x64, 0x60);
    wait_w(); outb(0x60, cfg);
    mouse_write(0xF6);
    mouse_write(0xF3); mouse_write(200);
    mouse_write(0xF3); mouse_write(100);
    mouse_write(0xF3); mouse_write(80);
    mouse_write(0xF2);
    wait_r(); (void)inb(0x60);
    wait_r(); wheel_mode = (inb(0x60) == 3);
    mouse_write(0xF4);
    irq_install(12, mouse_irq);
}
