# KindOS86 — 32-bit x86 hobby kernel in Objective-C

Custom kernel, VBE graphics terminals (VMs with Super-key layout chords),
free-roaming PS/2 mouse, a hand-rolled freestanding Objective-C runtime,
a custom filesystem with hard links, trash/archive, defrag and debug
commands, plus user/admin management and an admin-only RAM app installer.
Apps-on-disk-are-source design: the shell is where the on-the-fly
compiler will plug in.

## Build & run

Needs: "clang" (Objective-C capable), "grub-pc-bin", "xorriso", "mtools",
"qemu-system-x86".

    make run     # builds kos.iso + blank disk image, boots in QEMU

## Architecture

    boot.S              Multiboot header + entry (GRUB, VBE 1024x768x32)
    kernel/stubs.S      48 interrupt stubs (pusha/call/iret)
    kernel/kmain.m      bring-up: GDT/IDT/PIT, kbd, mouse, ObjC runtime, FS, users
    kernel/gdt.c        flat GDT          } C driver layer
    kernel/idt.c        IDT + PIC remap   }
    kernel/timer.c      PIT 100Hz         }
    kernel/kbd.c        PS/2 keyboard + Super chords
    kernel/mouse.c      PS/2 mouse, free-roaming pointer, click focus
    kernel/fb.c         framebuffer: rects, glyphs, pointer sprite
    kernel/font.c       generated 8x16 font
    runtime/objc_msgSend.S   i386 objc_msgSend (strcmp method lookup, no cache)
    runtime/objcrt.m         classlist walk, ivar offsets, root class Object
    kernel/vm.m        TTerminal class: terminal VMs, split layout, compositor
    kernel/ata.m       TAtaDrive class: ATA PIO (primary master, 28-bit LBA)
    kernel/fs.m        KOS-FS: bitmap, chained dir listings, extent files,
                       links, trash/.archive, defrag, debug; shell commands
    kernel/user.m      user/admin management + RAM app installer

## Objective-C runtime notes (important)

- Targets clang "-fnext-runtime" on i386 ELF, **manual retain/release**
  (no ARC), no exceptions, no protocols/categories/properties.
- "objc_msgSend" is hand-written assembly; method lookup walks class
  ro-data by strcmp (selectors are plain strings, no uniquing yet).
- Classes register from the ".objc_classlist" section; the runtime fills
  non-fragile ivar offsets from each class_ro_t.
- **Caveat**: recent clang versions may emit "relative" (small) method
  lists instead of the classic 12-byte absolute method_t this runtime
  expects. If no classes are found at boot ("Classes loaded: 0"), try an
  older clang or adjust the runtime; the count is printed so this is easy
  to diagnose.
- The kernel heap is a 1 MiB bump allocator in runtime/objcrt.m (no free
  yet: terminal VMs live for the session).

## Keyboard chords (Super = GUI key; Ctrl+Alt+<key> as fallback)

    Super+Tab     flip between VMs
    Super+Home    new VM (fullscreen)
    Super+Insert  split screen, new VM at right
    Super+End     graceful close
    Super+Delete  kill

Mouse walks the whole screen; click a pane to focus it.

## Filesystem (spec frozen)

- 4KB blocks everywhere; kernel at LBA 0, superblock at sector 1,
  free-space bitmap, chained directory listings (254 sorted 16-byte
  entries, slot 255 = chain pointer), files = 1KB header + 3KB inline data,
  extent list in the header (max 120 extents), first block anchored.
- Hard links via refcount; ".trash"/".archive" are plain directories;
  "destroy" frees data even with other links (magic zeroed -> dangling).

## Users & permissions

- Users are stored as lines in /USERS: "name fnv1a_hash A|U".
- Default admin on first boot: **root / admin** (change it with passwd!).
- Passwords hashed with FNV-1a for now; TODO: real KDF (salted) once the
  crypto layer lands.
- Admin-only commands: users, useradd, install.
- install: loads a file from the FS into a 512KB RAM system area;
  "apps" lists what is installed. The "run" hook for installed binaries
  is the on-the-fly compiler TODO.

## Shell commands

    FS:    ls | cd | read f | write f text | link a b | copy a b | move a dir
           delete f | trash f | restore f | destroy f | defrag [-n]
           debug stat|bitmap|check | format
    Users: login name pass | logout | whoami | passwd p | users | useradd n p
           install f (admin) | apps

## TODO blanks

- On-the-fly compiler: vm_exec_shell() in fs.m is the hook point;
  installed RAM apps get their run/execute entry from it
- Scheduler (VMs are single-task; no preemptive tasks yet)
- Encryption: FS_ENCRYPT per-sector cipher (XTEA/Speck), header included;
  salted password hashes
- ".." directory entries, parent tracking
- emptytrash per-link destroy, debug fix/trace, IDE DMA, wheel scrollback
