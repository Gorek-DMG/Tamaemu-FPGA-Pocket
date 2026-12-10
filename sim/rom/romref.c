/* tamaemu headless: run a real firmware for N emulated seconds, dump frames (PPM). */
#include "emu.h"
#include <stdlib.h>
#include <string.h>
static void dump(Emu *e, const char *pfx, int n) {
    static uint32_t px[256*256]; int w = 0, h = 0;
    lcd_render(e, px, &w, &h);
    char fn[256]; snprintf(fn, sizeof fn, "%s_%03d.ppm", pfx, n);
    FILE *f = fopen(fn, "wb"); fprintf(f, "P6 %d %d 255\n", w, h);
    for (int i = 0; i < w*h; i++) { uint32_t p = px[i]; fputc((p >> 16) & 255, f); fputc((p >> 8) & 255, f); fputc(p & 255, f); }
    fclose(f);
}
int main(int argc, char **argv) {
    /* romref <device> <rom> <seconds> <prefix> [btn_mask@sec ...] */
    static Emu e; memset(&e, 0, sizeof e);
    e.dev = *device_find(argv[1]);
    e.cmu.osc3_hz = e.dev.osc3_hz;
    e.rom = calloc(1, e.dev.rom_size);
    FILE *f = fopen(argv[2], "rb"); fread(e.rom, 1, e.dev.rom_size, f); fclose(f);
    double secs = atof(argv[3]);
    cpu_reset(&e);
    int frame = 0; double next = 0.5; int btn = 0;
    while (e.emu_secs < secs && !e.stopped) {
        cpu_step(&e);
        if (e.cycles - e.last_tick >= 256) {
            periph_tick(&e, (uint32_t)(e.cycles - e.last_tick)); e.last_tick = e.cycles;
            btn = 0;
            for (int i = 5; i < argc; i++) { int m; double t; if (sscanf(argv[i], "%d@%lf", &m, &t) == 2 && e.emu_secs >= t && e.emu_secs < t + 0.15) btn |= m; }
            periph_buttons(&e, btn);
        }
        if (e.emu_secs >= next) { dump(&e, argv[4], frame++); next += 0.5; }
    }
    fprintf(stderr, "end: secs=%.2f cycles=%llu stopped=%d %s pc=%08x\n", e.emu_secs, (unsigned long long)e.cycles, e.stopped, e.stop_reason, e.pc);
    return 0;
}
