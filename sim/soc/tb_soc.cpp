// Runs the synthetic firmware on the Verilog SoC and dumps the same state as cref.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include "Vtama_soc.h"
#include "Vtama_soc___024root.h"
#include "verilated.h"
static uint16_t psram[4 << 20];      // 8 MiB in 16-bit words
static uint16_t fb[128*128];
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    FILE *f = fopen(argv[1], "rb"); fread(psram, 1, sizeof psram, f); fclose(f);
    auto *t = new Vtama_soc;
    t->model = argc > 3 ? atoi(argv[3]) : 0; t->stay_awake = 0; t->rtc_mult = 1; t->rtc_sync = 0; t->buttons = 0;
    t->rst = 1;
    int lat = 0; uint64_t cyc = 0, psr = 0, psw = 0;
    auto tick = [&]() {
        t->clk = 0; t->eval();
        // PSRAM model: 6-cycle access, ack one cycle
        t->mem_ack = 0;
        if (t->mem_req && lat == 0) lat = 6;
        if (lat && --lat == 0) {
            if (t->mem_we) { psram[t->mem_addr] = t->mem_wdata; psw++; }
            else { t->mem_rdata = psram[t->mem_addr]; psr++; }
            t->mem_ack = 1; lat = -1;      // hold off one cycle (ack cycle)
        } else if (lat < 0) lat = 0;
        t->clk = 1; t->eval();
        if (t->rootp->tama_soc__DOT__fb_we) fb[t->rootp->tama_soc__DOT__fb_addr] = t->rootp->tama_soc__DOT__fb_data;
        cyc++;
    };
    for (int i = 0; i < 10; i++) tick();
    t->rst = 0;
    auto *R = t->rootp;
    auto a0 = [&](int addr) -> uint8_t {
        return (addr & 1) ? R->tama_soc__DOT__a0_hi[addr >> 1] : R->tama_soc__DOT__a0_lo[addr >> 1];
    };
    uint64_t retired = 0;
    while (cyc < 60000000ull) {
        tick();
        if (R->tama_soc__DOT__cpu_retire) retired++;
        if ((cyc & 1023) == 0) {
            uint32_t m = a0(0x7F20) | a0(0x7F21) << 8 | a0(0x7F22) << 16 | (uint32_t)a0(0x7F23) << 24;
            if (m == 0xD0E0D0E0u || t->cpu_stopped) break;
        }
    }
    fprintf(stderr, "sys cycles=%llu (%.2f ms @48MHz) retired=%llu (%.2f MIPS) psram rd=%llu wr=%llu stopped=%d pc=%08x\n",
        (unsigned long long)cyc, cyc / 48000.0, (unsigned long long)retired, retired * 48.0 / cyc,
        (unsigned long long)psr, (unsigned long long)psw, t->cpu_stopped, t->dbg_pc);
    FILE *o = fopen(argv[2], "wb");
    fwrite(fb, 2, 128*128, o);
    for (int i = 0; i < 64; i++) { uint8_t b = a0(0x7F00 + i); fwrite(&b, 1, 1, o); }
    fwrite(&psram[0x10000/2], 1, 2, o);
    fwrite(&psram[0x20000/2], 1, 0x10000, o);
    fclose(o);
    delete t;
}
