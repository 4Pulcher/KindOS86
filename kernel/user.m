/* User/admin management + RAM app installer.
 * Sessions are PER-VM: each terminal VM starts/stops its own user.
 * Commands: start (login), stop (logout), whoami, users, useradd, passwd,
 *           install, apps, handover to/from.
 * Each user gets a home directory ".name" (hidden, at root) containing
 * libraries, apps and binaries: typed as .name.libraries etc.
 * User names up to 32 chars; tokens up to 255 (FS v4 command strings).
 * install is admin-gated by the ACTING VM's session.
 * TODO: the "run" hook for installed apps waits for the on-the-fly compiler.
 */
#import <objc.h>
#import <types.h>
#import <string.h>
#import <vm.h>
#import <fs.h>
#import <user.h>

#define USERS_FILE  ".USERS"      /* root file USERS (leading '.' anchors root) */
#define MAX_USERS   16
#define UNAME_MAX   32
#define MAX_APPS    8
#define APP_BUF_SZ  (512 * 1024)

typedef struct { char name[UNAME_MAX + 1]; uint32_t hash; int admin; } user_t;
static user_t users[MAX_USERS];
static int    user_count = 0;

/* RAM system area for installed binaries */
static uint8_t app_buf[APP_BUF_SZ];
static uint32_t app_used = 0;
typedef struct { char name[FS_NAME_MAX + 1]; uint8_t *data; uint32_t len; } app_t;
static app_t apps[MAX_APPS];
static int   app_count = 0;

/* ================= helpers ================= */

static uint32_t fnv1a(const char *s) {
    uint32_t h = 2166136261u;
    while (*s) { h ^= (uint8_t)*s++; h *= 16777619u; }
    return h;
}

int user_vm_logged(Vm *vm) { return vm_user_logged(vm); }
int user_vm_admin(Vm *vm)  { return vm_user_admin(vm); }

static int str2int(const char *s) {
    int v = 0;
    while (*s >= '0' && *s <= '9') { v = v * 10 + (*s - '0'); s++; }
    return v;
}

/* build "a.b" into out (bounded); no strcat in the freestanding libc */
static void join2(char *out, const char *a, const char *b, int max) {
    int i = 0;
    for (; a[i] && i < max - 1; i++) out[i] = a[i];
    out[i++] = '.';
    for (int j = 0; b[j] && i < max; j++) out[i++] = b[j];
    out[i] = 0;
}

/* every user gets a home ".name" (hidden dir at root) with
 * libraries/apps/binaries inside: typed as .name.libraries etc. */
static void ensure_user_dir(const char *name) {
    if (!name[0]) return;
    char home[64];
    home[0] = '.';
    int i = 1;
    for (int j = 0; name[j] && i < 40; j++) home[i++] = name[j];
    home[i] = 0;
    if (!fs_mkdir(home, 1)) return;          /* hidden home at root */
    char sub[64];
    join2(sub, home, "libraries", sizeof(sub));  fs_mkdir(sub, 0);
    join2(sub, home, "apps", sizeof(sub));       fs_mkdir(sub, 0);
    join2(sub, home, "binaries", sizeof(sub));  fs_mkdir(sub, 0);
}

/* minimal sprintf: %x (a1) %c (a2) only; returns length written */
static int sprintf_local(char *out, const char *fmt, uint32_t a1, uint32_t a2) {
    char *o = out;
    for (const char *p = fmt; *p; p++) {
        if (*p == '%' && p[1] == 'x') {
            for (int s = 28; s >= 0; s -= 4) {
                int d = (a1 >> s) & 0xF;
                *o++ = (char)(d < 10 ? '0' + d : 'a' + d - 10);
            }
            p++;
        } else if (*p == '%' && p[1] == 'c') {
            *o++ = (char)a2;
            p++;
        } else *o++ = *p;
    }
    return (int)(o - out);
}

static uint8_t ubuf[4096];

