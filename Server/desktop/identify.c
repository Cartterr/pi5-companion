// Answers "Identify" on this Pi's own screen. The desktop dims, a ring runs out from the middle and inks the drawing
// the phone shows, then the ink turns to dust. After six seconds nothing is left.
//   identify [name of the phone]
//   identify --png <seconds> <file> [name of the phone]     one moment as a picture, no desktop needed
#define _GNU_SOURCE
#include <cairo.h>
#include <limits.h>
#include <locale.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/signalfd.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <wchar.h>
#include <wctype.h>
#include "protocols.h"

typedef struct { float x, y, z; } v3;                       // millimetres, y up, z towards the HDMI side
typedef struct { float x, y; } v2;                          // pixels
typedef struct { float x, y, r, seed, tone, px, py, a; bool grid; } dot;
typedef struct { float near, far; bool inked, now; } tile;

enum { TILE = 16 };
static const unsigned INK = 0xdfe6f0, MINT = 0x71e5c4, PAPER = 0x0a0d12;
static const float LIFE = 6, RINGEND = 2.4f, LEAVE = 4.4f;  // seconds
static const float BAND = 74, DEPTH = 110;                  // design pixels behind the front until ink has settled and its mint is gone
static const float PITCH = 2.1f;                            // millimetres between dots

static int W, H, across, down, ndots;
static float U, CX, CY, reach;                              // one design pixel (1920 by 1080), the middle, the farthest ink
static cairo_t *solid, *inked;                              // what hides, and the ink on top of it
static uint32_t *solids, *inks;
static uint8_t *dash;                                       // how whole a line must be before it covers this pixel
static uint16_t *radius;                                    // from the middle, in sixteenths of a pixel
static dot *dots;
static tile *tiles;
enum { LAG = 441 };
static struct { uint16_t body, line, nib; } trail[LAG];     // how far things have settled, from the front back to DEPTH

static void die(const char *why) { fprintf(stderr, "%s\n", why); exit(1); }
static float sq(float x) { return x * x; }
static float clamp(float x) { return x < 0 ? 0 : x > 1 ? 1 : x; }
static float ease(float x) { x = clamp(x); return x * x * x * (x * (x * 6 - 15) + 10); }
static float ramp(float t, float from, float to) { return ease((t - from) / (to - from)); }

// MARK: Premultiplied colour

static inline uint32_t fade(uint32_t c, uint32_t a) {       // a is 0 to 256
    return ((c & 0xff00ff) * a >> 8 & 0xff00ff) | ((c >> 8 & 0xff00ff) * a & 0xff00ff00);
}
static inline uint32_t tint(unsigned rgb, float a) { return fade(0xff000000 | rgb, 256 * clamp(a) + .5f); }
static inline uint32_t over(uint32_t under, uint32_t c) { return c + fade(under, 256 - (c >> 24) - (c >> 31)); }

// MARK: The drawing

static float lift;                                          // height of the layer being drawn
static v3 at(float x, float y, float h) { return (v3){x - 42.5f, h + lift, 28 - y}; }   // board coordinates, as in the phone's model

static v2 project(v3 p) {
    const float sy = .60182f, cy = .79864f, sp = .48481f, cp = .87462f;         // 37 and 29 degrees, the phone's own view
    const float away = 1141, scale = 6.3f * U;
    float x = p.x - 6, y = p.y + 24, z = p.z + 9;
    float k = scale * away / (away - (x * sy * cp + y * sp + z * cy * cp));
    return (v2){CX + (x * cy - z * sy) * k, CY - 88 * U - (y * cp - (x * sy + z * cy) * sp) * k};
}

static void add(float x, float y, float tone, bool grid) {
    static int room;
    if (x < 0 || y < 0 || x >= W || y >= H) return;
    if (ndots == room && !(dots = realloc(dots, (room = room * 2 + 1024) * sizeof *dots))) die("Out of memory");
    dots[ndots++] = (dot){.x = x, .y = y, .px = x, .py = y, .r = hypotf(x - CX, y - CY), .seed = drand48(), .tone = tone, .grid = grid};
}

// A solid side. It hides whatever was drawn before it. Sides that look away are skipped.
static bool face(int n, const v3 *p, unsigned rgb) {
    v2 q[n];
    float turn = 0;
    for (int i = 0; i < n; i++) q[i] = project(p[i]);
    for (int i = 0; i < n; i++) turn += q[i].x * q[(i + 1) % n].y - q[(i + 1) % n].x * q[i].y;
    if (turn >= 0) return false;
    cairo_set_source_rgb(solid, (rgb >> 16) / 255., (rgb >> 8 & 255) / 255., (rgb & 255) / 255.);
    for (int k = 0; k < 2; k++) {
        cairo_t *c = k ? inked : solid;
        for (int i = 0; i < n; i++) cairo_line_to(c, q[i].x, q[i].y);
        cairo_fill(c);
    }
    return true;
}

