#ifndef KOS_FS_H
#define KOS_FS_H
/* KOS on-disk format v4 (+ MIME)
 *
 * Disk layout (512-byte sectors; 1 block = 8 sectors = 4096 bytes):
 *   sector 1            superblock
 *   bitmap_lba           free-space bitmap, 1 bit per block
 *   root_lba             root directory listing
 *
 * Directory listing block (4KB):
 *   bytes 0..4079: packed entries, sorted by name:
 *     [u8 name_len 0..255][u8 type][u8 flags][u8 pad][u32 lba][name bytes]
 *     entry size = 8 + name_len; at most 128 entries / block; chain on full.
 *   info at 4080: count (u16); chain_next_lba (u32 at 4084); pad to 4096.
 *
 * Names: filename length is an 8-bit field, 0..255 bytes (not padded).
 * Command strings (shell line) are 32-bit-length strings: the length
 * field is a u32 (buffer currently bounded at 8 KB until VM grows).
 * '.' path grammar: leading '.' anchors at root, '.' separates
 * components: ".apps.Tetris" = root/apps/Tetris. Hidden (system) entries
 * carry flags bit0; typed by plain name (".trash" = root/trash),
 * invisible to ls unless "ls -a". '/' sum-up operator: TODO.
 * Each user gets a home ".name" (hidden dir at root) containing
 * libraries/apps/binaries.
 *
 * Files carry an internal MIME type (detected on save, shown by
 * ls/read): magic bytes first, then a printable-text heuristic.
 *
 * File block (4KB): 1KB header + 3KB inline data (first/only extent).
 *   Larger files chain through the extent list in the header.
 *   First block is ANCHORED (defrag never moves it; links point at it).
 *   Header: mime (u32) lives at byte 992 (carved from reserved space,
 *   all other on-disk offsets unchanged).
 */
#include <types.h>

#define FS_BLOCK_SECT   8
#define FS_BLOCK_SIZE   4096
#define FS_SUPER_LBA    1

#define FS_MAGIC_SUPER  0x4B4F5342u   /* "KOSB" */
#define FS_MAGIC_FILE   0x4B4F5346u   /* "KOSF" */
#define FS_VERSION      4

#define FS_NAME_MAX     255           /* filename length: 8-bit field, 0..255 */
#define FS_DIR_MAX_ENTS 128           /* entries per listing block */

#define FS_CMD_MAX      8192          /* command string buffer (u32 length) */

#define DIRENT_FREE 0
#define DIRENT_FILE 1
#define DIRENT_DIR  2

#define DIRENT_HIDDEN   0x01          /* flags bit0: system/hidden entry */

/* internal MIME codes (fs_mime_name() maps them to type strings) */
#define MIME_UNKNOWN 0
#define MIME_TEXT    1                /* text/plain */
#define MIME_C       2                /* text/x-c */
#define MIME_OBJC    3                /* text/x-objc */
#define MIME_ELF     4                /* application/x-elf */
#define MIME_PNG     5                /* image/png */
#define MIME_JPEG    6                /* image/jpeg */
#define MIME_BMP     7                /* image/bmp */
#define MIME_WAV     8                /* audio/wav */
#define MIME_ZIP     9                /* application/zip */
#define MIME_TAR     10               /* application/x-tar */
#define MIME_BIN     11               /* application/octet-stream */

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
    uint32_t  mime;            /* MIME_* code; byte offset 992 in the block */
    uint8_t   reserved[1024 - 32 - FS_MAX_EXTENTS * 8 - 4]; /* pad to 1KB */
} file_header_t;               /* header occupies block[0..1024]; data at 1024.. */

void fs_mount(void);           /* init + autoformat if blank disk */

/* public FS file API (implemented in fs.m; used by user.m and later apps) */
int  fs_file_read(const char *path, uint8_t *buf, uint32_t bufsz);   /* bytes or -1 */
BOOL fs_file_write(const char *path, const char *data, uint32_t len); /* create/overwrite */
BOOL fs_mkdir(const char *path, int hidden);  /* create dir ('.'-path; true if exists */
                                             /* as a dir afterwards) */
const char *fs_mime_name(uint32_t mime);      /* MIME_* -> type string */
#endif
