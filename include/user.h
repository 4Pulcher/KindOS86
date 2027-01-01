#ifndef KOS_USER_H
#define KOS_USER_H

#include <types.h>
#include <vm.h>

/* user/admin management (kernel/user.m)
 * Users are stored as lines in USERS at root (path ".USERS"):
 *   "name fnv1a_hash F", F = 'A' (admin) or 'U' (user).
 * Default admin: root/admin. User names up to 16 chars.
 * Sessions are PER-VM: every terminal VM has its own login state.
 *   start = login, stop = logout (login/logout still work as aliases).
 *   start while already started hands the VM over to the new user
 *   (same memory, no shell state cleared).
 * TODO: real KDF + per-user salt when the crypto layer lands (Speck/XTEA).
 */
void user_init(void);                       /* after fs_mount */
int  user_cmd(Vm *vm, const char *line);    /* returns 1 if command handled */

int  user_vm_logged(Vm *vm);                /* this VM has a started session */
int  user_vm_admin(Vm *vm);                 /* this VM's session is an admin */

#endif