// Ink from a to b. s is how many millimetres of the same path came before, so dots keep their distance around corners.
static float line(v3 a, v3 b, float width, float tone, unsigned rgb, float s) {
    v2 p = project(a), q = project(b);
    float mm = sqrtf(sq(b.x - a.x) + sq(b.y - a.y) + sq(b.z - a.z)), dx = q.x - p.x, dy = q.y - p.y, len = hypotf(dx, dy);
    if (len < 1e-3f) return s + mm;
    for (float c = (floorf(s / PITCH) + .5f) * PITCH; c < s + mm; c += PITCH)
        if (c >= s) add(p.x + dx * (c - s) / mm, p.y + dy * (c - s) / mm, tone, false);
    width *= 1.12f * U;
    float thick = fmaxf(width, 1.15f), gain = tone * width / thick;             // never thinner than a pixel, fainter instead
    int x0 = fmaxf(0, fminf(p.x, q.x) - thick - 1), x1 = fminf(W - 1, fmaxf(p.x, q.x) + thick + 1);
    int y0 = fmaxf(0, fminf(p.y, q.y) - thick - 1), y1 = fminf(H - 1, fmaxf(p.y, q.y) + thick + 1);
    for (int y = y0; y <= y1; y++) for (int x = x0; x <= x1; x++) {
        float vx = x + .5f - p.x, vy = y + .5f - p.y, along = (vx * dx + vy * dy) / len, off = (vx * dy - vy * dx) / len;
        float cover = clamp(thick / 2 + .5f - hypotf(fmaxf(fmaxf(-along, along - len), 0), off)) * gain;
        uint32_t c = tint(rgb, cover), *to = &inks[y * W + x];
        if (c >> 24 <= *to >> 24) continue;
        float turn = (s + along / len * mm) / PITCH;
        *to = c;
        dash[y * W + x] = 510 * fabsf(turn - floorf(turn) - .5f);
    }
    return s + mm;
}

static void stroke(int n, const v3 *p, bool closed, float width, float tone, unsigned rgb) {
    float s = 0;
    for (int i = 0; i + !closed < n; i++) s = line(p[i], p[(i + 1) % n], width, tone, rgb, s);
}
static void path(int n, const v3 *p, bool closed, float width, float tone) { stroke(n, p, closed, width, tone, INK); }

static void ring(v3 c, v3 u, v3 v, float r, float width, float tone) {
    v3 p[48];
    for (int i = 0; i < 48; i++) {
        float a = cosf(i * M_PI / 24) * r, b = sinf(i * M_PI / 24) * r;
        p[i] = (v3){c.x + u.x * a + v.x * b, c.y + u.y * a + v.y * b, c.z + u.z * a + v.z * b};
    }
    path(48, p, true, width, tone);
}

static const unsigned TOP = 0x272b34, FRONT = 0x1c2027, SIDE = 0x14171d, PORT = 0x0b0d11;

static void block(float x0, float y0, float x1, float y1, float h, float base, float width, float tone) {
    v3 b[4] = {at(x0, y0, base), at(x1, y0, base), at(x1, y1, base), at(x0, y1, base)}, t[4];
    for (int i = 0; i < 4; i++) t[i] = b[i], t[i].y += h;
    face(4, (v3[]){b[0], b[1], t[1], t[0]}, FRONT);
    face(4, (v3[]){b[1], b[2], t[2], t[1]}, SIDE);
    face(4, t, TOP);
    path(4, t, true, width, tone);
    path(5, (v3[]){t[0], b[0], b[1], b[2], t[2]}, false, width, tone * .8f);
    path(2, (v3[]){t[1], b[1]}, false, width, tone);
}

static void hole(v3 a, v3 b, v3 c, v3 d) {
    v3 p[4] = {a, b, c, d};
    face(4, p, PORT);
    path(4, p, true, .9f, .8f);
}
static void right_hole(float y, float half, float from, float to) {
    hole(at(88.1f, y - half, from), at(88.1f, y + half, from), at(88.1f, y + half, to), at(88.1f, y - half, to));
}
static void front_hole(float x, float half, float y) {
    hole(at(x - half, y, .8f), at(x + half, y, .8f), at(x + half, y, 2.5f), at(x - half, y, 2.5f));
}

// A plate 85 mm long with 3 mm corners and the four holes of a Pi.
static void board(float depth) {
    enum { N = 28 };
    v3 t[N], b[N];
    for (int i = 0; i < N; i++) {
        int k = i / 7;                                      // corner
        float a = M_PI + k * M_PI_2 + i % 7 * M_PI / 12, cx = k == 1 || k == 2 ? 82 : 3, cy = k > 1 ? depth - 3 : 3;
        t[i] = at(cx + 3 * cosf(a), cy + 3 * sinf(a), 0);
        b[i] = t[i]; b[i].y -= 1.5f;
    }
    face(N, b, FRONT);
    float s = 0;
    for (int i = 0; i < N; i++) {
        int j = (i + 1) % N;
        if (face(4, (v3[]){b[i], b[j], t[j], t[i]}, FRONT)) s = line(b[i], b[j], 1.5f, .9f, INK, s);
    }
    face(N, t, 0x171a20);
    path(N, t, true, 1.7f, 1);
    v3 u = {1, 0, 0}, v = {0, 0, 1};
    for (int i = 0; i < 4; i++) {
        v3 c = at(i & 1 ? 61.5f : 3.5f, i & 2 ? 52.5f : 3.5f, 0);
        ring(c, u, v, 1.35f, .9f, .7f);
        ring(c, u, v, 2.95f, .8f, .4f);
    }
}

