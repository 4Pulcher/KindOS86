/* KOS filesystem v4: bitmap allocator, chained directory listings with
 * packed variable-length names (u8 len 0..255), extent files with link
 * counts, trash/archive policy, defrag, debug/check/fix.
 * Files get an internal MIME type detected on save (magic bytes, then a
 * printable-text heuristic); ls/read show it.
 * Paths: '.' = root anchor + separator (".apps.Tetris"); hidden system
 * entries are typed plainly (".trash" -> root/trash), shown by ls -a.
 * Command strings are 32-bit-length strings (buffer: FS_CMD_MAX).
 * Public API: fs_file_read, fs_file_write (multi-component paths),
 * fs_mkdir, fs_mime_name (user homes ".name" with libraries/apps/binaries).
 * Shell command dispatch lives here too (user commands in user.m).
 */
#import <objc.h>
#import <types.h>
#import <string.h>
#import <io.h>
#import <fb.h>
#import <vm.h>
#import <ata.h>
#import <fs.h>
#import <user.h>

/* ================= disk block cache ================= */

static superblock_t sb;
static uint8_t      bitmap[8192];       /* 1 bit per block, max 65536 blocks */
static uint32_t     cwd_lba;            /* current directory first block */
static char         cwd_name[64] = ".";
static BOOL         fs_ok = false;

static uint8_t      blkbuf[FS_BLOCK_SIZE];  /* scratch block */
static uint8_t      filebuf[FS_BLOCK_SIZE]; /* second scratch block */

#define MAX_DISK_BLOCKS (sizeof(bitmap) * 8)

static BOOL read_block(uint32_t lba, void *buf) {
    return ata_read(lba, FS_BLOCK_SECT, buf);
}
static BOOL write_block(uint32_t lba, const void *buf) {
    return ata_write(lba, FS_BLOCK_SECT, buf);
}

/* ================= bitmap ================= */

static void bitmap_set(uint32_t block, int used) {
    uint32_t byte = block / 8, bit = block % 8;
    if (used) bitmap[byte] |= (1 << bit); else bitmap[byte] &= (uint8_t)~(1 << bit);
}
static int bitmap_get(uint32_t block) { return (bitmap[block / 8] >> (block % 8)) & 1; }

static uint32_t bitmap_sectors(void) { return sb.block_count / 8 / 512 + 1; }

static void bitmap_load(void) {
    memset(bitmap, 0, sizeof(bitmap));
    ata_read(sb.bitmap_lba, bitmap_sectors(), bitmap);
}
static void bitmap_save(void) {
    ata_write(sb.bitmap_lba, bitmap_sectors(), bitmap);
}

/* first-fit run of n free blocks; returns block index or -1 */
static int bitmap_alloc_run(uint32_t n, uint32_t *run_len) {
    uint32_t run = 0;
    for (uint32_t b = 2; b < sb.block_count && b < MAX_DISK_BLOCKS; b++) {
        if (!bitmap_get(b)) {
            if (run == 0) *run_len = 0;
            run++;
            if (run >= n) { *run_len = n; return (int)(b - n + 1); }
        } else run = 0;
    }
    if (run > 0) { *run_len = run; return -1; }  /* only a shorter hole left */
    *run_len = 0;
    return -1;
}

static int block_alloc(uint32_t *out_lba) {
    uint32_t len;
    int blk = bitmap_alloc_run(1, &len);
    if (blk < 0) return -1;
    bitmap_set(blk, 1);
    sb.free_blocks--;
    *out_lba = (uint32_t)blk * FS_BLOCK_SECT;
    return 0;
}

static void block_free(uint32_t lba) {
    uint32_t blk = lba / FS_BLOCK_SECT;
    if (blk < sb.block_count && bitmap_get(blk)) {
        bitmap_set(blk, 0);
        sb.free_blocks++;
    }
}

/* ================= directory listings (packed v4 entries) ============ */
/* On-disk entry: [u8 nlen][u8 type][u8 flags][u8 pad][u32 lba][name]
 * Packed from byte 0, sorted by name; info at 4080: count u16, chain u32. */

#define DIR_DATA_SZ   (FS_BLOCK_SIZE - 16)      /* 4080 bytes of entries */

typedef struct {
    uint8_t  name_len;                          /* 0..255 */
    uint8_t  type, flags;
    uint32_t lba;
    char     name[FS_NAME_MAX + 1];             /* NUL-terminated in memory */
} dir_ent_t;

typedef struct {
    dir_ent_t ents[FS_DIR_MAX_ENTS];
    uint16_t  count;
    uint32_t  chain;
} dir_cache_t;

static dir_cache_t dc, dc_snap;                 /* scratch (single-threaded) */

static uint32_t ent_size(const dir_ent_t *e) { return 8u + e->name_len; }

static uint32_t ent_pack(uint8_t *out, const dir_ent_t *e) {
    out[0] = e->name_len;
    out[1] = e->type;
    out[2] = e->flags;
    out[3] = 0;
    memcpy(out + 4, &e->lba, 4);
    memcpy(out + 8, e->name, e->name_len);
    return 8u + e->name_len;
}

static uint32_t ent_unpack(const uint8_t *in, dir_ent_t *e) {
    e->name_len = in[0];
    e->type = in[1];
    e->flags = in[2];
    memcpy(&e->lba, in + 4, 4);
    memcpy(e->name, in + 8, e->name_len);
    e->name[e->name_len] = 0;
    return 8u + e->name_len;
}

static uint32_t dir_bytes(const dir_cache_t *d) {
    uint32_t n = 0;
    for (int i = 0; i < d->count; i++) n += 8u + d->ents[i].name_len;
    return n;
}

