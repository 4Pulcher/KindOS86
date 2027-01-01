/* Framebuffer renderer + mouse sprite (C). */
#include <types.h>
#include <string.h>
#include <fb.h>
#include <font.h>
#include <multiboot.h>

static uint32_t *fb_base = 0;
static int fb_w = 0, fb_h = 0, fb_bpp = 0;
static uint32_t fb_pitch = 0;

#define PTR_W 10
#define PTR_H 16
static uint32_t ptr_saved[PTR_W * PTR_H];
static int ptr_visible = 0, ptr_x = 0, ptr_y = 0;

static const uint8_t ptr_sprite[PTR_H][PTR_W] = {
    {2,0,0,0,0,0,0,0,0,0},{2,2,0,0,0,0,0,0,0,0},{2,1,2,0,0,0,0,0,0,0},
    {2,1,1,2,0,0,0,0,0,0},{2,1,1,1,2,0,0,0,0,0},{2,1,1,1,1,2,0,0,0,0},
    {2,1,1,1,1,1,2,0,0,0},{2,1,1,1,1,1,1,2,0,0},{2,1,1,1,1,1,1,1,2,0},
    {2,1,1,1,1,1,1,1,1,2},{2,1,1,1,1,1,1,2,2,2},{2,1,1,1,1,2,2,2,0,0},
    {2,1,1,2,2,2,2,0,0,0},{2,1,2,2,2,0,0,0,0,0},{2,2,2,0,0,0,0,0,0,0},
    {2,2,0,0,0,0,0,0,0,0},
};

int fb_width(void)  { return fb_w; }
int fb_height(void) { return fb_h; }

int fb_init(const void *vbe_mode_info_phys) {
    const vbe_mode_info_t *mi = (const vbe_mode_info_t *)vbe_mode_info_phys;
    if (mi->phys_base == 0 || (mi->bpp != 32 && mi->bpp != 16)) return 0;
    fb_base = (uint32_t *)mi->phys_base;
    fb_w = mi->x_res; fb_h = mi->y_res; fb_bpp = mi->bpp; fb_pitch = mi->pitch;
    return 1;
}

void fb_putpixel(int x, int y, uint32_t color) {
    if (x < 0 || y < 0 || x >= fb_w || y >= fb_h) return;
    if (fb_bpp == 16) {
        uint16_t c = ((color >> 8) & 0xF800) | ((color >> 5) & 0x07E0) | ((color >> 3) & 0x1F);
        *(volatile uint16_t *)((uint8_t *)fb_base + y * fb_pitch + x * 2) = c;
    } else {
        *(volatile uint32_t *)((uint8_t *)fb_base + y * fb_pitch + x * 4) = color;
    }
}

static uint32_t fb_getpixel(int x, int y) {
    if (x < 0 || y < 0 || x >= fb_w || y >= fb_h) return 0;
    if (fb_bpp == 16)
        return *(volatile uint16_t *)((uint8_t *)fb_base + y * fb_pitch + x * 2);
    return *(volatile uint32_t *)((uint8_t *)fb_base + y * fb_pitch + x * 4);
}

static void fb_putraw(int x, int y, uint32_t color) {
    /* restore a previously saved pixel value byte-exactly */
    if (x < 0 || y < 0 || x >= fb_w || y >= fb_h) return;
    if (fb_bpp == 16)
        *(volatile uint16_t *)((uint8_t *)fb_base + y * fb_pitch + x * 2) = (uint16_t)color;
    else
        *(volatile uint32_t *)((uint8_t *)fb_base + y * fb_pitch + x * 4) = color;
}

void fb_fillrect(const rect_t *r, uint32_t color) {
    for (int y = r->y; y < r->y + r->h; y++)
        for (int x = r->x; x < r->x + r->w; x++)
            fb_putpixel(x, y, color);
}

void fb_draw_hline(int x, int y, int w, uint32_t color) {
    for (int i = 0; i < w; i++) fb_putpixel(x + i, y, color);
}
void fb_draw_vline(int x, int y, int h, uint32_t color) {
    for (int i = 0; i < h; i++) fb_putpixel(x, y + i, color);
}

void fb_draw_glyph(int x, int y, char c, uint32_t fg, uint32_t bg) {
    if (c < 32 || c > 126) c = '?';
    const uint8_t *g = font8x16[(uint8_t)(c - 32)];
    for (int gy = 0; gy < FONT_H; gy++) {
        uint8_t bits = g[gy];
        for (int gx = 0; gx < FONT_W; gx++)
            fb_putpixel(x + gx, y + gy, (bits & (0x80 >> gx)) ? fg : bg);
    }
}

static void ptr_restore(void) {
    for (int dy = 0; dy < PTR_H; dy++)
        for (int dx = 0; dx < PTR_W; dx++) {
            int x = ptr_x + dx, y = ptr_y + dy;
            if (x >= 0 && y >= 0 && x < fb_w && y < fb_h)
                fb_putraw(x, y, ptr_saved[dy * PTR_W + dx]);
        }
}

static void ptr_draw_save(void) {
    for (int dy = 0; dy < PTR_H; dy++)
        for (int dx = 0; dx < PTR_W; dx++) {
            int x = ptr_x + dx, y = ptr_y + dy;
            if (x < 0 || y < 0 || x >= fb_w || y >= fb_h) continue;
            ptr_saved[dy * PTR_W + dx] = fb_getpixel(x, y);
            uint8_t s = ptr_sprite[dy][dx];
            if (s == 2) fb_putpixel(x, y, RGB(0xFF,0xFF,0xFF));
            else if (s == 1) fb_putpixel(x, y, RGB(0,0,0));
        }
}

void pointer_hide(void) { if (ptr_visible) { ptr_restore(); ptr_visible = 0; } }
void pointer_show(int x, int y) { ptr_x = x; ptr_y = y; ptr_draw_save(); ptr_visible = 1; }
void pointer_move(int x, int y) {
    if (ptr_visible) ptr_restore();
    ptr_x = x; ptr_y = y;
    ptr_draw_save();
    ptr_visible = 1;
}
int pointer_x(void) { return ptr_x; }
int pointer_y(void) { return ptr_y; }
