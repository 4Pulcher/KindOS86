#ifndef KOS_FB_H
#define KOS_FB_H

#include <types.h>

#define RGB(r,g,b) (((r)<<16)|((g)<<8)|(b))

#define COL_BG        RGB(0x0A,0x0A,0x0C)
#define COL_FG        RGB(0xC8,0xC8,0xC8)
#define COL_BORDER    RGB(0x33,0x55,0x88)
#define COL_BORDER_HI RGB(0x66,0x99,0xFF)
#define COL_CURSOR    RGB(0xE0,0xE0,0xE0)

typedef struct { int x, y, w, h; } rect_t;

int  fb_init(const void *vbe_mode_info_phys);
void fb_putpixel(int x, int y, uint32_t color);
void fb_fillrect(const rect_t *r, uint32_t color);
void fb_draw_hline(int x, int y, int w, uint32_t color);
void fb_draw_vline(int x, int y, int h, uint32_t color);
void fb_draw_glyph(int x, int y, char c, uint32_t fg, uint32_t bg);
int  fb_width(void);
int  fb_height(void);

void pointer_hide(void);
void pointer_show(int x, int y);
void pointer_move(int x, int y);
int  pointer_x(void);
int  pointer_y(void);

#endif
