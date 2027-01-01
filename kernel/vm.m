/* Terminal VMs, split layout, compositor, shell — Objective-C layer.
 * Same C API as vm.h; internals are ObjC classes.
 * Each VM carries its own login session (user/logged/admin ivars),
 * so one VM can be started as admin while another stays anonymous.
 * Command input is a 32-bit-length string (buffer FS_CMD_MAX).
 */
#import <objc.h>
#import <types.h>
#import <string.h>
#import <fb.h>
#import <font.h>
#import <vm.h>
#import <fs.h>
#import <timer.h>

#define MAX_COLS 160
#define MAX_ROWS 64

/* ============ TTerminal : one terminal VM ============ */

@interface TTerminal : Object {
@public
    int   id;
    BOOL  alive;
    char  cells[MAX_ROWS][MAX_COLS];
    int   cur_x, cur_y;
    int   rows, cols;
    rect_t canvas;
    char  input[FS_CMD_MAX];   /* command string: u32 length + buffer */
    uint32_t input_len;
    char  user[33];            /* per-VM session: "" when not started */
    BOOL  logged, admin;
}
- (id)initWithId:(int)n;
- (void)putchar:(char)c;
- (void)write:(const char *)s;
- (void)printf:(const char *)fmt arg1:(uint32_t)a1 arg2:(uint32_t)a2 arg3:(uint32_t)a3;
- (void)inputChar:(char)c;
- (void)inputBackspace;
- (void)inputEnter;
@end

static struct Node {
    BOOL leaf;
    struct Node *l, *r;
    TTerminal *vm;
    int split, frac;
} node_pool[64];
static int node_used = 0;
static struct Node *root = NULL;
static TTerminal *focus = NULL;
static int next_id = 1;
static BOOL cursor_on = true;

@implementation TTerminal
- (id)initWithId:(int)n {
    self = [super init];
    if (self) {
        id = n;
        alive = YES;
        cur_x = cur_y = 0;
        input_len = 0;
        memset(cells, 0, sizeof(cells));
        user[0] = 0;
        logged = NO; admin = NO;
    }
    return self;
}

- (void)scroll {
    memmove(cells[0], cells[1], (MAX_ROWS - 1) * MAX_COLS);
    memset(cells[MAX_ROWS - 1], 0, MAX_COLS);
}

- (void)putchar:(char)c {
    if (c == '\n') { cur_x = 0; cur_y++; }
    else if (c == '\b') {
        if (cur_x > 0) cur_x--;
        else if (cur_y > 0) { cur_y--; cur_x = cols ? cols - 1 : MAX_COLS - 1; }
        return;
    } else {
        if (cur_x >= MAX_COLS) { cur_x = 0; cur_y++; }
        cells[cur_y][cur_x++] = c;
    }
    if (cur_y >= MAX_ROWS - 1) { [self scroll]; cur_y = MAX_ROWS - 2; }
}

- (void)write:(const char *)s {
    while (*s) [self putchar:*s++];
}

/* fixed-arg printf (max 3 args) for the freestanding runtime */
- (void)printf:(const char *)fmt arg1:(uint32_t)a1 arg2:(uint32_t)a2 arg3:(uint32_t)a3 {
    uint32_t args[3] = { a1, a2, a3 };
    int argi = 0;
    for (const char *p = fmt; *p; p++) {
        if (*p == '%') {
            p++;
            uint32_t v = argi < 3 ? args[argi++] : 0;
            if (*p == 's') [self write:(const char *)v];
            else if (*p == 'd') {
                int iv = (int)v; char buf[12]; int i = 11, neg = iv < 0;
                buf[i--] = 0;
                if (neg) iv = -iv;
                if (!iv) buf[i--] = '0';
                while (iv) { buf[i--] = '0' + iv % 10; iv /= 10; }
                if (neg) [self putchar:'-'];
                [self write:&buf[i + 1]];
            } else if (*p == 'x') {
                for (int s = 28; s >= 0; s -= 4) {
                    int d = (v >> s) & 0xF;
                    [self putchar:(char)(d < 10 ? '0' + d : 'a' + d - 10)];
                }
            } else if (*p == 'c') [self putchar:(char)v];
            else [self putchar:*p];
        } else [self putchar:*p];
    }
}

- (void)inputChar:(char)c {
    if (input_len < sizeof(input) - 1) {
        input[input_len++] = c;
        [self putchar:c];
    }
}

- (void)inputBackspace {
    if (input_len > 0) { input_len--; [self putchar:'\b']; }
}

- (void)inputEnter {
    input[input_len] = 0;
    [self putchar:'\n'];
    vm_exec_shell(self, input);   /* shell dispatch (fs.m) */
    input_len = 0;
    /* prompt shows this VM's session user, if started */
    if (logged)
        [self printf:"vm%d %s> " arg1:(uint32_t)id arg2:(uint32_t)user arg3:0];
    else
        [self printf:"vm%d> " arg1:(uint32_t)id arg2:0 arg3:0];
}
@end

