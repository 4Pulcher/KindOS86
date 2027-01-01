/* ATA PIO driver, primary master, 28-bit LBA. Objective-C class. */
#import <objc.h>
#import <types.h>
#import <io.h>

#import <ata.h>

enum {
    ATA_DATA = 0x1F0, ATA_ERR = 0x1F1, ATA_NSECT = 0x1F2, ATA_LBA0 = 0x1F3,
    ATA_LBA1 = 0x1F4, ATA_LBA2 = 0x1F5, ATA_DEV = 0x1F6, ATA_CMD = 0x1F7,
    ATA_STATUS = 0x1F7, ATA_ALT = 0x3F6,
};
#define ATA_BSY  0x80
#define ATA_DRQ  0x08
#define ATA_ERRF 0x01
#define CMD_READ  0x20
#define CMD_WRITE 0x30

@interface TAtaDrive : Object {
@public
    BOOL present;
    uint32_t sectors;
}
- (id)init;
- (BOOL)readSectors:(uint32_t)lba count:(uint32_t)n buffer:(void *)buf;
- (BOOL)writeSectors:(uint32_t)lba count:(uint32_t)n buffer:(const void *)buf;
@end

static BOOL ata_wait(unsigned timeout) {
    while (timeout--) {
        uint8_t s = inb(ATA_STATUS);
        if (s & ATA_ERRF) return false;
        if (!(s & ATA_BSY) && (s & ATA_DRQ)) return true;
        io_wait();
    }
    return false;
}

@implementation TAtaDrive
- (id)init {
    self = [super init];
    if (self) {
        present = false;
        outb(ATA_DEV, 0xE0);            /* master, LBA */
        io_wait();
        if (!ata_wait(100000)) return self;
        /* identify to confirm presence (minimal) */
        outb(ATA_NSECT, 0); outb(ATA_LBA0, 0); outb(ATA_LBA1, 0); outb(ATA_LBA2, 0);
        outb(ATA_CMD, 0xEC);
        io_wait();
        present = (inb(ATA_STATUS) != 0 && !(inb(ATA_STATUS) & ATA_ERRF));
        sectors = 0;
    }
    return self;
}

- (BOOL)readSectors:(uint32_t)lba count:(uint32_t)n buffer:(void *)buf {
    if (!present) return false;
    outb(ATA_DEV, 0xE0 | ((lba >> 24) & 0x0F));
    outb(ATA_NSECT, (uint8_t)n);
    outb(ATA_LBA0, lba & 0xFF);
    outb(ATA_LBA1, (lba >> 8) & 0xFF);
    outb(ATA_LBA2, (lba >> 16) & 0xFF);
    outb(ATA_CMD, CMD_READ);
    uint16_t *p = buf;
    for (uint32_t s = 0; s < n; s++) {
        if (!ata_wait(500000)) return false;
        for (int i = 0; i < 256; i++) p[s * 256 + i] = inw(ATA_DATA);
    }
    return true;
}

- (BOOL)writeSectors:(uint32_t)lba count:(uint32_t)n buffer:(const void *)buf {
    if (!present) return false;
    outb(ATA_DEV, 0xE0 | ((lba >> 24) & 0x0F));
    outb(ATA_NSECT, (uint8_t)n);
    outb(ATA_LBA0, lba & 0xFF);
    outb(ATA_LBA1, (lba >> 8) & 0xFF);
    outb(ATA_LBA2, (lba >> 16) & 0xFF);
    outb(ATA_CMD, CMD_WRITE);
    const uint16_t *p = buf;
    for (uint32_t s = 0; s < n; s++) {
        if (!ata_wait(500000)) return false;
        for (int i = 0; i < 256; i++) outw(ATA_DATA, p[s * 256 + i]);
    }
    return true;
}
@end

/* C wrappers used by fs.m */
static TAtaDrive *g_drive = NULL;

void ata_init(void) { g_drive = [[TAtaDrive alloc] init]; }
BOOL ata_read(uint32_t lba, uint32_t n, void *buf)  { return [g_drive readSectors:lba count:n buffer:buf]; }
BOOL ata_write(uint32_t lba, uint32_t n, const void *buf) { return [g_drive writeSectors:lba count:n buffer:buf]; }
BOOL ata_present(void) { return g_drive && g_drive->present; }