static void dir_load(uint32_t lba, dir_cache_t *d) {
    read_block(lba, blkbuf);
    d->count = 0;
    d->chain = 0;
    memcpy(&d->count, blkbuf + DIR_DATA_SZ, 2);
    memcpy(&d->chain, blkbuf + DIR_DATA_SZ + 4, 4);
    if (d->count > FS_DIR_MAX_ENTS) d->count = FS_DIR_MAX_ENTS;  /* corrupt block guard */
    uint32_t off = 0;
    for (int i = 0; i < d->count && off < DIR_DATA_SZ; i++)
        off += ent_unpack(blkbuf + off, &d->ents[i]);
}

static void dir_save(uint32_t lba, dir_cache_t *d) {
    memset(blkbuf, 0, FS_BLOCK_SIZE);
    uint32_t off = 0;
    for (int i = 0; i < d->count; i++)
        off += ent_pack(blkbuf + off, &d->ents[i]);
    uint16_t c = d->count;
    memcpy(blkbuf + DIR_DATA_SZ, &c, 2);
    memcpy(blkbuf + DIR_DATA_SZ + 4, &d->chain, 4);
    write_block(lba, blkbuf);
}

static void dir_new_block(uint32_t lba) {
    memset(blkbuf, 0, FS_BLOCK_SIZE);
    write_block(lba, blkbuf);
}

int strncmp2(const char *a, const char *b, int n);
int kbd_wait_key(void);          /* blocking key read for shell prompts (kbd.c) */

/* find entry by name across the chain; copies match into *out_ent */
static BOOL dir_find(uint32_t dir_lba, const char *name,
                     uint32_t *out_lba, int *out_idx, dir_ent_t *out_ent) {
    uint32_t lba = dir_lba;
    while (lba) {
        dir_load(lba, &dc);
        for (int i = 0; i < dc.count; i++)
            if (strcmp(dc.ents[i].name, name) == 0) {
                if (out_lba) *out_lba = lba;
                if (out_idx) *out_idx = i;
                if (out_ent) *out_ent = dc.ents[i];
                return true;
            }
        lba = dc.chain;
    }
    return false;
}

int strncmp2(const char *a, const char *b, int n) {
    for (int i = 0; i < n; i++) {
        if (a[i] != b[i]) return (uint8_t)a[i] - (uint8_t)b[i];
        if (!a[i]) return 0;
    }
    return 0;
}

/* insert entry; keeps entries sorted by name within a block */
static BOOL dir_insert(uint32_t dir_lba, const char *name, uint8_t type,
                       uint32_t lba, uint8_t flags) {
    uint32_t nlen = strlen(name);
    if (nlen == 0 || nlen > FS_NAME_MAX) return false;
    uint32_t cur = dir_lba;
    while (1) {
        dir_load(cur, &dc);
        if (dc.count < FS_DIR_MAX_ENTS &&
            dir_bytes(&dc) + 8 + nlen <= DIR_DATA_SZ) {
            int pos = dc.count;
            for (int i = 0; i < dc.count; i++)
                if (strcmp(dc.ents[i].name, name) > 0) { pos = i; break; }
            for (int i = dc.count; i > pos; i--) dc.ents[i] = dc.ents[i - 1];
            dir_ent_t *e = &dc.ents[pos];
            e->name_len = (uint8_t)nlen;
            e->type = type;
            e->flags = flags;
            e->lba = lba;
            memcpy(e->name, name, nlen);
            e->name[nlen] = 0;
            dc.count++;
            dir_save(cur, &dc);
            return true;
        }
        if (!dc.chain) {
            uint32_t nlba;
            if (block_alloc(&nlba) < 0) return false;
            dc.chain = nlba;
            dir_save(cur, &dc);
            dir_new_block(nlba);
            cur = nlba;
            continue;
        }
        cur = dc.chain;
    }
}

/* remove one entry by name; returns its lba (or 0 if not found) */
static uint32_t dir_remove(uint32_t dir_lba, const char *name) {
    uint32_t lba = dir_lba;
    while (lba) {
        dir_load(lba, &dc);
        for (int i = 0; i < dc.count; i++)
            if (strcmp(dc.ents[i].name, name) == 0) {
                uint32_t file_lba = dc.ents[i].lba;
                for (int j = i; j < dc.count - 1; j++) dc.ents[j] = dc.ents[j + 1];
                dc.count--;
                dir_save(lba, &dc);
                return file_lba;
            }
        lba = dc.chain;
    }
    return 0;
}

/* ================= MIME detection ================= */
/* Magic bytes first, then a printable-text heuristic over the first
 * 256 bytes (no NULs, mostly printable -> text/plain). */

static uint32_t mime_detect(const uint8_t *d, uint32_t len) {
    if (len >= 4 && d[0] == 0x7F && d[1] == 'E' && d[2] == 'L' && d[3] == 'F')
        return MIME_ELF;
    if (len >= 6 && d[0] == 0x89 && d[1] == 'P' && d[2] == 'N' && d[3] == 'G')
        return MIME_PNG;
    if (len >= 3 && d[0] == 0xFF && d[1] == 0xD8 && d[2] == 0xFF)
        return MIME_JPEG;
    if (len >= 2 && d[0] == 'B' && d[1] == 'M')
        return MIME_BMP;
    if (len >= 12 && d[0] == 'R' && d[1] == 'I' && d[2] == 'F' && d[3] == 'F' &&
        d[8] == 'W' && d[9] == 'A' && d[10] == 'V' && d[11] == 'E')
        return MIME_WAV;
    if (len >= 4 && d[0] == 'P' && d[1] == 'K' && d[2] == 0x03 && d[3] == 0x04)
        return MIME_ZIP;
    if (len >= 6 && d[0] == 'u' && d[1] == 's' && d[2] == 't' && d[3] == 'a' && d[4] == 'r')
        return MIME_TAR;
    if (len >= 7 && d[0] == '#' && d[1] == 'i' && d[2] == 'm' && d[3] == 'p' &&
        d[4] == 'o' && d[5] == 'r' && d[6] == 't')
        return MIME_OBJC;
    if (len >= 8 && d[0] == '#' && d[1] == 'i' && d[2] == 'n' && d[3] == 'c' &&
        d[4] == 'l' && d[5] == 'u' && d[6] == 'd' && d[7] == 'e')
        return MIME_C;
    uint32_t n = len < 256 ? len : 256;
    uint32_t printable = 0;
    for (uint32_t i = 0; i < n; i++) {
        uint8_t c = d[i];
        if (c == 0) return MIME_BIN;                    /* NUL -> binary */
        if (c >= 32 || c == '\n' || c == '\t' || c == '\r') printable++;
    }
    return printable * 4 >= n * 3 ? MIME_TEXT : MIME_BIN;
}

