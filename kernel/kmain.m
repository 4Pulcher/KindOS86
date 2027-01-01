#import <objc.h>
#import <types.h>
#import <string.h>
#import <io.h>
#import <multiboot.h>
#import <gdt.h>
#import <idt.h>
#import <timer.h>
#import <fb.h>
#import <vm.h>
#import <ata.h>
#import <fs.h>
#import <user.h>

void keyboard_init(void);
void mouse_init(void);

/* VGA text fallback for bring-up errors */
static void vga_fail(const char *msg) {
    volatile uint16_t *vga = (volatile uint16_t *)0xB8000;
    int i = 0;
    while (msg[i]) { vga[i] = (uint8_t)msg[i] | 0x4F00; i++; }
    for (; i < 80 * 25; i++) vga[i] = 0x4F00;
    for (;;) hlt();
}

void kmain(uint32_t magic, uint32_t mbi_addr) {
    if (magic != MB_BOOTLOADER_MAGIC) vga_fail("BAD MULTIBOOT MAGIC");
    multiboot_info_t *mbi = (multiboot_info_t *)mbi_addr;
    if (!(mbi->flags & MBI_FLAG_VBE) || !fb_init((const void *)mbi->vbe_mode_info))
        vga_fail("NO VBE - use GRUB gfxmode 1024x768x32");

    gdt_init();
    idt_init();
    timer_init(100);
    keyboard_init();
    mouse_init();

    objc_runtime_init();   /* ObjC classes live from here on */
    ata_init();
    fs_mount();
    user_init();           /* loads /USERS, creates default admin if absent */

    vm_system_init();
    sti();

    while (1) {
        compositor_paint();
        hlt();
    }
}