// A round body lying along x. Its two long edges are where the side turns away from the eye, `end` is the half between them.
enum { HALF = 24 };
static void end(float x, float y, float h, float r, v3 *out) {
    const float turn = atan2f(.79864f * .87462f, .48481f) + M_PI_2;
    for (int i = 0; i <= HALF; i++) { float a = turn - i * M_PI / HALF; out[i] = at(x, y - r * sinf(a), h + r * cosf(a)); }
}
static void tube(float x0, float x1, float y, float h, float r) {
    v3 hull[2 * HALF + 2], far[HALF + 1], near[HALF + 1];
    end(x0, y, h, r, far); end(x1, y, h, r, near);
    for (int i = 0; i <= HALF; i++) { hull[HALF - i] = far[i]; hull[HALF + 1 + i] = near[i]; }
    face(2 * HALF + 2, hull, FRONT);
    path(HALF + 1, far, false, 1.3f, .9f);
    path(2, (v3[]){far[0], near[0]}, false, 1.4f, 1);
    path(2, (v3[]){far[HALF], near[HALF]}, false, 1.4f, 1);
}

static void cell(float y) {
    v3 crimp[HALF + 1], cap[2 * HALF], c = at(78.5f, y, 0), u = {0, 1, 0}, v = {0, 0, 1};
    tube(13.5f, 78.5f, y, 0, 9.17f);
    end(74.5f, y, 0, 9.17f, crimp);
    path(HALF + 1, crimp, false, .8f, .45f);
    for (int i = 0; i < 2 * HALF; i++) cap[i] = at(78.5f, y - 9.17f * sinf(i * M_PI / HALF), 9.17f * cosf(i * M_PI / HALF));
    face(2 * HALF, cap, SIDE);
    path(2 * HALF, cap, true, 1.4f, 1);
    ring(c, u, v, 8.1f, .8f, .45f);
    ring(c, u, v, 4.1f, .9f, .7f);
}

// A round post standing on the plate, a standoff or a sprung pin.
static void post(float x, float y, float r, float h, float tone) {
    enum { N = 12 };
    v3 hull[2 * N + 2], top[2 * N];
    for (int i = 0; i <= N; i++) {
        float a = M_PI - .6458f - i * M_PI / N;             // the half that faces the eye, from left to right
        hull[i] = hull[2 * N + 1 - i] = at(x + r * cosf(a), y - r * sinf(a), 0);
        hull[2 * N + 1 - i].y += h;
    }
    for (int i = 0; i < 2 * N; i++) top[i] = at(x + r * cosf(i * M_PI / N), y + r * sinf(i * M_PI / N), h);
    face(2 * N + 2, hull, FRONT);
    path(N + 1, hull, false, .9f, tone * .8f);
    path(2, (v3[]){hull[0], hull[2 * N + 1]}, false, .9f, tone);
    path(2, (v3[]){hull[N], hull[N + 1]}, false, .9f, tone);
    face(2 * N, top, TOP);
    path(2 * N, top, true, .9f, tone);
}

typedef float part[8];                                      // x0, y0, x1, y1, height, base, line width, tone
static void blocks(const part *p, int n) { for (; n--; p++) block((*p)[0], (*p)[1], (*p)[2], (*p)[3], (*p)[4], (*p)[5], (*p)[6], (*p)[7]); }

