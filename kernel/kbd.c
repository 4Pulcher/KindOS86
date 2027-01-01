/* PS/2 keyboard: Super chords + typing. */
#include <types.h>
#include <io.h>
#include <idt.h>
#include <timer.h>
#include <vm.h>

#define SC_TAB   0x0F
#define SC_ENTER 0x1C
#define SC_BKSP  0x0E
#define SC_LCTRL 0x1D
#define SC_LALT  0x38
#define SC_HOME  0x47
#define SC_END   0x4F
#define SC_DEL   0x53
#define SC_INS   0x52
#define GUI_L    0x5B

static int super_held = 0, ext_prefix = 0, ctrl_held = 0, alt_held = 0;

static const char sc_ascii[128] = {
    0, 27, '1','2','3','4','5','6','7','8','9','0','-','=','\b',
    '\t','q','w','e','r','t','y','u','i','o','p','[',']','\n',
    0, 'a','s','d','f','g','h','j','k','l',';','\'','`',
    0, '\\','z','x','c','v','b','n','m',',','.','/', 0,
    '*', 0, ' ', 0
};

static void chord(int code) {
    switch (code) {
    case SC_TAB:  vm_focus_flip(); break;
    case SC_HOME: { Vm *v = vm_create(); if (v) { layout_new_fullscreen(v); vm_printf(v, "vm> ", 0, 0, 0); } } break;
    case SC_INS:  { Vm *v = vm_create(); if (v) { layout_split_focused(v); vm_printf(v, "vm> ", 0, 0, 0); } } break;
    case SC_END:  { Vm *v = vm_focused(); if (v) { vm_write(v, "\n[exit]\n"); vm_close(v, 0); } } break;
    case SC_DEL:  { Vm *v = vm_focused(); if (v) { vm_write(v, "\n[kill]\n"); vm_close(v, 1); } } break;
    }
}

static void kbd_irq(void) {
    if (!(inb(0x64) & 1)) return;   /* spurious IRQ (key already consumed) */
    uint8_t sc = inb(0x60);
    if (sc == 0xE0) { ext_prefix = 1; return; }
    int release = sc & 0x80;
    uint8_t code = sc & 0x7F;
    if (ext_prefix) {
        ext_prefix = 0;
        if (code == GUI_L) { super_held = !release; return; }
        if (super_held && !release) { chord(code); return; }
        return;
    }
    if (code == SC_LCTRL) { ctrl_held = !release; return; }
    if (code == SC_LALT)  { alt_held  = !release; return; }
    if (release) return;
    if (ctrl_held && alt_held) { chord(code); return; }
    Vm *vm = vm_focused();
    if (!vm) return;
    if (code == SC_ENTER) vm_input_enter(vm);
    else if (code == SC_BKSP) vm_input_backspace(vm);
    else if (code < 128 && sc_ascii[code]) vm_input_char(vm, sc_ascii[code]);
}

/* Blocking single-key read for interactive shell prompts (fs.m: empty).
 * Called from inside the keyboard IRQ: IRQ1 stays in-service at the
 * PIC until the handler returns, so keys typed during the wait queue
 * in the controller and we poll them here. Only make codes with a
 * translation are returned; timeout (30 s) returns 0 = "no". */
int kbd_wait_key(void) {
    uint32_t deadline = timer_ticks() + 3000;   /* 30 s at 100 Hz */
    while ((int32_t)(deadline - timer_ticks()) > 0) {
        if (!(inb(0x64) & 1)) continue;         /* nothing yet */
        uint8_t sc = inb(0x60);
        if (sc == 0xE0) continue;                /* extended prefix: skip pair */
        if (sc & 0x80) continue;                /* release */
        if (sc < 128 && sc_ascii[sc]) return sc_ascii[sc];
    }
    return 0;
}

void keyboard_init(void) {
    irq_install(1, kbd_irq);
    while (inb(0x64) & 1) (void)inb(0x60);
}