const char *fs_mime_name(uint32_t mime) {
    switch (mime) {
    case MIME_TEXT: return "text/plain";
    case MIME_C:    return "text/x-c";
    case MIME_OBJC: return "text/x-objc";
    case MIME_ELF:  return "application/x-elf";
    case MIME_PNG:  return "image/png";
    case MIME_JPEG: return "image/jpeg";
    case MIME_BMP:  return "image/bmp";
    case MIME_WAV:  return "audio/wav";
    case MIME_ZIP:  return "application/zip";
    case MIME_TAR:  return "application/x-tar";
    case MIME_BIN:  return "application/octet-stream";
    }
    return "unknown";
}

/* ================= file headers ================= */

static BOOL header_read(uint32_t lba, file_header_t *h) {
    if (!read_block(lba, blkbuf)) return false;
    memcpy(h, blkbuf, sizeof(*h));
    return h->magic == FS_MAGIC_FILE;
}

static void header_write(uint32_t lba, file_header_t *h, const uint8_t *inline_data) {
    memcpy(blkbuf, h, sizeof(*h));
    if (inline_data) memcpy(blkbuf + 1024, inline_data, FS_INLINE_DATA);
    write_block(lba, blkbuf);
}

/* allocate blocks for size bytes of data (after the header block) */
static BOOL extents_alloc(file_header_t *h, uint32_t size) {
    h->extent_count = 0;
    if (size <= FS_INLINE_DATA) return true;   /* fits in header block */
    uint32_t need = (size - FS_INLINE_DATA + FS_BLOCK_SIZE - 1) / FS_BLOCK_SIZE;
    while (need > 0 && h->extent_count < FS_MAX_EXTENTS) {
        uint32_t want = need > 64 ? 64 : need;
        uint32_t got;
        int blk = bitmap_alloc_run(want, &got);
        if (blk < 0) {
            if (got == 0) return false;
            want = got;
            blk = bitmap_alloc_run(got, &got);
            if (blk < 0) return false;
        }
        for (uint32_t i = 0; i < want; i++) bitmap_set(blk + i, 1);
        sb.free_blocks -= want;
        h->extents[h->extent_count].lba = (uint32_t)blk * FS_BLOCK_SECT;
        h->extents[h->extent_count].blocks = want;
        h->extent_count++;
        need -= want;
    }
    return need == 0;
}

static void extents_free(file_header_t *h) {
    for (uint32_t i = 0; i < h->extent_count; i++)
        for (uint32_t b = 0; b < h->extents[i].blocks; b++)
            block_free(h->extents[i].lba + b * FS_BLOCK_SECT);
    h->extent_count = 0;
}

/* read whole file data (after header) into buf; returns bytes or -1 */
static int file_read_data(uint32_t lba, file_header_t *h, uint8_t *buf, uint32_t bufsz) {
    uint32_t len = h->length < bufsz ? h->length : bufsz;
    uint32_t inline_len = len < FS_INLINE_DATA ? len : FS_INLINE_DATA;
    read_block(lba, blkbuf);
    memcpy(buf, blkbuf + 1024, inline_len);
    uint32_t done = inline_len;
    for (uint32_t e = 0; e < h->extent_count && done < len; e++) {
        for (uint32_t b = 0; b < h->extents[e].blocks && done < len; b++) {
            read_block(h->extents[e].lba + b * FS_BLOCK_SECT, blkbuf);
            uint32_t chunk = len - done;
            if (chunk > FS_BLOCK_SIZE) chunk = FS_BLOCK_SIZE;
            memcpy(buf + done, blkbuf, chunk);
            done += chunk;
        }
    }
    return (int)done;
}

/* ================= path resolution ================= */
/* '.' grammar: leading '.' anchors at root, '.' separates components.
 * ".apps.Tetris" = root/apps/Tetris; "myDocuments.PDF" is cwd-relative.
 * Components match plain names (hidden flag is not part of the name):
 * ".trash" resolves the hidden root/trash. ".." parent: TODO. */

typedef struct { const char *name; uint32_t lba; uint8_t type; uint8_t flags; } fs_ref_t;

/* resolve a path to a dir or entry.
 * returns: 0 = not found, 1 = found entry, 2 = found dir */
static int path_resolve(const char *path, fs_ref_t *out) {
    uint32_t dir = (path[0] == '.') ? sb.root_lba : cwd_lba;
    static char comp[FS_NAME_MAX + 1];       /* static: r.name stays valid */
    int ci = 0;
    fs_ref_t cur = { "", dir, DIRENT_DIR, 0 };
    if (path[0] == 0 || (path[0] == '.' && path[1] == 0)) { *out = cur; return 2; }
    const char *p = path;
    if (*p == '.') p++;                  /* leading '.' = root anchor */
    for (; ; p++) {
        if (*p == '.' || *p == 0) {
            comp[ci] = 0;
            if (ci > 0) {
                if (strncmp2(comp, "..", 2) == 0) {
                    /* TODO: parent tracking via '..' entries; stay for now */
                } else {
                    dir_ent_t e;
                    if (!dir_find(dir, comp, 0, 0, &e)) return 0;
                    cur.name = comp; cur.lba = e.lba; cur.type = e.type; cur.flags = e.flags;
                    if (e.type == DIRENT_DIR) dir = e.lba;
                    else if (*p != 0) return 0;   /* file used as dir */
                }
                ci = 0;
            }
            if (*p == 0) break;
        } else if (ci < FS_NAME_MAX) comp[ci++] = *p;
    }
    *out = cur;
    return cur.type == DIRENT_DIR ? 2 : 1;
}