// Far parts come first so near ones cover them.
static void x1202(void) {
    static const part far[] = {
        {22.05f, 86, 35.15f, 96.5f, 6.6f, 0, 1.1f, .85f}, {41.75f, 86, 54.85f, 96.5f, 6.6f, 0, 1.1f, .85f}, {66.7f, 87.3f, 70.1f, 91.7f, 2.2f, 0, .9f, .6f}, {82.8f, 85, 86.7f, 94, 11, 0, 1.2f, .95f},
    }, near[] = {
        {32.75f, 73.25f, 40.25f, 79.25f, 8.1f, 0, 1, .7f}, {67.7f, 77.7f, 75.2f, 83.7f, 8.1f, 0, 1, .75f}, {54.1f, 72, 59, 76, 1.5f, 0, .9f, .55f},
        {60.5f, 71.4f, 62.1f, 74.6f, 1.6f, 0, .8f, .55f}, {63, 71.4f, 64.6f, 74.6f, 1.6f, 0, .8f, .55f}, {65.5f, 71.4f, 67.1f, 74.6f, 1.6f, 0, .8f, .55f},
        {76.8f, 67.45f, 80, 69.95f, .9f, 0, .8f, .55f}, {76.8f, 63.85f, 80, 66.35f, .9f, 0, .8f, .55f}, {46.9f, 58.7f, 57, 68.8f, 3.8f, 0, 1.1f, .8f}, {65.7f, 59.7f, 72.6f, 65.6f, 2.3f, 0, .9f, .65f},
        {76.8f, 27.75f, 80, 30.25f, .9f, 0, .8f, .55f}, {76.8f, 23.75f, 80, 26.25f, .9f, 0, .8f, .55f}, {33.6f, 20, 43.7f, 30.1f, 3, 0, 1.1f, .8f}, {49, 23.5f, 59.1f, 33.6f, 3, 0, 1.1f, .8f}, {65.1f, 24.9f, 69, 29.8f, 1.5f, 0, .9f, .55f},
        {10.9f, 24.6f, 14.8f, 29.5f, 1.5f, 0, .9f, .55f}, {17.5f, 21.6f, 19.1f, 24.8f, 1.6f, 0, .8f, .55f}, {20, 21.6f, 21.6f, 24.8f, 1.6f, 0, .8f, .55f}, {22.5f, 21.6f, 24.1f, 24.8f, 1.6f, 0, .8f, .55f},
        {25.3f, 18, 28.9f, 22.6f, .9f, 0, .9f, .55f}, {71.3f, 13.7f, 77.2f, 20.6f, 2.3f, 0, .9f, .65f}, {15.2f, 9.3f, 18.6f, 12.7f, .8f, 0, .8f, .55f}, {52.3f, 12, 55.7f, 15.3f, .8f, 0, .8f, .55f}, {46.7f, 11.6f, 50.1f, 15, .8f, 0, .8f, .55f},
        {41.4f, 2.3f, 44.8f, 6.7f, 2.2f, 0, .9f, .6f}, {47.33f, -1.5f, 56.27f, 5.35f, 3.2f, 0, 1.1f, .95f},
    };
    static const float rows[] = {76.45f, 57.35f, 36.55f, 17.45f}, feed[] = {8.8f, 13.6f};
    v3 up = {0, 1, 0}, right = {1, 0, 0}, front = {0, 0, 1};
    lift = -58;
    for (int i = 0; i < 4; i++) {
        cell(rows[i]);                                      // and the tab that carries its plus end up to the plate
        stroke(3, (v3[]){at(78.6f, rows[i], 0), at(82.4f, rows[i], 0), at(82.4f, rows[i], 28)}, false, 1.7f, 1, MINT);
    }
    lift = -28;
    board(96);
    tube(72.8f, 82.8f, 89.5f, 5.6f, 4.6f);
    blocks(far, sizeof far / sizeof *far);
    ring(at(86.8f, 89.5f, 6.5f), up, front, 3.2f, .9f, .8f);
    ring(at(86.8f, 89.5f, 6.5f), up, front, 1, .8f, .6f);
    for (int i = 0; i < 4; i++) {
        stroke(6, (v3[]){at(59, 28.6f, .1f), at(65, 28.6f, .1f), at(69.2f, 27, .1f), at(80.2f, 27, .1f), at(80.2f, rows[i], .1f), at(82.4f, rows[i], .1f)}, false, 1.5f, .85f, MINT);
        ring(at(82.4f, rows[i], .1f), right, front, 1.6f, .9f, .75f);
        ring(at(9.6f, rows[i], .1f), right, front, 1.6f, .9f, .6f);
    }
    for (int i = 0; i < 2; i++)
        stroke(5, (v3[]){at(49, 26, .1f), at(33.6f, 25, .1f), at(28.9f, 20.6f, .1f), at(feed[i] + 4, 11, .1f), at(feed[i], 6.5f, .1f)}, false, 1.7f, 1, MINT);
    post(61.5f, 52.5f, 2.7f, 4.5f, .7f);
    blocks(near, sizeof near / sizeof *near);
    front_hole(51.8f, 3.2f, -1.6f);
    post(3.5f, 3.5f, 2.7f, 4.5f, .85f); post(61.5f, 3.5f, 2.7f, 4.5f, .85f);
    post(17, 3.5f, .95f, 4.5f, .8f); post(25, 1.8f, .95f, 4.5f, .8f);
    for (int i = 0; i < 2; i++) {                           // the two sprung pins that feed the Pi
        stroke(2, (v3[]){at(feed[i], 6.5f, .1f), at(feed[i], 1.8f, .1f)}, false, 1.7f, 1, MINT);
        post(feed[i], 1.8f, .95f, 4.5f, .8f);
        stroke(2, (v3[]){at(feed[i], 1.8f, 4.5f), at(feed[i], 1.8f, 26.5f)}, false, 1.8f, 1, MINT);
    }
}

