#ifndef KOS_VM_H
#define KOS_VM_H

#include <types.h>
#include <fb.h>

/* Opaque: implemented as ObjC class TTerminal in vm.m */
typedef struct objc_object Vm;

Vm   *vm_create(void);
Vm   *vm_by_id(int n);
void  vm_close(Vm *vm, int kill);
void  vm_putc(Vm *vm, char c);
void  vm_write(Vm *vm, const char *s);
void  vm_printf(Vm *vm, const char *fmt, uint32_t a1, uint32_t a2, uint32_t a3);
void  vm_input_char(Vm *vm, char c);
void  vm_input_backspace(Vm *vm);
void  vm_input_enter(Vm *vm);

void  vm_focus_flip(void);
void  focus_click(Vm *vm);
Vm   *vm_focused(void);
Vm   *vm_at_point(int x, int y);

void  layout_new_fullscreen(Vm *vm);
void  layout_split_focused(Vm *new_vm);
void  compositor_paint(void);
void  vm_system_init(void);

/* per-VM login session state (lives in TTerminal, used by user.m) */
const char *vm_user_name(Vm *vm);
int   vm_user_logged(Vm *vm);
int   vm_user_admin(Vm *vm);
void  vm_set_user(Vm *vm, const char *name, int admin, int logged);

/* shell command dispatch (fs.m) */
void  vm_exec_shell(Vm *vm, const char *line);

#endif