/* split a path into parent dir + last component ('.' grammar).
 * buf holds a copy of path; *name points into buf; returns false on
 * bad paths. ".ali.foo" -> dir=root/ali, name="foo". */
static BOOL path_split(const char *path, char *buf, const char **name, uint32_t *dir_lba) {
    int n = 0;
    while (path[n] && n < FS_NAME_MAX) { buf[n] = path[n]; n++; }
    if (path[n]) return false;                 /* path too long */
    buf[n] = 0;
    if (!n) return false;
    uint32_t dir = cwd_lba;
    int start = 0;
    if (buf[0] == '.') { dir = sb.root_lba; start = 1; }   /* root anchor */
    int lastdot = -1;
    for (int i = start; i < n; i++)
        if (buf[i] == '.') lastdot = i;
    if (lastdot < 0) {
        if (!buf[start]) return false;
        *name = buf + start;
        *dir_lba = dir;
        return true;
    }
    buf[lastdot] = 0;                          /* prefix stays in buf */
    *name = buf + lastdot + 1;
    if (!(*name)[0]) return false;
    fs_ref_t r;
    if (path_resolve(buf, &r) != 2) return false;   /* parent must be a dir */
    *dir_lba = r.lba;
    return true;
}

/* ================= public file API (user.m, future apps) ================= */

int fs_file_read(const char *path, uint8_t *buf, uint32_t bufsz) {
    if (!fs_ok) return -1;
    fs_ref_t r;
    if (path_resolve(path, &r) != 1) return -1;
    file_header_t h;
    if (!header_read(r.lba, &h)) return -1;
    return file_read_data(r.lba, &h, buf, bufsz);
}

BOOL fs_file_write(const char *path, const char *data, uint32_t len) {
    if (!fs_ok) return false;
    char pbuf[FS_NAME_MAX + 1];
    const char *name;
    uint32_t dir;
    if (!path_split(path, pbuf, &name, &dir)) return false;
    file_header_t h;
    memset(&h, 0, sizeof(h));
    h.magic = FS_MAGIC_FILE; h.version = FS_VERSION;
    h.link_count = 1; h.length = len;
    h.mime = mime_detect((const uint8_t *)data, len);   /* sniffed on save */
    if (!extents_alloc(&h, len)) return false;
    uint32_t lba;
    if (block_alloc(&lba) < 0) { extents_free(&h); return false; }
    memset(filebuf, 0, sizeof(filebuf));
    uint32_t inline_len = len < FS_INLINE_DATA ? len : FS_INLINE_DATA;
    memcpy(filebuf, data, inline_len);
    memcpy(blkbuf, &h, sizeof(h));
    memcpy(blkbuf + 1024, filebuf, FS_INLINE_DATA);
    write_block(lba, blkbuf);
    uint32_t done = inline_len;
    for (uint32_t e = 0; e < h.extent_count; e++)
        for (uint32_t b = 0; b < h.extents[e].blocks; b++) {
            memset(filebuf, 0, sizeof(filebuf));
            uint32_t chunk = len - done;
            if (chunk > FS_BLOCK_SIZE) chunk = FS_BLOCK_SIZE;
            memcpy(filebuf, data + done, chunk);
            write_block(h.extents[e].lba + b * FS_BLOCK_SECT, filebuf);
            done += chunk;
        }
    dir_remove(dir, name);   /* overwrite semantics */
    dir_insert(dir, name, DIRENT_FILE, lba, 0);
    bitmap_save();
    return true;
}

/* create a directory at a '.'-path; parent(s) must exist.
 * hidden != 0 -> flags DIRENT_HIDDEN (typed ".name").
 * returns true if it exists as a directory afterwards. */
static BOOL mk_one(uint32_t parent, const char *name, int hidden) {
    if (!name[0]) return false;
    if (dir_find(parent, name, 0, 0, 0)) return true;   /* already there */
    uint32_t nlba;
    if (block_alloc(&nlba) < 0) return false;
    dir_new_block(nlba);
    if (!dir_insert(parent, name, DIRENT_DIR, nlba,
                    hidden ? DIRENT_HIDDEN : 0)) {
        block_free(nlba);
        return false;
    }
    bitmap_save();
    return true;
}

BOOL fs_mkdir(const char *path, int hidden) {
    if (!fs_ok) return false;
    char pbuf[FS_NAME_MAX + 1];
    const char *name;
    uint32_t dir;
    if (!path_split(path, pbuf, &name, &dir)) return false;
    return mk_one(dir, name, hidden);
}

/* ================= format / mount ================= */

void fs_mount(void) {
    if (!ata_present()) { fs_ok = false; return; }
    ata_read(FS_SUPER_LBA, 1, &sb);
    if (sb.magic != FS_MAGIC_SUPER) {
        /* autoformat blank disk (skeleton convenience; real: installer) */
        sb.magic = FS_MAGIC_SUPER; sb.version = FS_VERSION;
        sb.block_count = 4096;                 /* 16 MB default image */
        sb.bitmap_lba = 8;                     /* after kernel headroom */
        sb.root_lba = 0;
        memset(bitmap, 0, sizeof(bitmap));
        bitmap_set(0, 1); bitmap_set(1, 1);
        for (uint32_t s = 0; s < bitmap_sectors(); s++) bitmap_set((sb.bitmap_lba + s) / FS_BLOCK_SECT, 1);
        /* free count must be honest about the blocks marked above */
        sb.free_blocks = sb.block_count;
        for (uint32_t b = 0; b < sb.block_count && b < MAX_DISK_BLOCKS; b++)
            if (bitmap_get(b)) sb.free_blocks--;
        uint32_t root_l, trash_l, arch_l;
        block_alloc(&root_l); block_alloc(&trash_l); block_alloc(&arch_l);
        dir_new_block(root_l); dir_new_block(trash_l); dir_new_block(arch_l);
        /* hidden system dirs at root (dir_insert keeps them sorted) */
        dir_insert(root_l, "archive", DIRENT_DIR, arch_l, DIRENT_HIDDEN);
        dir_insert(root_l, "trash", DIRENT_DIR, trash_l, DIRENT_HIDDEN);
        sb.root_lba = root_l;
        ata_write(FS_SUPER_LBA, 1, &sb);
        bitmap_save();
    } else {
        bitmap_load();
    }
    cwd_lba = sb.root_lba;
    strcpy(cwd_name, ".");
    fs_ok = true;
}

