/*
 * framepulse — compositor frame-pacing probe (frame-callback timestamps).
 *
 * Opens a 64x64 window and records every frame-completion interval for 90 s
 * (or 20000 frames). Prints interval stats; every interval >12 ms is also
 * written to stderr as "JANK t+<s> <ms>ms". Keep the window visible — a
 * hidden window stops receiving frame callbacks and the numbers go stale.
 *
 * Build (Arch, from this directory):
 *   X=/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml
 *   wayland-scanner client-header $X xdg-shell-client-protocol.h
 *   wayland-scanner private-code $X xdg-shell-protocol.c
 *   gcc -O2 -o framepulse framepulse.c xdg-shell-protocol.c -lwayland-client
 *
 * Run: WAYLAND_DISPLAY=wayland-1 ./framepulse
 * Context and what the numbers mean: docs/cpu.md.
 */
#define _GNU_SOURCE
#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>

static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct xdg_wm_base *wm_base;
static struct wl_surface *surface;
static struct xdg_surface *xdg_surface;
static struct xdg_toplevel *toplevel;
static int configured = 0, frame_done = 0;
static struct wl_buffer *buffer;

#define W 64
#define H 64

static void xdg_surface_configure(void *d, struct xdg_surface *s, uint32_t serial) {
    xdg_surface_ack_configure(s, serial);
    configured = 1;
}
static const struct xdg_surface_listener xdg_surface_listener = { .configure = xdg_surface_configure };

static void toplevel_configure(void *d, struct xdg_toplevel *t, int32_t w, int32_t h, struct wl_array *s) {}
static void toplevel_close(void *d, struct xdg_toplevel *t) { exit(0); }
static const struct xdg_toplevel_listener toplevel_listener = { .configure = toplevel_configure, .close = toplevel_close };

static void wm_ping(void *d, struct xdg_wm_base *w, uint32_t serial) { xdg_wm_base_pong(w, serial); }
static const struct xdg_wm_base_listener wm_listener = { .ping = wm_ping };

static void frame_cb_done(void *d, struct wl_callback *cb, uint32_t t) {
    wl_callback_destroy(cb);
    frame_done = 1;
}
static const struct wl_callback_listener frame_listener = { .done = frame_cb_done };

static void registry_global(void *d, struct wl_registry *r, uint32_t name, const char *iface, uint32_t ver) {
    if (!strcmp(iface, wl_compositor_interface.name)) compositor = wl_registry_bind(r, name, &wl_compositor_interface, 4);
    else if (!strcmp(iface, wl_shm_interface.name)) shm = wl_registry_bind(r, name, &wl_shm_interface, 1);
    else if (!strcmp(iface, xdg_wm_base_interface.name)) wm_base = wl_registry_bind(r, name, &xdg_wm_base_interface, 1);
}
static void registry_remove(void *d, struct wl_registry *r, uint32_t name) {}
static const struct wl_registry_listener registry_listener = { .global = registry_global, .global_remove = registry_remove };

static long now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
    return ts.tv_sec * 1000000000L + ts.tv_nsec;
}

int main(void) {
    struct wl_display *disp = wl_display_connect(NULL);
    if (!disp) { fprintf(stderr, "no display\n"); return 1; }
    struct wl_registry *reg = wl_display_get_registry(disp);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    wl_display_roundtrip(disp);
    if (!compositor || !shm || !wm_base) { fprintf(stderr, "missing globals\n"); return 1; }

    int fd = memfd_create("framepulse", 0);
    ftruncate(fd, W * H * 4);
    uint32_t *px = mmap(NULL, W * H * 4, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    for (int i = 0; i < W * H; i++) px[i] = 0xFF3A2A18; // opaque dark

    struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, W * H * 4);
    buffer = wl_shm_pool_create_buffer(pool, 0, W, H, W * 4, WL_SHM_FORMAT_ARGB8888);

    surface = wl_compositor_create_surface(compositor);
    xdg_surface = xdg_wm_base_get_xdg_surface(wm_base, surface);
    xdg_surface_add_listener(xdg_surface, &xdg_surface_listener, NULL);
    toplevel = xdg_surface_get_toplevel(xdg_surface);
    xdg_toplevel_add_listener(toplevel, &toplevel_listener, NULL);
    xdg_toplevel_set_title(toplevel, "framepulse");
    wl_surface_commit(surface);
    while (!configured) wl_display_roundtrip(disp);

    wl_surface_attach(surface, buffer, 0, 0);
    wl_surface_damage(surface, 0, 0, W, H);
    wl_surface_commit(surface);

    #define N 20000
    static long ts[N];
    long t_start = now_ns();
    int n = 0;
    long last_report = t_start;
    while (n < N) {
        long t_now = now_ns();
        if (t_now - t_start > 90000000000L) break;
        frame_done = 0;
        struct wl_callback *cb = wl_surface_frame(surface);
        wl_callback_add_listener(cb, &frame_listener, NULL);
        wl_surface_attach(surface, buffer, 0, 0);
        wl_surface_damage(surface, 0, 0, W, H);
        wl_surface_commit(surface);
        while (!frame_done) {
            if (wl_display_dispatch(disp) < 0) { fprintf(stderr, "dispatch error\n"); return 1; }
        }
        ts[n] = now_ns();
        if (n > 0) {
            long d = ts[n] - ts[n - 1];
            if (d > 12000000L) fprintf(stderr, "JANK t+%.2fs %ldms\n", (ts[n] - t_start) / 1e9, d / 1000000);
        }
        if (ts[n] - last_report > 5000000000L) {
            last_report = ts[n];
            fprintf(stderr, "t+%.0fs\n", (ts[n] - t_start) / 1e9);
        }
        n++;
    }
    ts[n] = now_ns(); n++;

    // deltas
    static long dt[N];
    for (int i = 1; i < n; i++) dt[i] = ts[i] - ts[i - 1];
    int m = n - 1;
    for (int i = 1; i <= m; i++) for (int j = i + 1; j <= m; j++) if (dt[j] < dt[i]) { long t = dt[i]; dt[i] = dt[j]; dt[j] = t; }
    double total = (ts[n - 1] - ts[0]) / 1e9;
    long med = dt[1 + m / 2], p95 = dt[1 + m * 95 / 100], p99 = dt[1 + m * 99 / 100], mx = dt[m];
    long min = dt[1];
    int over12 = 0, over16 = 0;
    for (int i = 1; i <= m; i++) { if (dt[i] > 12000000) over12++; if (dt[i] > 16000000) over16++; }
    printf("frames=%d span=%.2fs effective=%.1ffps\n", N, total, N / total);
    printf("interval ms: min %.2f median %.2f p95 %.2f p99 %.2f max %.2f\n",
           min / 1e6, med / 1e6, p95 / 1e6, p99 / 1e6, mx / 1e6);
    printf(">12ms: %d/%d  >16ms: %d/%d\n", over12, m, over16, m);
    return 0;
}
