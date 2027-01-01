#ifndef KOS_USER_H
#define KOS_USER_H

#include <types.h>
#include <vm.h>

/* user/admin management (kernel/user.m)
 * Users are stored as lines in /USERS: "name fnv1a_hash F"
 *   F = 'A' (admin) or 'U' (user). Default admin: root/admin.
 * TODO: real KDF + per-user salt when the crypto layer lands (Speck/XTEA).
 */
void user_init(void);                       /* after fs_mount */
int  user_cmd(Vm *vm, const char *line);    /* returns 1 if command handled */

int  user_logged_in(void);
int  user_is_admin(void);

#endif