/* ================= commands (policy layer) ================= */

static void cmd_ls(Vm *vm, const char *path, BOOL all) {
    fs_ref_t r;
    int kind = path_resolve(path, &r);
    uint32_t dir = (kind == 2) ? r.lba : cwd_lba;
    uint32_t lba = dir;
    while (lba) {
        dir_load(lba, &dc);
        for (int i = 0; i < dc.count; i++) {
            dir_ent_t *e = &dc.ents[i];
            if ((e->flags & DIRENT_HIDDEN) && !all) continue;   /* visibility */
            const char *kind2 = (e->type == DIRENT_DIR) ? "<DIR>" :
                               (e->type == DIRENT_FILE) ? "FILE " : "?";
            /* third column: MIME for files, (hidden) for hidden dirs */
            const char *third = "";
            file_header_t h;
            if (e->type == DIRENT_FILE) {
                if (!header_read(e->lba, &h)) third = "(dangling)";
                else third = fs_mime_name(h.mime);
            } else if (e->flags & DIRENT_HIDDEN) third = "(hidden)";
            vm_printf(vm, "%s %s %s\n", (uint32_t)kind2, (uint32_t)e->name, (uint32_t)third);
        }
        lba = dc.chain;
    }
}

static void cmd_cd(Vm *vm, const char *path) {
    fs_ref_t r;
    if (path_resolve(path, &r) == 2) {
        cwd_lba = r.lba;
        strcpy(cwd_name, path);  /* simplified */
    } else vm_printf(vm, "cd: no such directory\n", 0, 0, 0);
}

static void cmd_write(Vm *vm, const char *name, const char *text) {
    uint32_t len = strlen(text);
    if (fs_file_write(name, text, len))
        vm_printf(vm, "wrote %d bytes to %s (%s)\n", len, (uint32_t)name,
                  (uint32_t)fs_mime_name(mime_detect((const uint8_t *)text, len)));
    else
        vm_printf(vm, "write failed\n", 0, 0, 0);
}

static void cmd_read(Vm *vm, const char *name) {
    fs_ref_t r;
    if (path_resolve(name, &r) != 1) { vm_printf(vm, "read: not a file\n", 0, 0, 0); return; }
    file_header_t h;
    if (!header_read(r.lba, &h)) { vm_printf(vm, "read: dangling link\n", 0, 0, 0); return; }
    static uint8_t fbuf[64 * 1024];
    int n = file_read_data(r.lba, &h, fbuf, sizeof(fbuf));
    for (int i = 0; i < n; i++) vm_putc(vm, fbuf[i]);
    vm_printf(vm, "\n(%s: %d bytes, %d links)\n",
              (uint32_t)fs_mime_name(h.mime), n, h.link_count);
}

static void cmd_link(Vm *vm, const char *src, const char *dst) {
    fs_ref_t r;
    if (path_resolve(src, &r) != 1) { vm_printf(vm, "link: no such file\n", 0, 0, 0); return; }
    file_header_t h;
    if (!header_read(r.lba, &h)) { vm_printf(vm, "link: dangling link\n", 0, 0, 0); return; }
    h.link_count++;
    header_write(r.lba, &h, 0);   /* NOTE: rewrites header, keeps inline data */
    char pbuf[FS_NAME_MAX + 1];
    const char *name;
    uint32_t dir;
    if (!path_split(dst, pbuf, &name, &dir)) { vm_printf(vm, "link: bad path\n", 0, 0, 0); return; }
    dir_insert(dir, name, DIRENT_FILE, r.lba, 0);
    vm_printf(vm, "linked; %s now has %d links\n", (uint32_t)name, h.link_count, 0);
}

static void cmd_copy(Vm *vm, const char *src, const char *dst) {
    fs_ref_t r;
    if (path_resolve(src, &r) != 1) { vm_printf(vm, "copy: no such file\n", 0, 0, 0); return; }
    file_header_t h;
    if (!header_read(r.lba, &h)) { vm_printf(vm, "copy: dangling\n", 0, 0, 0); return; }
    static uint8_t fbuf[64 * 1024];
    int n = file_read_data(r.lba, &h, fbuf, sizeof(fbuf) - 1);   /* room for NUL */
    fbuf[n > 0 ? n : 0] = 0;
    cmd_write(vm, dst, (const char *)fbuf);
}

static void free_file_data(uint32_t lba) {
    file_header_t h;
    if (!header_read(lba, &h)) return;
    extents_free(&h);
    h.magic = 0;                   /* dangling marker */
    header_write(lba, &h, 0);
    block_free(lba);
}

static void cmd_delete(Vm *vm, const char *name, BOOL force_data) {
    fs_ref_t r;
    if (path_resolve(name, &r) != 1) { vm_printf(vm, "delete: no such file\n", 0, 0, 0); return; }
    file_header_t h;
    if (!header_read(r.lba, &h)) { vm_printf(vm, "delete: dangling\n", 0, 0, 0); return; }
    char pbuf[FS_NAME_MAX + 1];
    const char *fname;
    uint32_t dir;
    if (!path_split(name, pbuf, &fname, &dir)) fname = r.name, dir = cwd_lba;
    dir_remove(dir, fname);
    if (force_data) {
        int orphans = (int)h.link_count - 1;
        free_file_data(r.lba);
        vm_printf(vm, "destroyed data; %d other link(s) now dangling\n", orphans > 0 ? orphans : 0, 0, 0);
    } else {
        h.link_count--;
        if (h.link_count == 0) free_file_data(r.lba);
        else header_write(r.lba, &h, 0);
        vm_printf(vm, "deleted; %d link(s) left\n", h.link_count, 0, 0);
    }
    bitmap_save();
}

