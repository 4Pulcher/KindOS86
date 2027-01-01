#ifndef MULTIBOOT_H
#define MULTIBOOT_H

#include <types.h>

#define MB_BOOTLOADER_MAGIC 0x2BADB002
#define MBI_FLAG_VBE       (1 << 12)

typedef struct {
    uint32_t flags;
    uint32_t mem_lower, mem_upper;
    uint32_t boot_device;
    uint32_t cmdline;
    uint32_t mods_count, mods_addr;
    uint32_t syms[4];
    uint32_t mmap_length, mmap_addr;
    uint32_t drives_length, drives_addr;
    uint32_t config_table;
    uint32_t boot_loader_name;
    uint32_t apm_table;
    uint32_t vbe_control_info;
    uint32_t vbe_mode_info;
    uint16_t vbe_mode;
    uint16_t vbe_interface_seg, vbe_interface_off, vbe_interface_len;
} multiboot_info_t;

typedef struct {
    uint16_t attributes;
    uint8_t  win_a, win_b;
    uint16_t granularity, win_size, seg_a, seg_b;
    uint32_t win_func;
    uint16_t pitch;
    uint16_t x_res, y_res;
    uint8_t  char_w, char_h, planes, bpp, banks;
    uint8_t  memory_model, bank_size, image_pages, rsvd0;
    uint8_t  r_mask, r_pos, g_mask, g_pos, b_mask, b_pos;
    uint8_t  rsvd_mask, rsvd_pos;
    uint8_t  direct_color_info[6];
    uint32_t phys_base;
    uint8_t  reserved[212];
} vbe_mode_info_t;

#endif