static void pi5(void) {
    static const part parts[] = {
        {65.3f, 49, 68.3f, 55, 4.2f, 0, 1, .75f}, {70.9f, 40.45f, 88, 53.55f, 15.7f, 0, 1.4f, 1},
        {7.2f, 35.8f, 17.7f, 48.9f, 1.7f, 0, 1.1f, .85f}, {25.9f, 34, 40.5f, 44, 1, 0, 1.1f, .85f}, {52.4f, 29, 64.4f, 40.9f, 1, 0, 1.1f, .85f},
        {65.4f, 40.2f, 69.7f, 47.6f, 2.2f, 0, .9f, .6f}, {1.3f, 24.7f, 4.3f, 35.3f, 4.1f, 0, 1, .8f},
        {5.6f, 20.6f, 7.6f, 23.3f, 1.6f, 0, .8f, .6f}, {8.2f, 20.6f, 10.2f, 23.3f, 1.6f, 0, .8f, .6f}, {12.4f, 20.6f, 14.4f, 23.3f, 1.6f, 0, .8f, .6f}, {14.9f, 20.6f, 16.9f, 23.3f, 1.6f, 0, .8f, .6f},
        {0, 16.2f, 2.9f, 20.7f, 2.6f, 0, .9f, .7f}, {24.6f, 14.3f, 41.7f, 31.2f, 1.1f, 0, 1.1f, .85f}, {24.6f, 17.3f, 41.7f, 28.2f, 1.2f, 1.1f, 1.2f, 1},
        {8.3f, 12.2f, 14.2f, 18.2f, .9f, 0, .9f, .75f}, {70.9f, 22.55f, 88, 35.65f, 15.7f, 0, 1.4f, 1},
        {6.8f, -1.3f, 15.6f, 6, 3.2f, 0, 1.1f, .95f}, {17, 3.2f, 21.1f, 6.1f, 4, 0, .9f, .7f}, {22.55f, -1.2f, 29.05f, 6.9f, 3.2f, 0, 1.1f, .95f},
        {29.8f, 2.2f, 35.1f, 5.4f, 4.4f, 0, .9f, .7f}, {35.95f, -1.2f, 42.45f, 6.9f, 3.2f, 0, 1.1f, .95f},
        {47.2f, .6f, 50.3f, 16.2f, 4.1f, 0, 1, .8f}, {53.45f, .6f, 56.55f, 16.2f, 4.1f, 0, 1, .8f}, {59, 6.9f, 64, 12, 2.5f, 0, .9f, .7f},
        {66.8f, 2.1f, 88.1f, 18.2f, 13.6f, 0, 1.4f, 1},
    };
    board(56);
    block(7.1f, 49.95f, 57.9f, 55.05f, 2.5f, 0, 1, .8f);
    for (int row = 1; row >= 0; row--) for (int i = 0; i < 20; i++) {
        float x = 8.37f + i * 2.54f, y = row ? 53.77f : 51.23f;
        block(x - .32f, y - .32f, x + .32f, y + .32f, 6, 2.5f, .8f, .8f);
    }
    // USB 2 first, it stands behind USB 3 and the network port.
    blocks(parts, 2);
    right_hole(47, 5.6f, 1.3f, 6.6f); right_hole(47, 5.6f, 8.7f, 14);
    blocks(parts + 2, 14);
    right_hole(29.1f, 5.6f, 1.3f, 6.6f); right_hole(29.1f, 5.6f, 8.7f, 14);
    blocks(parts + 16, sizeof parts / sizeof *parts - 16);
    right_hole(10.2f, 5.9f, 1.6f, 11.4f);
    front_hole(11.2f, 3.4f, -1.4f); front_hole(25.8f, 2.6f, -1.3f); front_hole(39.2f, 2.6f, -1.3f);
}

// MARK: The caption

// Keeps at most 40 characters, and only those the font can draw.
static void clean(const char *in, char *out) {
    cairo_scaled_font_t *font = cairo_get_scaled_font(inked);
    char *to = out;
    mbstate_t state = {0};
    wchar_t c;
    for (int kept = 0; *in && kept < 40;) {
        size_t n = mbrtowc(&c, in, MB_CUR_MAX, &state);
        if (n == (size_t)-1 || n == (size_t)-2) { memset(&state, 0, sizeof state); in++; continue; }
        cairo_glyph_t *g = NULL;
        int count = 0;
        if (iswprint(c) && !(iswspace(c) && (to == out || to[-1] == ' '))
            && !cairo_scaled_font_text_to_glyphs(font, 0, 0, in, n, &g, &count, NULL, NULL, NULL) && count == 1 && g->index) {
            memcpy(to, in, n); to += n; kept++;
        }
        cairo_glyph_free(g);
        in += n;
    }
    while (to > out && to[-1] == ' ') to--;
    *to = 0;
}

// Letters fall apart into dots on a fine lattice, the way lines do along their length.
static void write_line(const char *text, float size, float y, float tone) {
    cairo_text_extents_t e;
    cairo_set_font_size(inked, size * U);
    cairo_text_extents(inked, text, &e);
    cairo_set_source_rgba(inked, (INK >> 16) / 255., (INK >> 8 & 255) / 255., (INK & 255) / 255., tone);
    cairo_move_to(inked, roundf(CX - e.width / 2 - e.x_bearing), roundf(CY + y * U));
    cairo_show_text(inked, text);
    const float cells = size * .088f * U;
    for (int j = CY + (y - size) * U; j < CY + (y + size * .4f) * U && j < H; j++) for (int i = 0; i < W; i++) {
        uint32_t ink = inks[j * W + i] >> 24;
        if (!ink) continue;
        float gx = fmodf(i + .5f, cells) / cells - .5f, gy = fmodf(j + .5f, cells) / cells - .5f;
        dash[j * W + i] = 255 * fminf(1, 1.42f * hypotf(gx, gy));
        if (ink > 100 && fabsf(gx) * cells <= .5f && fabsf(gy) * cells <= .5f) add(i + .5f, j + .5f, .9f * tone, false);
    }
}

static void caption(const char *name) {
    char kept[40 * MB_LEN_MAX + 1];
    cairo_set_operator(inked, CAIRO_OPERATOR_OVER);
    cairo_select_font_face(inked, "Noto Sans Mono", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL);
    clean(name, kept);
    write_line(*kept ? kept : "Your iPhone", 64, 374, 1);
    write_line("is looking for this Pi", 38, 436, .8f);
}