static BOOL move_link(const char *name, uint32_t to_dir) {
    fs_ref_t r;
    if (path_resolve(name, &r) == 0) return false;
    char pbuf[FS_NAME_MAX + 1];
    const char *fname;
    uint32_t dir;
    if (!path_split(name, pbuf, &fname, &dir)) return false;
    dir_remove(dir, fname);
    dir_insert(to_dir, fname, r.type, r.lba, r.flags);   /* keep hidden flag */
    return true;
}

static uint32_t trash_lba(void) {
    fs_ref_t r;
    r.lba = 0;
    if (path_resolve(".trash", &r) != 2) return 0;
    return r.lba;
}
static uint32_t archive_lba(void) {
    fs_ref_t r;
    r.lba = 0;
    if (path_resolve(".archive", &r) != 2) return 0;
    return r.lba;
}

/* ================= empty: destroy directory contents ================= */
/* empty [flags] dir
 *  -files        destroy only file links (default when no selector given)
 *  -directories  destroy directories AND everything inside them
 *  -recursive    descend into subdirectories (-files: the whole subtree's
 *                files die, directories are kept)
 *  -null         overwrite freed blocks with zeros before releasing them
 *                (surviving hard links read zeros, not stale data)
 *  -force        allow emptying the root directory
 *  -confirm      do NOT ask one-by-one; without it each item asks y/N
 *                (approving a directory implies consent for its subtree)
 * emptytrash = empty .trash
 */

#define EMPTY_FILES    0x01
#define EMPTY_DIRS    0x02
#define EMPTY_RECUR   0x04
#define EMPTY_NULL    0x08
#define EMPTY_FORCE   0x10
#define EMPTY_CONFIRM 0x20
#define EMPTY_MAXDEPTH 8

/* ask y/N in the VM; timeout or anything but y/Y counts as no */
static BOOL empty_ask(Vm *vm, const char *what, const char *name) {
    vm_printf(vm, "%s %s? [y/N] ", (uint32_t)what, (uint32_t)name, 0);
    int k = kbd_wait_key();
    char c = (k == 'y' || k == 'Y') ? 'y' : 'n';
    vm_putc(vm, c);
    vm_putc(vm, '\n');
    return c == 'y';
}

/* -null: zero a file's data blocks and inline area before releasing */
static void null_file_data(uint32_t lba, file_header_t *h) {
    memset(filebuf, 0, sizeof(filebuf));
    for (uint32_t e = 0; e < h->extent_count; e++)
        for (uint32_t b = 0; b < h->extents[e].blocks; b++)
            write_block(h->extents[e].lba + b * FS_BLOCK_SECT, filebuf);
    read_block(lba, blkbuf);
    memset(blkbuf + 1024, 0, FS_INLINE_DATA);   /* keep the header itself */
    write_block(lba, blkbuf);
}

/* destroy one file link in dir_lba (delete semantics + -null) */
static int empty_file(Vm *vm, uint32_t dir_lba, const char *name, uint32_t flags) {
    dir_ent_t e;
    if (!dir_find(dir_lba, name, 0, 0, &e) || e.type != DIRENT_FILE) return 0;
    if (!(flags & EMPTY_CONFIRM) && !empty_ask(vm, "destroy file", name)) return 0;
    file_header_t h;
    if (header_read(e.lba, &h)) {
        h.link_count--;
        if (flags & EMPTY_NULL) null_file_data(e.lba, &h);
        if (h.link_count == 0) free_file_data(e.lba);
        else header_write(e.lba, &h, 0);
    }   /* dangling: header already gone, just unlink */
    dir_remove(dir_lba, name);
    return 1;
}

static uint32_t empty_recur(Vm *vm, uint32_t dir_lba, uint32_t flags, int depth);

/* destroy a directory entry: its whole subtree dies (approval of the
 * directory implies consent for everything inside), then its listing
 * blocks are released */
static int empty_dir_ent(Vm *vm, uint32_t dir_lba, uint32_t sub_lba,
                         const char *name, uint32_t flags) {
    if (!(flags & EMPTY_CONFIRM) && !empty_ask(vm, "destroy directory", name)) return 0;
    empty_recur(vm, sub_lba,
                (flags | EMPTY_FILES | EMPTY_DIRS | EMPTY_CONFIRM) & ~EMPTY_RECUR,
                0);
    dir_remove(dir_lba, name);
    uint32_t b = sub_lba;
    while (b) {
        dir_load(b, &dc_snap);
        uint32_t next = dc_snap.chain;
        if (flags & EMPTY_NULL) {
            memset(blkbuf, 0, FS_BLOCK_SIZE);
            write_block(b, blkbuf);
        }
        block_free(b);
        b = next;
    }
    return 1;
}

/* walk dir_lba (and its chain), destroying per flags; returns items */
static uint32_t empty_recur(Vm *vm, uint32_t dir_lba, uint32_t flags, int depth) {
    if (!dir_lba || depth > EMPTY_MAXDEPTH) return 0;
    static char names[EMPTY_MAXDEPTH + 1][FS_DIR_MAX_ENTS][FS_NAME_MAX + 1];
    uint32_t destroyed = 0;
    uint32_t lba = dir_lba;
    while (lba) {
        dir_load(lba, &dc_snap);                  /* snapshot: dc is reused */
        uint32_t chain = dc_snap.chain;
        uint32_t cnt = dc_snap.count;
        for (uint32_t i = 0; i < cnt; i++)
            strcpy(names[depth][i], dc_snap.ents[i].name);
        for (uint32_t i = 0; i < cnt; i++) {
            if (!names[depth][i][0]) continue;
            dir_ent_t e;
            if (!dir_find(dir_lba, names[depth][i], 0, 0, &e)) continue;
            if (e.type == DIRENT_FILE) {
                if (flags & EMPTY_FILES)
                    destroyed += empty_file(vm, dir_lba, names[depth][i], flags);
            } else if (e.type == DIRENT_DIR) {
                if (flags & EMPTY_DIRS)
                    destroyed += empty_dir_ent(vm, dir_lba, e.lba,
                                               names[depth][i], flags);
                else if (flags & EMPTY_RECUR)
                    destroyed += empty_recur(vm, e.lba, flags, depth + 1);
            }
        }
        lba = chain;
    }
    return destroyed;
}

