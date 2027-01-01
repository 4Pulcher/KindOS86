#!/usr/bin/env python3
"""KindOS86 host-side installer (FS v4 + MIME).

Usage:
  python3 tools/kindos.py install  DEVICE [--yes]
  python3 tools/kindos.py update   DEVICE [--yes]

DEVICE is a block device (/dev/sdb, a USB stick; needs root) or a raw
image file (created as 16 MB if it does not exist).

  install : FORMATS the device and writes a complete KindOS system:
              .kernel     boot/kernel + runtime objects     (hidden)
              .libraries  all built C libraries (kernel/*.o) (hidden)
              .apps       .libraries + .binaries for apps   (hidden)
              USERS       default admin root/admin
              trash/archive system dirs                    (hidden)
  update  : keeps all user data, refreshes only system files
            (.kernel.*, .libraries.*). Asks before touching anything.

Names are variable-length (8-bit length, 0..255 bytes); directory
blocks hold packed entries: [nlen][type][flags][pad][lba][name].
Files carry an internal MIME type (magic bytes + text heuristic),
written into the header (byte offset 992) and shown by KindOS ls/read.
Prompts before touching data unless --yes.
On-disk format: include/fs.h (FS_VERSION must match).
"""
import os
import struct
import sys

SECT = 512
BLOCK_SECT = 8
BLOCK_SIZE = BLOCK_SECT * SECT          # 4096
SUPER_LBA = 1
MAGIC_SUPER = 0x4B4F5342                # "KOSB"
MAGIC_FILE = 0x4B4F5346                # "KOSF"
FS_VERSION = 4
NAME_MAX = 255                          # filename length: 8-bit field
DIR_MAX_ENTS = 128
DIR_DATA_SZ = BLOCK_SIZE - 16           # 4080 bytes of packed entries
INFO_OFF = DIR_DATA_SZ                 # count u16, chain u32 at +4
INLINE = 3072
MAX_EXTENTS = 120
MIME_OFF = 992                          # u32 mime code in the header
DIRENT_FILE, DIRENT_DIR = 1, 2
HIDDEN = 0x01

# internal MIME codes (must match include/fs.h)
MIME_UNKNOWN, MIME_TEXT, MIME_C, MIME_OBJC, MIME_ELF = 0, 1, 2, 3, 4
MIME_PNG, MIME_JPEG, MIME_BMP, MIME_WAV, MIME_ZIP = 5, 6, 7, 8, 9
MIME_TAR, MIME_BIN = 10, 11

MIME_NAMES = {
    MIME_UNKNOWN: "unknown", MIME_TEXT: "text/plain", MIME_C: "text/x-c",
    MIME_OBJC: "text/x-objc", MIME_ELF: "application/x-elf",
    MIME_PNG: "image/png", MIME_JPEG: "image/jpeg", MIME_BMP: "image/bmp",
    MIME_WAV: "audio/wav", MIME_ZIP: "application/zip",
    MIME_TAR: "application/x-tar", MIME_BIN: "application/octet-stream",
}

SYSTEM_DIRS = ["kernel", "libraries", "apps", "apps.libraries", "apps.binaries"]


def mime_detect(data):
    """magic bytes first, then a printable-text heuristic (mirrors fs.m)"""
    if data[:4] == b"\x7fELF":
        return MIME_ELF
    if data[:4] == b"\x89PNG":
        return MIME_PNG
    if data[:3] == b"\xff\xd8\xff":
        return MIME_JPEG
    if data[:2] == b"BM":
        return MIME_BMP
    if data[:4] == b"RIFF" and data[8:12] == b"WAVE":
        return MIME_WAV
    if data[:4] == b"PK\x03\x04":
        return MIME_ZIP
    if data[:5] == b"ustar":
        return MIME_TAR
    if data[:7] == b"#import":
        return MIME_OBJC
    if data[:8] == b"#include":
        return MIME_C
    head = data[:256]
    if not head:
        return MIME_UNKNOWN
    if b"\0" in head:
        return MIME_BIN
    printable = sum(1 for c in head if c >= 32 or c in (9, 10, 13))
    return MIME_TEXT if printable * 4 >= len(head) * 3 else MIME_BIN


def mime_name(m):
    return MIME_NAMES.get(m, "unknown")


def fnv1a(s):
    h = 0x811C9DC5
    for b in s.encode():
        h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF
    return h


def confirm(msg, yes):
    if yes:
        return True
    try:
        return input(msg + " [y/N] ").strip().lower() == "y"
    except EOFError:
        return False


