# KOS — Objective-C edition, 32-bit x86
# Needs: clang (ObjC capable), GNU make, python3,
# grub-pc-bin + xorriso + mtools for the ISO, qemu-system-x86 to run.
CC      ?= clang
LD      ?= ld
CFLAGS   = -m32 -ffreestanding -fno-pic -fno-stack-protector -fno-builtin \
           -fno-omit-frame-pointer -fno-asynchronous-unwind-tables \
           -Wall -Wextra -O1 -Iinclude \
           -fno-objc-arc -fno-objc-exceptions -fno-rtti
LDFLAGS  = -m elf_i386 -T linker.ld -nostdlib

OBJS = boot.o kernel/stubs.o kernel/kmain.o kernel/gdt.o kernel/idt.o \
       kernel/timer.o kernel/kbd.o kernel/mouse.o kernel/fb.o \
       kernel/font.o kernel/string.o kernel/ata.o kernel/fs.o \
       kernel/user.o kernel/vm.o runtime/objc_msgSend.o runtime/objcrt.o

DEV ?= disk.img

all: kernel.elf

kernel.elf: $(OBJS) linker.ld
	$(LD) $(LDFLAGS) -o $@ $(OBJS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

%.o: %.m
	$(CC) $(CFLAGS) -fnext-runtime -c $< -o $@

%.o: %.S
	$(CC) -m32 -c $< -o $@

disk.img:
	dd if=/dev/zero of=$@ bs=1M count=16 status=none

iso: kernel.elf
	mkdir -p iso/boot/grub
	cp kernel.elf iso/boot/
	cp grub.cfg iso/boot/grub/
	grub-mkrescue -o kos.iso iso

run: iso disk.img
	qemu-system-i386 -cdrom kos.iso -hda disk.img -m 128M -vga std

install: all
	python3 tools/kindos.py install $(DEV)

update: all
	python3 tools/kindos.py update $(DEV)

clean:
	rm -f $(OBJS) kernel.elf kos.iso

.PHONY: all iso run clean install update