static void cmd_empty(Vm *vm, const char *path, uint32_t flags) {
    if (!path[0]) {
        vm_printf(vm, "usage: empty [-files] [-directories] [-recursive] [-null] [-force] [-confirm] dir\n", 0, 0, 0);
        return;
    }
    fs_ref_t r;
    r.lba = 0;
    if (path_resolve(path, &r) != 2) { vm_printf(vm, "empty: no such directory\n", 0, 0, 0); return; }
    if (r.lba == sb.root_lba && !(flags & EMPTY_FORCE)) {
        vm_printf(vm, "empty: refusing to empty the root directory (-force to override)\n", 0, 0, 0);
        return;
    }
    if (!(flags & (EMPTY_FILES | EMPTY_DIRS))) flags |= EMPTY_FILES;
    uint32_t destroyed = empty_recur(vm, r.lba, flags, 0);
    bitmap_save();
    vm_printf(vm, "emptied: %d item(s) destroyed\n", destroyed, 0, 0);
}

/* parse "empty -flags... path" */
static void cmd_empty_args(Vm *vm, char argv[16][FS_NAME_MAX + 1], int argc) {
    uint32_t flags = 0;
    const char *path = "";
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (a[0] == '-' && a[1]) {
            if (!strcmp(a, "-files")) flags |= EMPTY_FILES;
            else if (!strcmp(a, "-directories")) flags |= EMPTY_DIRS;
            else if (!strcmp(a, "-recursive")) flags |= EMPTY_RECUR;
            else if (!strcmp(a, "-null")) flags |= EMPTY_NULL;
            else if (!strcmp(a, "-force")) flags |= EMPTY_FORCE;
            else if (!strcmp(a, "-confirm")) flags |= EMPTY_CONFIRM;
            else { vm_printf(vm, "empty: unknown flag %s\n", (uint32_t)a, 0, 0); return; }
        } else if (!path[0]) path = a;
        else { vm_printf(vm, "empty: extra argument %s\n", (uint32_t)a, 0, 0); return; }
    }
    cmd_empty(vm, path, flags);
}

static void cmd_defrag(Vm *vm, BOOL dry) {
    uint32_t examined = 0, rewritten = 0, moved = 0;
    uint32_t lba = sb.root_lba;
    static uint8_t fbuf[64 * 1024];
    while (lba) {
        dir_load(lba, &dc_snap);
        for (int i = 0; i < dc_snap.count; i++) {
            dir_ent_t *e = &dc_snap.ents[i];
            if (e->type != DIRENT_FILE) continue;
            examined++;
            file_header_t h;
            if (!header_read(e->lba, &h)) continue;
            if (h.extent_count <= 1) continue;   /* contiguous already */
            if (dry) { rewritten++; moved += h.extent_count; continue; }
            int n = file_read_data(e->lba, &h, fbuf, sizeof(fbuf));
            extents_free(&h);
            if (!extents_alloc(&h, h.length)) { vm_printf(vm, "defrag: no space\n", 0, 0, 0); return; }
            /* rewrite header + inline data (anchored first block) */
            uint32_t inline_len = h.length < FS_INLINE_DATA ? h.length : FS_INLINE_DATA;
            memcpy(blkbuf, &h, sizeof(h));
            memcpy(blkbuf + 1024, fbuf, FS_INLINE_DATA);
            write_block(e->lba, blkbuf);
            uint32_t done = inline_len;
            for (uint32_t ext = 0; ext < h.extent_count; ext++)
                for (uint32_t b = 0; b < h.extents[ext].blocks && done < h.length; b++) {
                    uint32_t chunk = h.length - done;
                    if (chunk > FS_BLOCK_SIZE) chunk = FS_BLOCK_SIZE;
                    memset(filebuf, 0, sizeof(filebuf));
                    memcpy(filebuf, fbuf + done, chunk);
                    write_block(h.extents[ext].lba + b * FS_BLOCK_SECT, filebuf);
                    done += chunk;
                }
            rewritten++; moved += h.extent_count;
            (void)n;
        }
        lba = dc_snap.chain;
    }
    bitmap_save();
    vm_printf(vm, "defrag: %d files, %d rewritten, %d extents%s\n",
              examined, rewritten, moved, (uint32_t)(dry ? " (dry)" : ""));
}

static void cmd_debug(Vm *vm, const char *sub) {
    if (strncmp2(sub, "stat", 8) == 0) {
        vm_printf(vm, "KOS-FS v%d: %d blocks, %d free, cwd=%s\n",
                  sb.version, sb.block_count, sb.free_blocks, (uint32_t)cwd_name);
    } else if (strncmp2(sub, "bitmap", 8) == 0) {
        for (uint32_t b = 0; b < 64; b++)
            vm_printf(vm, "%d", bitmap_get(b) ? 1 : 0, 0, 0);
        vm_printf(vm, "  (first 64 blocks)\n", 0, 0, 0);
    } else if (strncmp2(sub, "check", 8) == 0) {
        uint32_t lba = sb.root_lba;
        int dangling = 0;
        while (lba) {
            dir_load(lba, &dc_snap);
            for (int i = 0; i < dc_snap.count; i++) {
                if (dc_snap.ents[i].type != DIRENT_FILE) continue;
                file_header_t h;
                if (!header_read(dc_snap.ents[i].lba, &h)) { dangling++; continue; }
                vm_printf(vm, "%s: ok (%d links)\n", (uint32_t)dc_snap.ents[i].name, h.link_count, 0);
            }
            lba = dc_snap.chain;
        }
        vm_printf(vm, "check: %d dangling link(s)\n", dangling, 0, 0);
    } else {
        vm_printf(vm, "debug: stat | bitmap | check   (fix/trace TODO)\n", 0, 0, 0);
    }
}

