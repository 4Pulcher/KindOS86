#ifndef KOS_FS_H
#define KOS_FS_H
/* KOS on-disk format (frozen spec)
 *
 * Disk layout (512-byte sectors; 1 block = 8 sectors = 4096 bytes):
 *   sector 0..          kernel image (plain, needed to boot)
 *   sector 1            superblock
 *   bitmap_lba           free-space bitmap, 1 bit per block
 *   root_lba             root directory listing
 *
 * Directory listing block (4KB): 254 entries of 16 bytes,
 *   slot info at 4064: count (u16), chain_next_lba (u32).
 *   Entries kept sorted by name -> binary-searchable; 255th "slot" = chain.
 *
 * File block (4KB): 1KB header + 3KB inline data (first/only extent).
 *   Larger files chain through the extent list in the header.
 *   First block is ANCHORED (defrag never moves it; links point at it).
 */
#include <types.h>

#define FS_BLOCK_SECT   8
#define FS_BLOCK_SIZE   4096
#define FS_SUPER_LBA    1

#define FS_MAGIC_SUPER  0x4B4F5342u   /* "KOSB" */
#define FS_MAGIC_FILE   0x4B4F5346u   /* "KOSF" */
#define FS_VERSION      2

#define DIRENT_FREE 0
#define DIRENT_FILE 1
#define DIRENT_DIR  2

#define FS_MAX_EXTENTS 120
#define FS_INLINE_DATA 3072

typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t block_count;      /* total 4KB blocks on disk */
    uint32_t bitmap_lba;      /* sector LBA of bitmap start */
    uint32_t root_lba;        /* sector LBA of root dir first block */
    uint32_t free_blocks;
} superblock_t;                /* fits in sector 1 */

typedef struct {
    char     name[8];          /* 8.0 names */
    uint8_t  type;             /* DIRENT_* */
    uint8_t  flags;
    uint32_t lba;              /* first-block sector LBA */
    uint16_t pad;
} dir_entry_t;                 /* 16 bytes, 254 per listing block */

typedef struct {
    dir_entry_t entries[254];  /* 0..253; sorted by name */
    uint16_t    count;
    uint16_t    pad;
    uint32_t    chain_next_lba; /* 0 = end: the 255th slot */
    uint8_t     reserved[24];  /* pad to 4096 */
} dir_block_t;

typedef struct {
    uint32_t lba;              /* sector LBA of extent start */
    uint32_t blocks;           /* length in 4KB blocks */
} extent_t;

typedef struct {
    uint32_t magic;            /* FS_MAGIC_FILE; zeroed by destroy -> dangling */
    uint32_t version;
    uint32_t link_count;
    uint32_t length;           /* bytes */
    uint32_t flags;            /* bit0: encrypted (TODO) */
    uint32_t created;
    uint32_t modified;
    uint32_t extent_count;
    extent_t  extents[FS_MAX_EXTENTS];
    uint8_t   reserved[1024 - 32 - FS_MAX_EXTENTS * 8]; /* pad header to 1KB */
} file_header_t;               /* header occupies block[0..1024]; data at 1024.. */

void fs_mount(void);           /* init + autoformat if blank disk */

/* public FS file API (implemented in fs.m; used by user.m and later apps) */
int  fs_file_read(const char *path, uint8_t *buf, uint32_t bufsz);   /* bytes or -1 */
BOOL fs_file_write(const char *path, const char *data, uint32_t len); /* create/overwrite */
#endif
