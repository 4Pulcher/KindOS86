#ifndef KOS_TYPES_H
#define KOS_TYPES_H

typedef unsigned char  uint8_t;
typedef unsigned short uint16_t;
typedef unsigned int   uint32_t;
typedef signed char    int8_t;
typedef short          int16_t;
typedef int            int32_t;

typedef uint32_t size_t;
typedef int32_t  ssize_t;
typedef uint32_t paddr_t;
typedef uint32_t vaddr_t;

#define NULL ((void *)0)

#ifndef KOS_OBJC_LANG
#define bool  int
#define true  1
#define false 0
#endif

static inline uint16_t inw(uint16_t port)  { uint16_t v; __asm volatile("inw %w1,%0":"=a"(v):"Nd"(port)); return v; }
static inline uint32_t inl(uint16_t port) { uint32_t v; __asm volatile("inl %w1,%0":"=a"(v):"Nd"(port)); return v; }
static inline void outw(uint16_t port, uint16_t v)  { __asm volatile("outw %0,%w1"::"a"(v),"Nd"(port)); }
static inline void outl(uint16_t port, uint32_t v) { __asm volatile("outl %0,%w1"::"a"(v),"Nd"(port)); }

#endif