static void prepare(int width, int height, const char *name) {
    W = width; H = height;
    U = fminf(W / 1920.f, H / 1080.f); CX = W / 2.f; CY = H / 2.f;
    cairo_surface_t *a = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, W, H), *b = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, W, H);
    solids = (uint32_t *)cairo_image_surface_get_data(a); inks = (uint32_t *)cairo_image_surface_get_data(b);
    dash = calloc(W, H); radius = calloc(W * H, sizeof *radius);
    across = (W + TILE - 1) / TILE; down = (H + TILE - 1) / TILE;
    tiles = calloc(across * down, sizeof *tiles);
    if (!solids || !inks || !dash || !radius || !tiles) die("Out of memory");
    solid = cairo_create(a); inked = cairo_create(b);
    cairo_set_operator(inked, CAIRO_OPERATOR_DEST_OUT);
    x1202();
    lift = 0;
    pi5();
    caption(name);
    int seen = 0;                                           // dust only where ink will be, not on the lines a side hides
    for (int i = 0; i < ndots; i++) if (inks[(int)dots[i].y * W + (int)dots[i].x] >> 24 > 24) dots[seen++] = dots[i];
    ndots = seen;
    for (float y = CY - floorf(CY / (54 * U)) * 54 * U; y < H; y += 54 * U)
        for (float x = CX - floorf(CX / (54 * U)) * 54 * U; x < W; x += 54 * U) if (!solids[(int)y * W + (int)x]) add(x, y, .8f, true);
    for (int i = 0; i < W * H; i++) {
        radius[i] = 16 * sqrtf(sq(i % W + .5f - CX) + sq(i / W + .5f - CY));
        if (!(solids[i] | inks[i])) continue;
        reach = fmaxf(reach, radius[i] / 16.f);
        tiles[i / W / TILE * across + i % W / TILE].inked = true;
    }
    for (int i = 0; i < across * down; i++) {
        float x0 = i % across * TILE - CX, y0 = i / across * TILE - CY, x1 = x0 + TILE, y1 = y0 + TILE;
        tiles[i].near = hypotf(x0 > 0 ? x0 : x1 < 0 ? x1 : 0, y0 > 0 ? y0 : y1 < 0 ? y1 : 0);
        tiles[i].far = hypotf(fmaxf(-x0, x1), fmaxf(-y0, y1));
    }
    for (int i = 0; i < LAG; i++) {
        float d = DEPTH * i / (LAG - 1), whole = ease(d / BAND);
        trail[i].body = 256 * clamp(whole * 1.5f - .5f); trail[i].line = 334 * whole; trail[i].nib = 256 * expf(-sq((d - 30) / 26));
    }
}

// MARK: One moment

static uint32_t veil(float t) { return tint(PAPER, .91f * ramp(t, 0, .55f) * (1 - ramp(t, 5.1f, LIFE))); }

static void paint(uint32_t *out, int tx, int ty, float circle, float glow, float edge) {
    const int circle16 = circle * 16, edge16 = edge * 16, rim = (.8f * U + .5f) * 16, step = 4096 * (LAG - 1) / (DEPTH * U);
    for (int y = ty * TILE; y < (ty + 1) * TILE && y < H; y++) for (int x = tx * TILE; x < (tx + 1) * TILE && x < W; x++) {
        int i = y * W + x, off = abs(circle16 - radius[i]), behind = edge16 - radius[i];
        uint32_t c = off < rim ? tint(MINT, glow * fminf((rim - off) / 16.f, 1)) : 0;
        if (behind > 0 && (solids[i] | inks[i])) {
            int k = behind * step >> 16;
            typeof(*trail) f = trail[k < LAG ? k : LAG - 1];
            int cover = (f.line - dash[i]) * 10 / 3, a = inks[i] >> 24;
            c = over(c, fade(solids[i], f.body));
            if (cover > 0) c = over(c, fade(fade(inks[i], 256 - f.nib) + fade(0xff000000 | MINT, f.nib * a >> 8), cover > 256 ? 256 : cover));
        }
        out[i] = c;
    }
}

static void touch(const dot *p) {
    for (int y = fmaxf(0, p->py - 3 * U - 1) / TILE; y < down && y * TILE < p->py + 3 * U + 1; y++)
        for (int x = fmaxf(0, p->px - 3 * U - 1) / TILE; x < across && x * TILE < p->px + 3 * U + 1; x++) tiles[y * across + x].now = true;
}

static void splat(uint32_t *out, const dot *p) {
    float size = (p->grid ? 1.3f : 1.05f) * U;
    unsigned rgb = p->grid ? MINT : INK;
    for (int y = fmaxf(0, p->py - size - 1); y <= p->py + size + 1 && y < H; y++)
        for (int x = fmaxf(0, p->px - size - 1); x <= p->px + size + 1 && x < W; x++) {
            if (!tiles[y / TILE * across + x / TILE].now) continue;
            float a = p->a * clamp(size + .5f - sqrtf(sq(x + .5f - p->px) + sq(y + .5f - p->py)));
            if (a > 0) out[y * W + x] = over(out[y * W + x], tint(rgb, a));
        }
}

