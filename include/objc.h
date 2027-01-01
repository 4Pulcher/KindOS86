/* Minimal freestanding Objective-C runtime — types & root class.
 * Targets clang -fnext-runtime on i386 ELF, non-fragile ivars, MRR only
 * (no ARC, no exceptions, no protocols/categories/properties).
 */
#ifndef KOS_OBJC_H
#define KOS_OBJC_H

#include <types.h>

typedef struct objc_object { struct objc_class *isa; } *id;
typedef struct objc_class *Class;
typedef const char *SEL;         /* pre-registration: selectors are plain strings */

#define YES true
#define NO  false
typedef int BOOL;

extern id objc_msgSend(id self, SEL sel, ...);

/* Everything inherits from Object; +alloc/-init/-dealloc live here. */
@interface Object
+ (id)alloc;
+ (id)new;
- (id)init;
- (id)retain;
- (void)release;
- (void)dealloc;
- (Class)class;
@end

/* C-callable runtime entry points */
void objc_runtime_init(void);     /* walk classlist, fix ivar offsets */
int  objc_class_count(void);      /* diagnostics */

#endif