/* ============ layout tree (kernel-style static pool) ============ */

static struct Node *node_alloc(void) {
    if (node_used >= 64) return NULL;
    struct Node *n = &node_pool[node_used++];
    n->leaf = true; n->l = n->r = NULL; n->vm = NULL; n->split = 0; n->frac = 128;
    return n;
}

static struct Node *node_find(struct Node *n, TTerminal *vm, struct Node **parent) {
    if (!n) return NULL;
    if (n->leaf && n->vm == vm) return n;
    struct Node *r = node_find(n->l, vm, parent);
    if (r) { if (parent && n->l == r) *parent = n; return r; }
    r = node_find(n->r, vm, parent);
    if (r) { if (parent && n->r == r) *parent = n; return r; }
    return NULL;
}

static void layout_remove(TTerminal *vm) {
    if (!root) return;
    struct Node *parent = NULL;
    struct Node *leaf = node_find(root, vm, &parent);
    if (!leaf) return;
    if (leaf == root) { root = NULL; return; }
    struct Node *sib = (parent->l == leaf) ? parent->r : parent->l;
    parent->leaf = sib->leaf; parent->vm = sib->vm;
    parent->l = sib->l; parent->r = sib->r;
    parent->split = sib->split; parent->frac = sib->frac;
}

/* ============ C-facing API ============ */

Vm *vm_create(void)  { return (Vm *)[[TTerminal alloc] initWithId:next_id++]; }
Vm *vm_by_id(int n) {
    for (int i = 0; i < node_used; i++) {
        TTerminal *t = node_pool[i].leaf ? node_pool[i].vm : NULL;
        if (t && t->alive && t->id == n) return (Vm *)t;
    }
    return NULL;
}
void vm_putc(Vm *vm, char c)   { [((TTerminal *)vm) putchar:c]; }
void vm_write(Vm *vm, const char *s) { [((TTerminal *)vm) write:s]; }
void vm_printf(Vm *vm, const char *fmt, uint32_t a1, uint32_t a2, uint32_t a3) {
    [((TTerminal *)vm) printf:fmt arg1:a1 arg2:a2 arg3:a3];
}
void vm_input_char(Vm *vm, char c)  { [((TTerminal *)vm) inputChar:c]; }
void vm_input_backspace(Vm *vm)     { [((TTerminal *)vm) inputBackspace]; }
void vm_input_enter(Vm *vm)         { [((TTerminal *)vm) inputEnter]; }
Vm *vm_focused(void) { return (Vm *)focus; }
void focus_click(Vm *vm) {
    TTerminal *t = (TTerminal *)vm;
    if (t && t->alive) focus = t;
}

/* per-VM session state (used by user.m: start/stop/passwd/admin gates) */
const char *vm_user_name(Vm *vm) { return ((TTerminal *)vm)->user; }
int  vm_user_logged(Vm *vm)      { return ((TTerminal *)vm)->logged; }
int  vm_user_admin(Vm *vm)       { return ((TTerminal *)vm)->logged && ((TTerminal *)vm)->admin; }
void vm_set_user(Vm *vm, const char *name, int adm, int logged_in) {
    TTerminal *t = (TTerminal *)vm;
    memset(t->user, 0, sizeof(t->user));
    for (int i = 0; i < 32 && name && name[i]; i++) t->user[i] = name[i];
    t->admin  = adm ? YES : NO;
    t->logged = logged_in ? YES : NO;
}

void vm_close(Vm *vm, BOOL kill) {
    TTerminal *t = (TTerminal *)vm;
    (void)kill; /* TODO: scheduler kill hook */
    layout_remove(t);
    if (focus == t) vm_focus_flip();
    if (focus == t) focus = NULL;
    t->alive = NO;
    if (!root) {
        Vm *fresh = vm_create();
        if (fresh) { layout_new_fullscreen(fresh); focus = (TTerminal *)fresh; }
    }
}

void layout_new_fullscreen(Vm *vm) {
    struct Node *n = node_alloc();
    if (!n) return;
    n->vm = (TTerminal *)vm;
    root = n;
    focus = (TTerminal *)vm;
}

void layout_split_focused(Vm *new_vm) {
    if (!focus) { layout_new_fullscreen(new_vm); return; }
    struct Node *parent = NULL;
    struct Node *leaf = node_find(root, focus, &parent);
    if (!leaf) return;
    struct Node *right = node_alloc();
    struct Node *left  = node_alloc();
    if (!right || !left) return;
    left->leaf = true; left->vm = leaf->vm;
    right->leaf = true; right->vm = (TTerminal *)new_vm;
    leaf->leaf = false; leaf->vm = NULL; leaf->l = left; leaf->r = right;
    leaf->split = 0; leaf->frac = 128;   /* vertical divider, new VM right */
    focus = (TTerminal *)new_vm;
}