/* ================= shell ================= */
/* Command line: 32-bit-length string, buffer FS_CMD_MAX; tokens up to 255. */

void vm_exec_shell(Vm *vm, const char *line) {
    char argv[16][FS_NAME_MAX + 1];
    memset(argv, 0, sizeof(argv));    /* missing args are empty strings, not wild pointers */
    int argc = 0, wi = 0;
    for (const char *p = line; *p && argc < 16; p++) {
        if (*p == ' ') { if (wi) { argv[argc][wi] = 0; argc++; wi = 0; } }
        else if (wi < FS_NAME_MAX) argv[argc][wi++] = *p;
    }
    if (wi) { argv[argc][wi] = 0; argc++; }
    if (!argc) return;

    const char *cmd = argv[0];
    if (!strncmp2(cmd, "help", 8)) {
        vm_write(vm, "FS: ls [-a] [path] cd dir read f write f text link a b copy a b\n"
                     "    move a dir | delete f | trash f | restore f | destroy f\n"
                     "    empty [-files|-directories|-recursive|-null|-force|-confirm] dir\n"
                     "    empty asks y/N per item; -confirm skips, -null zeros freed blocks\n"
                     "    -force allows the root; emptytrash = empty .trash\n"
                     "    defrag [-n] | debug stat|bitmap|check | format\n"
                     "Paths: '.' = root + separator (.apps.Tetris = root/apps/Tetris)\n"
                     "    names 0-255 chars | hidden system dirs: ls -a\n"
                     "    '..' parent TODO | '/' sum-up (myDocuments.PDF/TXT.*) TODO\n"
                     "Files carry a MIME type, detected on save: shown by ls/read\n"
                     "Each user has a home: .name with .name.libraries/apps/binaries\n"
                     "Sessions are per-VM: start name pass | stop (login/logout\n"
                     "    work as aliases; re-start hands over to the new user)\n"
                     "    handover to vm# name pass   (receiver's password)\n"
                     "    handover from vm# pass      (owner's password, session moves)\n"
                     "Users: whoami | useradd n p | passwd p | users |\n"
                     "       install f (admin) | apps\n"
                     "Default login: root / admin (change with passwd!)\n"
                     "TODO: on-the-fly compiler hooks here (vm_exec -> import/compile/run)\n");
    } else if (!strncmp2(cmd, "ls", 8)) {
        if (fs_ok) {
            const char *p = ""; BOOL all = false;
            if (argc > 1 && argv[1][0] == '-') {
                if (argv[1][1] == 'a') all = true;
                if (argc > 2) p = argv[2];
            } else if (argc > 1) p = argv[1];
            cmd_ls(vm, p, all);
        } else vm_printf(vm, "no disk\n", 0, 0, 0);
    }
    else if (!strncmp2(cmd, "cd", 8))          { if (fs_ok) cmd_cd(vm, argc > 1 ? argv[1] : "."); }
    else if (!strncmp2(cmd, "read", 8))        { if (fs_ok) cmd_read(vm, argv[1]); }
    else if (!strncmp2(cmd, "write", 8))       { if (fs_ok) cmd_write(vm, argv[1], argc > 2 ? argv[2] : ""); }
    else if (!strncmp2(cmd, "link", 8))        { if (fs_ok) cmd_link(vm, argv[1], argv[2]); }
    else if (!strncmp2(cmd, "copy", 8))         { if (fs_ok) cmd_copy(vm, argv[1], argv[2]); }
    else if (!strncmp2(cmd, "move", 8))         { if (fs_ok) { fs_ref_t r; if (path_resolve(argv[2], &r) == 2 && move_link(argv[1], r.lba)) vm_printf(vm, "moved\n", 0, 0, 0); } }
    else if (!strncmp2(cmd, "delete", 8))      { if (fs_ok) cmd_delete(vm, argv[1], false); }
    else if (!strncmp2(cmd, "destroy", 8))     { if (fs_ok) cmd_delete(vm, argv[1], true); }
    else if (!strncmp2(cmd, "trash", 8))       { if (fs_ok) { if (move_link(argv[1], trash_lba())) vm_printf(vm, "trashed\n", 0, 0, 0); } }
    else if (!strncmp2(cmd, "restore", 8))      { if (fs_ok) { uint32_t t = cwd_lba; cwd_lba = trash_lba(); BOOL ok = move_link(argv[1], sb.root_lba); cwd_lba = t; if (ok) vm_printf(vm, "restored\n", 0, 0, 0); } }
    else if (!strncmp2(cmd, "emptytrash", 8))  { if (fs_ok) cmd_empty(vm, ".trash", EMPTY_FILES); }
    else if (!strncmp2(cmd, "empty", 8))       { if (fs_ok) cmd_empty_args(vm, argv, argc); }
    else if (!strncmp2(cmd, "defrag", 8))      { if (fs_ok) cmd_defrag(vm, argc > 1 && argv[1][0] == '-'); }
    else if (!strncmp2(cmd, "debug", 8))       { cmd_debug(vm, argc > 1 ? argv[1] : ""); }
    else if (!strncmp2(cmd, "format", 8))      { sb.magic = 0; fs_mount(); vm_printf(vm, "formatted (autoformat)\n", 0, 0, 0); }
    else if (user_cmd(vm, line))               { /* handled by user.m: start/stop/handover/users/install/apps */ }
    else vm_printf(vm, "unknown command: %s\n", (uint32_t)cmd, 0, 0);
}
