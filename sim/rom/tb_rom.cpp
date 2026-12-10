// Real firmware on the Verilog SoC. Dumps a frame every 0.5 s of simulated time.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include "Vtama_soc.h"
#include "Vtama_soc___024root.h"
#include "verilated.h"
static uint16_t psram[4 << 20];
static uint16_t fb[128*128];
static const uint64_t SYS = 48000000ull;
static void dump(Vtama_soc *t, const char *pfx, int n) {
    char fn[256]; snprintf(fn, sizeof fn, "%s_%03d.ppm", pfx, n);
    FILE *f = fopen(fn, "wb"); fprintf(f, "P6 128 128 255\n");
    for (int i = 0; i < 128*128; i++) {
        uint16_t p = fb[i]; if (t->lcd_inverted) p = ~p;
        uint8_t r5 = p >> 11, g6 = (p >> 5) & 63, b5 = p & 31;
        uint8_t r = (r5 << 3) | (r5 >> 2), g = (g6 << 2) | (g6 >> 4), b = (b5 << 3) | (b5 >> 2);
        if (t->lcd_bgr) { uint8_t x = r; r = b; b = x; }
        if (!t->lcd_visible) r = g = b = 0;
        fputc(r, f); fputc(g, f); fputc(b, f);
    }
    fclose(f);
}
int main(int argc, char **argv) {
    // tb_rom <model> <rom> <seconds> <prefix> [mask@sec ...]
    Verilated::commandArgs(argc, argv);
    int model = atoi(argv[1]);
    FILE *f = fopen(argv[2], "rb"); size_t n = fread(psram, 1, sizeof psram, f); fclose(f);
    double secs = atof(argv[3]);
    auto *t = new Vtama_soc;
    t->model = model; t->stay_awake = 0; t->rtc_mult = 1; t->rtc_sync = 0; t->buttons = 0;
    t->tail_fill = 0; t->file_size = n;
    t->rst = 1;
    int lat = 0; uint64_t cyc = 0;
    auto tick = [&]() {
        t->clk = 0; t->eval();
        t->mem_ack = 0;
        if (t->mem_req && lat == 0) lat = 6;
        if (lat > 0 && --lat == 0) {
            if (t->mem_we) psram[t->mem_addr] = t->mem_wdata; else t->mem_rdata = psram[t->mem_addr];
            t->mem_ack = 1; lat = -1;
        } else if (lat < 0) lat = 0;
        t->clk = 1; t->eval();
        if (t->rootp->tama_soc__DOT__fb_we) fb[t->rootp->tama_soc__DOT__fb_addr] = t->rootp->tama_soc__DOT__fb_data;
        cyc++;
    };
    for (int i = 0; i < 10; i++) tick();
    t->rst = 0;
    int frame = 0; uint64_t next = SYS / 2, retired = 0;
    while (cyc < (uint64_t)(secs * SYS)) {
        tick();
        if (t->rootp->tama_soc__DOT__cpu_retire) retired++;
        if ((cyc & 0xFFFF) == 0) {
            double now = (double)cyc / SYS; int b = 0;
            for (int i = 5; i < argc; i++) { int m; double tt; if (sscanf(argv[i], "%d@%lf", &m, &tt) == 2 && now >= tt && now < tt + 0.15) b |= m; }
            t->buttons = b;
        }
        if (cyc >= next) {
            dump(t, argv[4], frame++); next += SYS / 2;
            fprintf(stderr, "t=%.1fs pc=%08x halted=%d stopped=%d MIPS=%.2f\n", (double)cyc / SYS, t->dbg_pc,
                t->rootp->tama_soc__DOT__cpu_halted, t->cpu_stopped, retired * 2.0 / 1e6);
            retired = 0;
        }
        if (t->cpu_stopped) { fprintf(stderr, "CPU STOPPED pc=%08x\n", t->dbg_pc); dump(t, argv[4], frame++); break; }
    }
    delete t;
}