void vm_focus_flip(void) {
    /* round-robin over the node pool's live VMs */
    TTerminal *first = NULL, *next = NULL;
    BOOL seen = false;
    for (int i = 0; i < node_used; i++) {
        TTerminal *t = NULL;
        if (node_pool[i].leaf) t = node_pool[i].vm;
        if (!t || !t->alive) continue;
        if (!first) first = t;
        if (!next) {
            if (seen) next = t;
            else if (t == focus) seen = true;
        }
    }
    if (next) focus = next;
    else if (first) focus = first;
}

Vm *vm_at_point(int x, int y) {
    for (int i = 0; i < node_used; i++) {
        TTerminal *t = node_pool[i].leaf ? node_pool[i].vm : NULL;
        if (!t || !t->alive) continue;
        rect_t *c = &t->canvas;
        if (x >= c->x && x < c->x + c->w && y >= c->y && y < c->y + c->h)
            return (Vm *)t;
    }
    return NULL;
}

/* ============ compositor ============ */

#define BORDER 2

static void paint_node(struct Node *n, rect_t r) {
    if (!n) return;
    if (n->leaf) {
        TTerminal *vm = n->vm;
        if (!vm || !vm->alive) { fb_fillrect(&r, COL_BG); return; }
        rect_t inner = { r.x + BORDER, r.y + BORDER,
                         r.w - 2 * BORDER, r.h - 2 * BORDER };
        vm->canvas = inner;
        vm->rows = inner.h / FONT_H; if (vm->rows > MAX_ROWS) vm->rows = MAX_ROWS;
        vm->cols = inner.w / FONT_W; if (vm->cols > MAX_COLS) vm->cols = MAX_COLS;

        uint32_t bc = (vm == focus) ? COL_BORDER_HI : COL_BORDER;
        fb_draw_hline(r.x, r.y, r.w, bc);
        fb_draw_hline(r.x, r.y + r.h - 1, r.w, bc);
        fb_draw_vline(r.x, r.y, r.h, bc);
        fb_draw_vline(r.x + r.w - 1, r.y, r.h, bc);

        fb_fillrect(&inner, COL_BG);
        for (int row = 0; row < vm->rows; row++)
            for (int col = 0; col < vm->cols; col++)
                if (vm->cells[row][col])
                    fb_draw_glyph(inner.x + col * FONT_W, inner.y + row * FONT_H,
                                   vm->cells[row][col], COL_FG, COL_BG);

        if (vm == focus && cursor_on && vm->cur_y < vm->rows && vm->cur_x < vm->cols) {
            rect_t c = { inner.x + vm->cur_x * FONT_W,
                          inner.y + vm->cur_y * FONT_H, FONT_W, FONT_H };
            fb_fillrect(&c, COL_CURSOR);
        }
    } else {
        int off = (r.w * n->frac) / 256;
        rect_t l = { r.x, r.y, off, r.h };
        rect_t rr = { r.x + off, r.y, r.w - off, r.h };
        fb_draw_vline(r.x + off, r.y, r.h, COL_BORDER);
        paint_node(n->l, l);
        paint_node(n->r, rr);
    }
}

void compositor_paint(void) {
    static uint32_t last_tick = 0;
    uint32_t t = timer_ticks();
    if (t != last_tick) { last_tick = t; cursor_on = (t / 20) % 2 == 0; }

    pointer_hide();
    rect_t full = { 0, 0, fb_width(), fb_height() };
    paint_node(root, full);
    pointer_show(pointer_x(), pointer_y());
}

void vm_system_init(void) {
    memset(node_pool, 0, sizeof(node_pool));
    Vm *first = vm_create();
    layout_new_fullscreen(first);
    vm_printf(first, "KOS 0.2 - Objective-C edition (i386)\n", 0, 0, 0);
    vm_printf(first, "Classes loaded: %d\n", objc_class_count(), 0, 0);
    vm_printf(first, "Super+Tab flip | Super+Home new | Super+Insert split | "
                     "Super+End close | Super+Delete kill\n", 0, 0, 0);
    vm_printf(first, "Type 'help'. Paths: '.' = root + separator "
                     "(.apps.Tetris); names 0-255; ls -a shows hidden\n", 0, 0, 0);
    vm_printf(first, "Sessions are per-VM: start name pass | stop | "
                     "handover to/from vm\n", 0, 0, 0);
    vm_printf(first, "vm%d> ", ((TTerminal *)first)->id, 0, 0);
}