static void users_save(void) {
    uint32_t off = 0;
    for (int i = 0; i < user_count && off < sizeof(ubuf) - 64; i++) {
        const char *nm = users[i].name;
        uint32_t l = 0;
        while (nm[l] && off + l < sizeof(ubuf) - 64) { ubuf[off + l] = (uint8_t)nm[l]; l++; }
        off += l;
        off += (uint32_t)sprintf_local((char *)ubuf + off, " %x %c\n",
                                       users[i].hash, users[i].admin ? 'A' : 'U');
    }
    fs_file_write(USERS_FILE, (const char *)ubuf, off);
}

static void users_load(void) {
    user_count = 0;
    int n = fs_file_read(USERS_FILE, ubuf, sizeof(ubuf) - 1);
    if (n <= 0) {
        /* first boot: default admin root/admin (change with passwd!) */
        strcpy(users[0].name, "root");
        users[0].hash = fnv1a("admin");
        users[0].admin = 1;
        user_count = 1;
        users_save();
        return;
    }
    ubuf[n] = 0;
    /* parse lines: name hash flag */
    char *p = (char *)ubuf;
    while (*p && user_count < MAX_USERS) {
        char *line = p;
        while (*p && *p != '\n') p++;
        if (*p) *p++ = 0;
        /* tokenize in place */
        char *tok[3]; int ti = 0;
        char *q = line;
        tok[0] = tok[1] = tok[2] = 0;
        while (*q && ti < 3) {
            while (*q == ' ') *q++ = 0;
            if (*q) { tok[ti++] = q; while (*q && *q != ' ' && *q != '\n') q++; }
        }
        if (tok[0] && tok[1]) {
            user_t *u = &users[user_count++];
            memset(u->name, 0, sizeof(u->name));
            for (int k = 0; k < UNAME_MAX && tok[0][k]; k++) u->name[k] = tok[0][k];
            u->hash = 0;
            for (const char *h = tok[1]; *h; h++) {
                int d = (*h >= '0' && *h <= '9') ? *h - '0' :
                        (*h >= 'a' && *h <= 'f') ? *h - 'a' + 10 : 0;
                u->hash = (u->hash << 4) | (uint32_t)d;
            }
            u->admin = (tok[2] && tok[2][0] == 'A') ? 1 : 0;
        }
    }
}

void user_init(void) {
    users_load();
}

/* ================= command handling ================= */

/* up to 6 tokens, each up to 255 chars (handover to <vm> <name> <pass>) */
static int tok_args(const char *line, char argv[6][FS_NAME_MAX + 1]) {
    int argc = 0, wi = 0;
    for (const char *p = line; *p && argc < 6; p++) {
        if (*p == ' ') { if (wi) { argv[argc][wi] = 0; argc++; wi = 0; } }
        else if (wi < FS_NAME_MAX) argv[argc][wi++] = *p;
    }
    if (wi) { argv[argc][wi] = 0; argc++; }
    return argc;
}

static user_t *find_user(const char *name) {
    for (int i = 0; i < user_count; i++)
        if (strcmp(users[i].name, name) == 0) return &users[i];
    return NULL;
}

