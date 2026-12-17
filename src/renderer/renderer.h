#ifndef RENDERER_H
#define RENDERER_H

#include <SDL3/SDL.h>
#include <stdint.h>
#include <stdbool.h>

#if defined(__GNUC__) || defined(__clang__)
#define UNUSED __attribute__((__unused__))
#else
#define UNUSED
#endif

#define RECT_TYPE double

#define FONT_FALLBACK_MAX 10
#define MAX_POLY_POINTS 0xFFFF
typedef struct RenFont RenFont;
typedef struct RenAtlas RenAtlas;
typedef struct GlyphMetric GlyphMetric;
typedef enum { FONT_HINTING_NONE, FONT_HINTING_SLIGHT, FONT_HINTING_FULL } ERenFontHinting;
typedef enum { FONT_ANTIALIASING_NONE, FONT_ANTIALIASING_GRAYSCALE, FONT_ANTIALIASING_SUBPIXEL } ERenFontAntialiasing;
typedef enum { FONT_STYLE_BOLD = 1, FONT_STYLE_ITALIC = 2, FONT_STYLE_UNDERLINE = 4, FONT_STYLE_SMOOTH = 8, FONT_STYLE_STRIKETHROUGH = 16 } ERenFontStyle;
typedef enum { FONT_FAMILY, FONT_SUBFAMILY, FONT_ID, FONT_FULLNAME, FONT_VERSION, FONT_PSNAME, FONT_TFAMILY, FONT_TSUBFAMILY, FONT_WWSFAMILY, FONT_WWSSUBFAMILY, FONT_SAMPLETEXT } EFontMetaTag;
typedef enum { POLY_CONTROL_CONIC = 0, POLY_CONTROL_CUBIC = 0b10, POLY_NORMAL = 0b01 } ERenBezierPointType;
typedef struct { uint8_t b, g, r, a; } RenColor;
typedef struct { int x, y; ERenBezierPointType tag; } RenPoint;
typedef struct { RECT_TYPE x, y, width, height; } RenRect;
typedef struct { double offset; } RenTab;
typedef struct { SDL_Surface *surface; } RenSurface;
typedef struct { EFontMetaTag tag; char *value; size_t len; } FontMetaData;
typedef struct {
  RenAtlas *atlas;
  SDL_Surface *surface;
  GlyphMetric *metric;
  RenColor color;
  int dst_x, dst_y;
  int src_x, src_y;
  int width, height;
  unsigned char format;
} RenGlyphDraw;
typedef bool (*RenGlyphDrawFn)(void *userdata, const RenGlyphDraw *glyph);

struct RenWindow;
typedef struct RenWindow RenWindow;

RenFont* ren_font_load(const char *filename, float size, ERenFontAntialiasing antialiasing, ERenFontHinting hinting, unsigned char style, bool ligatures, bool system_fallback);
RenFont* ren_font_copy(RenFont* font, float size, ERenFontAntialiasing antialiasing, ERenFontHinting hinting, int style, int ligatures, int system_fallback);
const char* ren_font_get_path(RenFont *font);
void ren_font_free(RenFont *font);
void ren_font_reset_loaded_atlases(void);
int ren_font_get_metadata(const char *path, FontMetaData **data, int *count, bool *monospaced);
int ren_font_group_get_tab_size(RenFont **font);
bool ren_font_group_has_ligatures(RenFont **fonts);
int ren_font_group_get_height(RenFont **font);
int ren_font_group_get_style(RenFont **font);
int ren_font_group_get_underline_thickness(RenFont **font);
float ren_font_group_get_size(RenFont **font);
void ren_font_group_set_size(RenFont **font, float size);
void ren_font_group_set_tab_size(RenFont **font, int n);
double ren_font_group_get_width(RenFont **font, const char *text, size_t len, RenTab tab, int *x_offset);
/* Conservative ink bounds, including fallback glyphs and decorations. */
RenRect ren_font_group_get_text_bounds(RenFont **fonts, double x, double y, double width);
double ren_draw_text(RenSurface *rs, RenFont **font, const char *text, size_t len, float x, float y, RenColor color, RenTab tab);
double ren_draw_text_cb(RenSurface *rs, RenFont **font, const char *text, size_t len, float x, float y, RenColor color, RenTab tab, RenGlyphDrawFn glyph_fn, void *userdata);
double ren_draw_text_cb_ex(RenSurface *rs, RenFont **font, const char *text, size_t len, float x, float y, RenColor color, RenTab tab, RenGlyphDrawFn glyph_fn, void *userdata, bool draw_decorations);

void ren_draw_rect(RenSurface *rs, RenRect rect, RenColor color, bool replace);

void ren_draw_canvas(RenSurface *rs, SDL_Surface *surface, int x, int y);

void ren_draw_pixels(RenSurface *rs, RenRect rect, const char* bytes, size_t len);

// function to draw polygons and curves
typedef void (*RenPolySpanFn)(void *userdata, const SDL_Rect *span, uint8_t coverage);
int ren_poly_cbox(RenPoint *points, int npoints, RenRect *cbox);
bool ren_draw_poly_cb(RenSurface *rs, RenPoint *points, unsigned short npoints, RenColor color,
                      RenPolySpanFn span_fn, void *userdata);
void ren_draw_poly(RenSurface *rs, RenPoint *points, unsigned short npoints, RenColor color);

int video_init(void);
int ren_init(void);
void ren_free(void);
RenWindow* ren_create(SDL_Window *win);
void ren_destroy(RenWindow* window_renderer);
void ren_resize_window(RenWindow *window_renderer);
void ren_set_clip_rect(RenSurface *rs, RenRect rect);
void ren_get_size(RenSurface *rs, int *x, int *y);
size_t ren_get_window_list(RenWindow ***window_list_dest);
RenWindow* ren_find_window(SDL_Window *window);
RenWindow* ren_find_window_from_id(uint32_t id);
RenWindow* ren_get_target_window(void);
void ren_set_target_window(RenWindow *window);

#endif
