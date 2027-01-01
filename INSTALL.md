# KindOS86 installer (host side)

Host-side tool that writes a complete KindOS system onto a disk
(block device or image file). The in-OS installer (second ATA drive)
is planned; this one comes first.

## Usage

    make install DEV=/dev/xxx      # or: python3 tools/kindos.py install /dev/xxx
    make update  DEV=/dev/xxx     # or: python3 tools/kindos.py update  /dev/xxx

* "DEV" can be a block device (USB stick, needs root, destroys its data)
  or a raw image file (created at 16 MB if missing, e.g. disk.img).
* Both modes prompt before touching anything; "--yes" skips the prompt.
* Run "make" first: the installer copies the fresh kernel.elf and the
  built object files.

## What lands on the disk (FS v3)

| Path (as typed in KindOS) | Content |
|---|---|
| .kernel.KERNEL | boot/kernel image (kernel.elf) |
| .kernel.BOOT, .kernel.LINKER, .kernel.GRUB | boot sources + GRUB config |
| .kernel.OBJCRT, .kernel.MSGSEND | ObjC runtime objects |
| .libraries.* | all built C libraries (kernel/*.o) |
| .apps.libraries | dependencies of installed apps (empty) |
| .apps.binaries | installed app binaries (empty) |
| USERS | default admin root / admin |
| trash, archive | system dirs (hidden) |

All system directories carry the hidden flag: "ls" does not show them,
"ls -a" does. They are typed with the '.' path convention (root anchor +
separator), e.g. .apps.Tetris = root "apps" / "Tetris".

## install vs update

* install: formats the device (with confirmation), then writes
  everything above from scratch.
* update: mounts the existing filesystem, refreshes only the system
  files (.kernel.*, .libraries.*, freeing the old blocks), and leaves
  all user data and installed apps untouched.

## Boot note

KindOS boots via the GRUB ISO ("make iso" / "make run"); the kernel copy
in .kernel.KERNEL is for repair/updates. Writing the kernel raw at
sector 0 would collide with the superblock at sector 1; if you want
direct disk boot later, the superblock should move (e.g. to a reserved
area after the kernel image).