// Brings `out` from the last moment to this one. Only tiles where something changed are painted, they are left marked `now`.
static void draw(uint32_t *out, float t) {
    static float lastEdge = -1e9f, lastCircle = -1e9f;
    float circle = ramp(t, .2f, RINGEND) * 1180 * U, home = reach + DEPTH * U, leaving = ramp(t, LEAVE, LIFE), after = fmaxf(0, t - LEAVE);
    float glow = .95f * clamp(circle / (70 * U)) * (1 - ramp(circle / U, 480, 1120));
    float edge = t < LEAVE ? fminf(circle, home) : home * (1 - ramp(t, LEAVE, LEAVE + .95f)) - 1;
    float from = fminf(edge, lastEdge) - DEPTH * U, to = fmaxf(edge, lastEdge), in = fminf(circle, lastCircle) - 2 * U, past = fmaxf(circle, lastCircle) + 2 * U;

    for (tile *k = tiles; k < tiles + across * down; k++)
        k->now = (edge != lastEdge && k->inked && k->far > from && k->near < to) || (circle != lastCircle && k->far > in && k->near < past);
    lastEdge = edge; lastCircle = circle;
    for (dot *p = dots; p < dots + ndots; p++) {
        dot old = *p;
        if (p->grid) {
            p->a = circle > p->r ? p->tone * glow * expf((p->r - circle) / (70 * U)) : 0;
        } else {
            float loose = 1 - ease((edge - p->r) / (BAND * U)), drift = (1.6f + 26 * leaving) * U * loose;
            p->px = p->x + drift * sinf(p->seed * 91 + after * 1.3f);
            p->py = p->y + drift * (.8f * cosf(p->seed * 57 + after * 1.1f) - .5f * leaving);
            p->a = .62f * p->tone * loose * ramp(t, .05f + .3f * p->seed, .4f + .3f * p->seed) * (1 - ramp(after, .45f + .45f * p->seed, 1 + .45f * p->seed));
        }
        if (p->a < .004f) p->a = 0;
        if (p->a == old.a && p->px == old.px && p->py == old.py) continue;
        if (old.a > 0) touch(&old);
        if (p->a > 0) touch(p);
    }
    for (int i = 0; i < across * down; i++) if (tiles[i].now) paint(out, i % across, i / across, circle, glow, edge);
    for (dot *p = dots; p < dots + ndots; p++) if (p->a > 0) splat(out, p);
}

static int png(float t, const char *file, const char *name) {
    prepare(1920, 1080, name);
    cairo_surface_t *image = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, W, H);
    uint32_t *out = (uint32_t *)cairo_image_surface_get_data(image);
    draw(out, t);
    for (int i = 0; i < W * H; i++) out[i] = over(veil(t), out[i]);
    cairo_surface_mark_dirty(image);
    cairo_status_t status = cairo_surface_write_to_png(image, file);
    if (status) die(cairo_status_to_string(status));
    return 0;
}

// MARK: On the desktop

static void *compositor, *subcompositor, *shm, *output, *viewporter, *shell;
static int wide, high, across_desk, down_desk;              // the screen in real pixels, and in the desktop's own units
static bool turned, ready = true, shown;

static void global(void *, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    const struct { void **slot; const struct wl_interface *type; uint32_t version; } wanted[] = {
        {&compositor, &wl_compositor_interface, 4}, {&subcompositor, &wl_subcompositor_interface, 1}, {&shm, &wl_shm_interface, 1},
        {&output, &wl_output_interface, 1}, {&viewporter, &wp_viewporter_interface, 1}, {&shell, &zwlr_layer_shell_v1_interface, 1},
    };
    // ponytail: the first screen only, one overlay per output if he ever plugs in a second.
    for (int i = 0; i < 6; i++) if (!*wanted[i].slot && version >= wanted[i].version && !strcmp(interface, wanted[i].type->name))
        *wanted[i].slot = wl_registry_bind(registry, name, wanted[i].type, wanted[i].version);
}
static void global_gone(void *, struct wl_registry *, uint32_t) {}
static void geometry(void *, struct wl_output *, int32_t, int32_t, int32_t, int32_t, int32_t, const char *, const char *, int32_t transform) { turned = transform & 1; }
static void mode(void *, struct wl_output *, uint32_t flags, int32_t w, int32_t h, int32_t) { if (flags & WL_OUTPUT_MODE_CURRENT) { wide = w; high = h; } }
static void placed(void *, struct zwlr_layer_surface_v1 *layer, uint32_t serial, uint32_t w, uint32_t h) {
    across_desk = w; down_desk = h;
    zwlr_layer_surface_v1_ack_configure(layer, serial);
}
static void closed(void *, struct zwlr_layer_surface_v1 *) { die("The screen went away"); }
static void framed(void *, struct wl_callback *callback, uint32_t) { wl_callback_destroy(callback); ready = shown = true; }

static const struct wl_registry_listener on_registry = {global, global_gone};
static const struct wl_output_listener on_output = {.geometry = geometry, .mode = mode};
static const struct zwlr_layer_surface_v1_listener on_layer = {placed, closed};
static const struct wl_callback_listener on_frame = {framed};

// ponytail: painted again without waiting for its release, because wlroots has copied it by the time it asks for the next frame.
// Only its software renderer reads it later and could tear. Two buffers if that is ever seen.
static struct wl_buffer *picture(int w, int h, uint32_t **pixels) {
    int bytes = w * h * 4, fd = memfd_create("identify", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, bytes) || (*pixels = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)) == MAP_FAILED) die("Out of memory");
    struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, bytes);
    struct wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    close(fd);
    return buffer;
}

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void late(int) {
    static const char why[] = "The desktop does not answer\n";
    write(2, why, sizeof why - 1);
    _exit(1);
}