int user_cmd(Vm *vm, const char *line) {
    char argv[6][FS_NAME_MAX + 1];
    memset(argv, 0, sizeof(argv));   /* missing args are empty strings, not wild pointers */
    int argc = tok_args(line, argv);
    if (argc < 1) return 0;
    const char *cmd = argv[0];

    /* start = login for THIS VM (login is an alias).
     * Starting while already started hands the VM over to the new user:
     * same memory, same shell state, only the identity changes.
     * Every login makes sure the user's home ".name" exists. */
    if (strcmp(cmd, "start") == 0 || strcmp(cmd, "login") == 0) {
        if (argc < 3) { vm_printf(vm, "usage: start name password\n", 0, 0, 0); return 1; }
        user_t *u = find_user(argv[1]);
        if (!u || u->hash != fnv1a(argv[2])) {
            vm_printf(vm, "start: login failed\n", 0, 0, 0);
            return 1;
        }
        int was = vm_user_logged(vm);
        vm_set_user(vm, u->name, u->admin, 1);
        ensure_user_dir(u->name);
        char home[64];
        home[0] = '.';
        int hi = 1;
        for (int j = 0; u->name[j] && hi < 40; j++) home[hi++] = u->name[j];
        home[hi] = 0;
        if (was)
            vm_printf(vm, "handed over to %s%s (same memory)\n",
                      (uint32_t)vm_user_name(vm),
                      (uint32_t)(vm_user_admin(vm) ? " (admin)" : ""), 0);
        else
            vm_printf(vm, "started as %s%s\n",
                      (uint32_t)vm_user_name(vm),
                      (uint32_t)(vm_user_admin(vm) ? " (admin)" : ""), 0);
        vm_printf(vm, "home: %s (.libraries .apps .binaries)\n", (uint32_t)home, 0, 0);
        return 1;
    }
    /* stop = logout for THIS VM only; other VMs keep their sessions */
    if (strcmp(cmd, "stop") == 0 || strcmp(cmd, "logout") == 0) {
        if (!vm_user_logged(vm)) { vm_printf(vm, "stop: not started\n", 0, 0, 0); return 1; }
        vm_set_user(vm, "", 0, 0);
        vm_printf(vm, "stopped (other VMs unaffected)\n", 0, 0, 0);
        return 1;
    }
    /* handover usage guard: argv[1] must exist before we strcmp it */
    if (strcmp(cmd, "handover") == 0) {
        if (argc < 2 || (strcmp(argv[1], "to") != 0 && strcmp(argv[1], "from") != 0)) {
            vm_printf(vm, "usage: handover to vm# name password | handover from vm# password\n", 0, 0, 0);
            return 1;
        }
    }
    /* handover to <vm#> <name> <pass>: start user <name> in VM#<vm#>.
     * The RECEIVER's password proves the identity installed there.
     * The target VM keeps its memory; any session it had is replaced. */
    if (strcmp(cmd, "handover") == 0 && strcmp(argv[1], "to") == 0) {
        if (argc < 5) {
            vm_printf(vm, "usage: handover to vm# name password\n", 0, 0, 0);
            return 1;
        }
        Vm *target = vm_by_id(str2int(argv[2]));
        if (!target) { vm_printf(vm, "handover: no VM %s\n", (uint32_t)argv[2], 0, 0); return 1; }
        user_t *u = find_user(argv[3]);
        if (!u || u->hash != fnv1a(argv[4])) {
            vm_printf(vm, "handover: receiver login failed\n", 0, 0, 0);
            return 1;
        }
        vm_set_user(target, u->name, u->admin, 1);
        ensure_user_dir(u->name);
        vm_printf(target, "session handed over to %s%s (same memory)\n",
                  (uint32_t)u->name, (uint32_t)(u->admin ? " (admin)" : ""), 0);
        vm_printf(vm, "vm%s now runs as %s\n",
                  (uint32_t)argv[2], (uint32_t)u->name, 0);
        return 1;
    }
    /* handover from <vm#> <pass>: adopt the started session of VM#<vm#>
     * into THIS VM. The OWNER's password proves the right to take it.
     * The session MOVES: the source VM is logged out, this VM takes it,
     * and this VM keeps its own memory. */
    if (strcmp(cmd, "handover") == 0 && strcmp(argv[1], "from") == 0) {
        if (argc < 4) {
            vm_printf(vm, "usage: handover from vm# password\n", 0, 0, 0);
            return 1;
        }
        Vm *source = vm_by_id(str2int(argv[2]));
        if (!source) { vm_printf(vm, "handover: no VM %s\n", (uint32_t)argv[2], 0, 0); return 1; }
        if (!vm_user_logged(source)) {
            vm_printf(vm, "handover: VM %s has no session\n", (uint32_t)argv[2], 0, 0);
            return 1;
        }
        user_t *u = find_user(vm_user_name(source));
        if (!u || u->hash != fnv1a(argv[3])) {
            vm_printf(vm, "handover: owner login failed\n", 0, 0, 0);
            return 1;
        }
        vm_set_user(vm, u->name, u->admin, 1);
        vm_set_user(source, "", 0, 0);
        vm_printf(source, "session taken over to another VM\n", 0, 0, 0);
        vm_printf(vm, "took over session of vm%s: now %s%s\n",
                  (uint32_t)argv[2], (uint32_t)u->name,
                  (uint32_t)(u->admin ? " (admin)" : ""));
        return 1;
    }
    if (strcmp(cmd, "whoami") == 0) {
        if (vm_user_logged(vm)) vm_printf(vm, "%s%s\n", (uint32_t)vm_user_name(vm),
                                         (uint32_t)(vm_user_admin(vm) ? " (admin)" : ""), 0);
        else vm_printf(vm, "not started\n", 0, 0, 0);
        return 1;
    }
    if (strcmp(cmd, "users") == 0) {
        if (!user_vm_admin(vm)) { vm_printf(vm, "users: admin only\n", 0, 0, 0); return 1; }
        for (int i = 0; i < user_count; i++)
            vm_printf(vm, "%s %s\n", (uint32_t)users[i].name,
                      (uint32_t)(users[i].admin ? "admin" : "user"), 0);
        return 1;
    }
    if (strcmp(cmd, "useradd") == 0) {
        if (!user_vm_admin(vm)) { vm_printf(vm, "useradd: admin only\n", 0, 0, 0); return 1; }
        if (argc < 3 || user_count >= MAX_USERS) {
            vm_printf(vm, "usage: useradd name password\n", 0, 0, 0);
            return 1;
        }
        if (find_user(argv[1])) { vm_printf(vm, "user exists\n", 0, 0, 0); return 1; }
        user_t *u = &users[user_count++];
        memset(u->name, 0, sizeof(u->name));
        strcpy(u->name, argv[1]);
        u->hash = fnv1a(argv[2]);
        u->admin = 0;
        users_save();
        ensure_user_dir(u->name);       /* new user: home .name ready */
        vm_printf(vm, "user %s added (home: .%s)\n", (uint32_t)u->name, (uint32_t)u->name, 0);
        return 1;
    }
    if (strcmp(cmd, "passwd") == 0) {
        if (!vm_user_logged(vm)) { vm_printf(vm, "passwd: start a session first\n", 0, 0, 0); return 1; }
        if (argc < 2) { vm_printf(vm, "usage: passwd newpassword\n", 0, 0, 0); return 1; }
        user_t *me = find_user(vm_user_name(vm));
        if (me) { me->hash = fnv1a(argv[1]); users_save(); vm_printf(vm, "password changed\n", 0, 0, 0); }
        return 1;
    }
    if (strcmp(cmd, "install") == 0) {
        if (!user_vm_admin(vm)) { vm_printf(vm, "install: admin only\n", 0, 0, 0); return 1; }
        if (argc < 2) { vm_printf(vm, "usage: install file\n", 0, 0, 0); return 1; }
        if (app_count >= MAX_APPS) { vm_printf(vm, "install: app table full\n", 0, 0, 0); return 1; }
        int n = fs_file_read(argv[1], app_buf + app_used, APP_BUF_SZ - app_used);
        if (n <= 0) { vm_printf(vm, "install: cannot read %s\n", (uint32_t)argv[1], 0, 0); return 1; }
        app_t *a = &apps[app_count++];
        memset(a->name, 0, sizeof(a->name));
        strcpy(a->name, argv[1]);
        a->data = app_buf + app_used;
        a->len = (uint32_t)n;
        app_used += ((uint32_t)n + 15) & ~15u;
        vm_printf(vm, "installed %s: %d bytes in RAM (run TODO: compiler hook)\n",
                  (uint32_t)a->name, a->len, 0);
        return 1;
    }
    if (strcmp(cmd, "apps") == 0) {
        if (!app_count) { vm_printf(vm, "no apps installed\n", 0, 0, 0); return 1; }
        for (int i = 0; i < app_count; i++)
            vm_printf(vm, "%s: %d bytes\n", (uint32_t)apps[i].name, apps[i].len, 0);
        return 1;
    }
    return 0;   /* not a user command */
}
