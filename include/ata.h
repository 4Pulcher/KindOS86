#ifndef KOS_ATA_H
#define KOS_ATA_H
#include <types.h>
void ata_init(void);
BOOL ata_read(uint32_t lba, uint32_t n, void *buf);
BOOL ata_write(uint32_t lba, uint32_t n, const void *buf);
BOOL ata_present(void);
#endif
