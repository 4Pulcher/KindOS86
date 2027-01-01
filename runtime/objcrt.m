/* Freestanding ObjC runtime: classlist walk, ivar offsets, root class. */
#include <objc.h>
#include <types.h>
#include <string.h>

/* ---- kernel heap (bump allocator for objects) ---- */
static uint8_t heap[1 << 20];    /* 1 MiB */
static uint32_t heap_used = 0;

static id heap_alloc(uint32_t size) {
    size = (size + 7) & ~7u;
    if (heap_used + size > sizeof(heap)) return 0;
    id p = (id)&heap[heap_used];
    heap_used += size;
    memset(p, 0, size);
    return p;
}

/* ---- ABI structs (clang -fnext-runtime, i386, non-fragile ivars) ---- */

typedef struct {
    uint32_t flags;
    uint32_t instanceStart;
    uint32_t instanceSize;
    void    *ivarLayout;
    const char *name;
    void    *baseMethods;    /* method_list_t* */
    void    *baseProtocols;
    void    *ivars;          /* ivar_list_t* */
    void    *weakIvarLayout;
    void    *baseProperties;
} class_ro_t;

typedef struct {              /* method_list_t */
    uint32_t entsizeAndFlags;
    uint32_t count;
    /* method_t[]: { const char *name; const char *types; void *imp; } */
} method_list_t;

typedef struct {              /* ivar_list_t */
    uint32_t entsizeAndFlags;
    uint32_t count;
    /* ivar_t[]: { uint32_t *offset; const char *name; const char *type;
                    uint32_t alignment; uint32_t size; } */
} ivar_list_t;

typedef struct objc_class {
    struct objc_class *isa;
    struct objc_class *super;
    void *cacheBuckets;
    uint32_t cacheMaskOcc;
    class_ro_t *roData;        /* class_t: isa super cache(8) data */
} objc_class_t;

/* linker-provided bounds of the classlist section (see linker.ld) */
extern objc_class_t *__start_objc_classlist;
extern objc_class_t *__stop_objc_classlist;

static int classes = 0;

int objc_class_count(void) { return classes; }

/* selector comparison: strcmp (selectors are pre-registration C strings) */
int sel_eq(const char *a, const char *b) {
    return a && b && strcmp(a, b) == 0;
}

static void fix_class_ivars(objc_class_t *cls) {
    class_ro_t *ro = cls->roData;
    if (!ro || !ro->ivars) return;
    ivar_list_t *list = (ivar_list_t *)ro->ivars;
    uint32_t pos = ro->instanceStart;
    uint8_t *ent = (uint8_t *)list + 8;
    for (uint32_t i = 0; i < list->count; i++) {
        uint32_t **offp = (uint32_t **)ent;              /* ivar_t.offset */
        uint32_t size = *(uint32_t *)(ent + 16);          /* ivar_t.size */
        uint32_t align = *(uint32_t *)(ent + 12);
        uint32_t a = align ? align : 4;
        pos = (pos + a - 1) & ~(a - 1);
        **offp = pos;
        pos += size;
        ent += list->entsizeAndFlags & 0xFFFFu;   /* flags live in the high bits */
    }
    ro->instanceSize = pos;
}

void objc_runtime_init(void) {
    objc_class_t **p = &__start_objc_classlist;
    objc_class_t **end = &__stop_objc_classlist;
    for (; p < end; p++) {
        objc_class_t *cls = *p;
        if (!cls) continue;
        classes++;
        fix_class_ivars(cls);
        if (cls->isa) fix_class_ivars(cls->isa);   /* metaclass */
    }
}

/* ---- root class implementation ---- */

static id runtime_alloc(objc_class_t *cls) {
    class_ro_t *ro = cls->roData;
    if (!ro) return 0;
    id obj = heap_alloc(ro->instanceSize);
    if (!obj) return 0;
    obj->isa = (struct objc_class *)cls;
    return obj;
}

static void runtime_dealloc(id obj) { (void)obj; }   /* bump heap: no free (TODO) */

@implementation Object
+ (id)alloc   { return runtime_alloc((objc_class_t *)self); }
+ (id)new     { return [[self alloc] init]; }
- (id)init    { return self; }
- (id)retain  { return self; }
- (void)release {}
- (void)dealloc { runtime_dealloc(self); }
- (Class)class { return (Class)self->isa; }
@end