class Disk:
    def __init__(self, path, create=False):
        if create and not os.path.exists(path):
            with open(path, "wb") as f:
                f.truncate(16 * 1024 * 1024)
            print("created image %s (16 MB)" % path)
        self.f = open(path, "r+b")

    def size(self):
        self.f.seek(0, 2)
        return self.f.tell()

    def read_sect(self, lba, n=1):
        self.f.seek(lba * SECT)
        data = self.f.read(n * SECT)
        return bytearray(data.ljust(n * SECT, b"\0"))

    def write_sect(self, lba, data):
        self.f.seek(lba * SECT)
        self.f.write(bytes(data))


class FS:
    """Mirror of kernel/fs.m against the v4 on-disk format."""

    def __init__(self, disk):
        self.d = disk
        self.bitmap = bytearray(8192)

    # ---- bitmap ----
    def bset(self, blk, used):
        if used:
            self.bitmap[blk // 8] |= 1 << (blk % 8)
        else:
            self.bitmap[blk // 8] &= ~(1 << (blk % 8)) & 0xFF

    def bget(self, blk):
        return (self.bitmap[blk // 8] >> (blk % 8)) & 1

    def bitmap_sectors(self):
        return self.block_count // 8 // 512 + 1

    def alloc_run(self, n):
        """first-fit run of n free blocks -> (start_blk, got)"""
        run, start = 0, None
        for b in range(2, min(self.block_count, 65536)):
            if not self.bget(b):
                if run == 0:
                    start = b
                run += 1
                if run >= n:
                    return start, n
            else:
                run = 0
        return None, run

    def alloc_block(self):
        blk, _ = self.alloc_run(1)
        if blk is None:
            raise RuntimeError("disk full")
        self.bset(blk, 1)
        self.free_blocks -= 1
        return blk * BLOCK_SECT          # sector LBA

    def free_block(self, lba):
        blk = lba // BLOCK_SECT
        if blk < self.block_count and self.bget(blk):
            self.bset(blk, 0)
            self.free_blocks += 1

    # ---- directories (packed v4 entries) ----
    # entry: [u8 nlen][u8 type][u8 flags][u8 pad][u32 lba][name bytes]
    def dir_read(self, lba):
        raw = self.d.read_sect(lba, BLOCK_SECT)
        count = struct.unpack_from("<H", raw, INFO_OFF)[0]
        chain = struct.unpack_from("<I", raw, INFO_OFF + 4)[0]
        ents = []
        off = 0
        for _ in range(min(count, DIR_MAX_ENTS)):
            if off + 8 > DIR_DATA_SZ:
                break
            nlen = raw[off]
            typ = raw[off + 1]
            flags = raw[off + 2]
            elba = struct.unpack_from("<I", raw, off + 4)[0]
            name = raw[off + 8:off + 8 + nlen].decode("ascii")
            ents.append([name, typ, elba, flags])
            off += 8 + nlen
        return ents, chain

    def dir_write(self, lba, ents, chain=0):
        raw = bytearray(BLOCK_SIZE)
        off = 0
        for e in ents[:DIR_MAX_ENTS]:
            nb = e[0].encode("ascii")[:NAME_MAX]
            if off + 8 + len(nb) > DIR_DATA_SZ:
                raise RuntimeError("directory block overflow")
            raw[off] = len(nb)
            raw[off + 1] = e[1]
            raw[off + 2] = e[3]
            struct.pack_into("<I", raw, off + 4, e[2])
            raw[off + 8:off + 8 + len(nb)] = nb
            off += 8 + len(nb)
        struct.pack_into("<H", raw, INFO_OFF, min(len(ents), DIR_MAX_ENTS))
        struct.pack_into("<I", raw, INFO_OFF + 4, chain)
        self.d.write_sect(lba, raw)

    def dir_insert(self, dir_lba, name, typ, target, flags=0):
        if not 0 < len(name) <= NAME_MAX:
            raise RuntimeError("bad name length: %d" % len(name))
        lba = dir_lba
        while True:
            ents, chain = self.dir_read(lba)
            if len(ents) < DIR_MAX_ENTS:
                i = 0
                while i < len(ents) and ents[i][0] < name:
                    i += 1
                ents.insert(i, [name, typ, target, flags])
                try:
                    self.dir_write(lba, ents, chain)
                    return
                except RuntimeError:
                    ents.pop(i)        # block full: fall through to chain
            if chain == 0:
                nb = self.alloc_block()
                self.dir_write(lba, self.dir_read(lba)[0], nb)
                self.dir_write(nb, [])
                lba = nb
            else:
                lba = chain

    def dir_remove(self, dir_lba, name):
        lba = dir_lba
        while lba:
            ents, chain = self.dir_read(lba)
            for i, e in enumerate(ents):
                if e[0] == name:
                    del ents[i]
                    self.dir_write(lba, ents, chain)
                    return True
            lba = chain
        return False

    def dir_find(self, dir_lba, name):
        lba = dir_lba
        while lba:
            ents, chain = self.dir_read(lba)
            for e in ents:
                if e[0] == name:
                    return e
            lba = chain
        return None

    def mkdir(self, dir_lba, name, flags=HIDDEN):
        e = self.dir_find(dir_lba, name)
        if e:
            return e[2]
        nb = self.alloc_block()
        self.dir_write(nb, [])
        self.dir_insert(dir_lba, name, DIRENT_DIR, nb, flags)
        return nb

    def resolve_dir(self, dotted):
        """'.apps.libraries' -> lba (components are plain names)."""
        cur = self.root_lba
        for comp in dotted.lstrip(".").split("."):
            if not comp:
                continue
            e = self.dir_find(cur, comp)
            if not e:
                raise RuntimeError("missing directory: %s" % comp)
            cur = e[2]
        return cur

    def mkdir_p(self, dotted):
        cur = self.root_lba
        for comp in dotted.lstrip(".").split("."):
            if not comp:
                continue
            cur = self.mkdir(cur, comp)
        return cur

    # ---- files ----
    def free_file(self, hdr_lba):
        raw = self.d.read_sect(hdr_lba, BLOCK_SECT)
        if struct.unpack_from("<I", raw, 0)[0] != MAGIC_FILE:
            self.free_block(hdr_lba)
            return
        cnt = struct.unpack_from("<I", raw, 28)[0]
        for i in range(min(cnt, MAX_EXTENTS)):
            lba, blocks = struct.unpack_from("<II", raw, 32 + i * 8)
            for b in range(blocks):
                self.free_block(lba + b * BLOCK_SECT)
        self.free_block(hdr_lba)

    def create_file(self, dir_lba, name, data):
        """mirror of fs_file_write: header block + extents, inline first 3K,
        MIME code detected and stored at header offset 992"""
        length = len(data)
        mime = mime_detect(data)
        extents = []
        if length > INLINE:
            need = (length - INLINE + BLOCK_SIZE - 1) // BLOCK_SIZE
            while need > 0 and len(extents) < MAX_EXTENTS:
                want = min(need, 64)
                blk, got = self.alloc_run(want)
                if blk is None:
                    if got == 0:
                        raise RuntimeError("disk full")
                    want = got
                    blk, _ = self.alloc_run(got)
                    if blk is None:
                        raise RuntimeError("disk full")
                for i in range(want):
                    self.bset(blk + i, 1)
                self.free_blocks -= want
                extents.append((blk * BLOCK_SECT, want))
                need -= want
            if need > 0:
                raise RuntimeError("file too fragmented")
        hdr_lba = self.alloc_block()
        raw = bytearray(BLOCK_SIZE)
        struct.pack_into("<8I", raw, 0, MAGIC_FILE, FS_VERSION, 1, length,
                         0, 0, 0, len(extents))
        for i, (lba, blocks) in enumerate(extents):
            struct.pack_into("<II", raw, 32 + i * 8, lba, blocks)
        struct.pack_into("<I", raw, MIME_OFF, mime)
        raw[1024:1024 + INLINE] = data[:INLINE].ljust(INLINE, b"\0")
        self.d.write_sect(hdr_lba, raw)
        done = min(length, INLINE)
        for lba, blocks in extents:
            for b in range(blocks):
                if done >= length:
                    break
                chunk = data[done:done + BLOCK_SIZE].ljust(BLOCK_SIZE, b"\0")
                self.d.write_sect(lba + b * BLOCK_SECT, chunk)
                done += BLOCK_SIZE
        self.dir_remove(dir_lba, name)          # overwrite semantics
        self.dir_insert(dir_lba, name, DIRENT_FILE, hdr_lba)
        return mime

    # ---- mount / format ----
    def save_super(self):
        raw = bytearray(SECT)
        struct.pack_into("<6I", raw, 0, MAGIC_SUPER, FS_VERSION, self.block_count,
                         self.bitmap_lba, self.root_lba, self.free_blocks)
        self.d.write_sect(SUPER_LBA, raw)

    def save_bitmap(self):
        n = self.bitmap_sectors()
        self.d.write_sect(self.bitmap_lba, self.bitmap[:n * SECT])

    def format(self):
        total = self.d.size() // BLOCK_SIZE
        self.block_count = min(total, 65536)
        self.bitmap_lba = 8
        self.root_lba = 0
        self.free_blocks = self.block_count
        self.bitmap = bytearray(8192)
        self.bset(0, 1)
        self.bset(1, 1)
        for s in range(self.bitmap_sectors()):
            self.bset((self.bitmap_lba + s) // BLOCK_SECT, 1)
        # keep the free count honest about the blocks marked above
        self.free_blocks = self.block_count - \
            sum(bin(b).count("1") for b in self.bitmap)
        root = self.alloc_block()
        trash = self.alloc_block()
        arch = self.alloc_block()
        self.dir_write(root, [])
        self.dir_write(trash, [])
        self.dir_write(arch, [])
        # hidden system dirs at root (dir_insert keeps them sorted)
        self.dir_insert(root, "archive", DIRENT_DIR, arch, HIDDEN)
        self.dir_insert(root, "trash", DIRENT_DIR, trash, HIDDEN)
        self.root_lba = root
        self.save_super()
        self.save_bitmap()

    def mount(self):
        raw = self.d.read_sect(SUPER_LBA)
        magic, ver, blocks, bitmap_lba, root_lba, free = struct.unpack_from("<6I", raw, 0)
        if magic != MAGIC_SUPER:
            raise RuntimeError("no KindOS filesystem on device; run 'install' first")
        if ver != FS_VERSION:
            raise RuntimeError("filesystem is v%d, installer speaks v%d; "
                               "re-run install to format" % (ver, FS_VERSION))
        self.block_count, self.bitmap_lba = blocks, bitmap_lba
        self.root_lba, self.free_blocks = root_lba, free
        self.bitmap = self.d.read_sect(bitmap_lba, self.bitmap_sectors())


# ================= system plan =================

def system_files(repo):
    """(dir, name, source path relative to repo root)"""
    plan = [
        (".kernel", "KERNEL", "kernel.elf"),
        (".kernel", "BOOT", "boot.S"),
        (".kernel", "LINKER", "linker.ld"),
        (".kernel", "GRUB", "grub.cfg"),
        (".kernel", "OBJCRT", "runtime/objcrt.o"),
        (".kernel", "MSGSEND", "runtime/objc_msgSend.o"),
    ]
    kdir = os.path.join(repo, "kernel")
    if os.path.isdir(kdir):
        for fn in sorted(os.listdir(kdir)):
            if fn.endswith(".o"):
                plan.append((".libraries", fn[:-2], os.path.join("kernel", fn)))
    return plan


def read_source(repo, rel):
    path = os.path.join(repo, rel)
    if not os.path.exists(path):
        raise RuntimeError("missing build output: %s (run make first)" % rel)
    with open(path, "rb") as f:
        return f.read()


def put_system(fs, repo, refresh=False):
    for d in SYSTEM_DIRS:
        fs.mkdir_p(d)
    for ddir, name, rel in system_files(repo):
        data = read_source(repo, rel)
        dir_lba = fs.resolve_dir(ddir)
        if refresh:
            old = fs.dir_find(dir_lba, name)
            if old and old[1] == DIRENT_FILE:
                fs.free_file(old[2])     # reclaim old blocks first
        mime = fs.create_file(dir_lba, name, data)
        print("  %s.%s  <-  %s (%d bytes, %s)"
              % (ddir, name, rel, len(data), mime_name(mime)))


def default_users():
    return ("root %08x A\n" % fnv1a("admin")).encode("ascii")


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("install", "update"):
        print(__doc__)
        sys.exit(2)
    cmd, dev = sys.argv[1], sys.argv[2]
    yes = "--yes" in sys.argv[3:]
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

    if cmd == "install":
        if not confirm("WARNING: '%s' will be FORMATTED and all data on it "
                       "destroyed. Continue?" % dev, yes):
            print("aborted.")
            return
        fs = FS(Disk(dev, create=True))
        fs.format()
        print("formatted KindOS-FS v%d" % FS_VERSION)
        put_system(fs, repo)
        fs.create_file(fs.root_lba, "USERS", default_users())
        print("  .USERS   <-  default admin root/admin")
        fs.save_super()
        fs.save_bitmap()
        print("install complete: %d blocks total, %d free"
              % (fs.block_count, fs.free_blocks))
    else:
        disk = Disk(dev)
        fs = FS(disk)
        fs.mount()
        print("mounted KindOS-FS v%d: %d blocks, %d free"
              % (FS_VERSION, fs.block_count, fs.free_blocks))
        if not confirm("update will refresh system files (.kernel.*, "
                       ".libraries.*) and keep all user data. Continue?", yes):
            print("aborted.")
            return
        put_system(fs, repo, refresh=True)
        fs.save_super()
        fs.save_bitmap()
        print("update complete: %d blocks free" % fs.free_blocks)


if __name__ == "__main__":
    main()