static int show(const char *name) {
    signal(SIGALRM, late);
    alarm(LIFE + 4);                                        // whatever goes wrong, nothing stays on his screen
    sigset_t ends;
    sigemptyset(&ends); sigaddset(&ends, SIGTERM); sigaddset(&ends, SIGINT);
    sigprocmask(SIG_BLOCK, &ends, NULL);

    struct wl_display *display = wl_display_connect(NULL);
    if (!display) die("There is no desktop to draw on");
    wl_registry_add_listener(wl_display_get_registry(display), &on_registry, NULL);
    wl_display_roundtrip(display);
    if (!compositor || !subcompositor || !shm || !viewporter || !shell) die("This desktop cannot show an overlay");
    if (!output) die("This Pi has no screen");
    wl_output_add_listener(output, &on_output, NULL);

    // Two surfaces. One pixel stretched over the whole screen dims it, the drawing lies on top and only sends what changed.
    struct wl_surface *under = wl_compositor_create_surface(compositor), *sheet = wl_compositor_create_surface(compositor);
    wl_subcompositor_get_subsurface(subcompositor, sheet, under);
    struct wl_region *nothing = wl_compositor_create_region(compositor);
    wl_surface_set_input_region(under, nothing); wl_surface_set_input_region(sheet, nothing);
    struct zwlr_layer_surface_v1 *layer = zwlr_layer_shell_v1_get_layer_surface(shell, under, output, ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "pi5-companion-identify");
    zwlr_layer_surface_v1_set_anchor(layer, 15);
    zwlr_layer_surface_v1_set_exclusive_zone(layer, -1);    // over the panel too, without moving anything
    zwlr_layer_surface_v1_add_listener(layer, &on_layer, NULL);
    wl_surface_commit(under);
    while (!across_desk || !wide) if (wl_display_dispatch(display) < 0) die("The desktop went away");

    prepare(turned ? high : wide, turned ? wide : high, name);
    uint32_t *out, *pixel, dim = 1;
    struct wl_buffer *drawing = picture(W, H, &out), *one = picture(1, 1, &pixel);
    wp_viewport_set_destination(wp_viewporter_get_viewport(viewporter, under), across_desk, down_desk);
    wp_viewport_set_destination(wp_viewporter_get_viewport(viewporter, sheet), across_desk, down_desk);

    struct pollfd wake[] = {{.fd = wl_display_get_fd(display), .events = POLLIN}, {.fd = signalfd(-1, &ends, SFD_CLOEXEC), .events = POLLIN}};
    const double start = now();
    float last = 0, quit = 0, left = 1;                     // the last moment drawn, when we were asked to stop, how much of the picture is left since
    for (;;) {
        float t = now() - start, keep = quit ? 1 - ramp(t, quit, quit + .25f) : 1;
        if (t >= LIFE || keep <= 0) break;
        if (!shown && t > 1.5f) die("The screen of this Pi is asleep");
        bool still = !quit && last > RINGEND && t < LEAVE;
        if (ready && !still) {
            if (quit) {
                for (int i = 0; i < W * H; i++) out[i] = fade(out[i], 256 * keep / left);
                for (int i = 0; i < across * down; i++) tiles[i].now = true;
            } else draw(out, t);
            uint32_t c = fade(veil(quit ? quit : t), 256 * keep);
            if (c != dim) {
                *pixel = dim = c;
                wl_surface_attach(under, one, 0, 0);
                wl_surface_damage_buffer(under, 0, 0, 1, 1);
            }
            wl_surface_attach(sheet, drawing, 0, 0);
            for (int y = 0; y < down; y++) for (int x = 0, x0; x < across; x++) {
                for (x0 = x; x < across && tiles[y * across + x].now;) x++;
                if (x > x0) wl_surface_damage_buffer(sheet, x0 * TILE, y * TILE, (x - x0) * TILE, TILE);
            }
            wl_surface_commit(sheet);
            wl_callback_add_listener(wl_surface_frame(under), &on_frame, NULL);
            wl_surface_commit(under);
            ready = false; last = t; left = keep;
        }
        while (wl_display_prepare_read(display)) wl_display_dispatch_pending(display);
        wl_display_flush(display);
        poll(wake, 2, still ? (LEAVE - t) * 1000 + 1 : 100);
        if (wake[0].revents) wl_display_read_events(display); else wl_display_cancel_read(display);
        if (wl_display_dispatch_pending(display) < 0) die("The desktop went away");
        struct signalfd_siginfo asked;
        if (wake[1].revents && read(wake[1].fd, &asked, sizeof asked) > 0 && !quit) quit = now() - start;
    }
    wl_display_disconnect(display);
    return 0;
}

int main(int argc, char **argv) {
    setlocale(LC_CTYPE, "C.UTF-8");
    if (argc > 3 && !strcmp(argv[1], "--png")) return png(atof(argv[2]), argv[3], argc > 4 ? argv[4] : "");
    return show(argc > 1 ? argv[1] : "");
}
