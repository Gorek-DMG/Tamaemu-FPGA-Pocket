// Firmware sends 8 bytes over IrDA; the peer answers each with its complement after 200 us.
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include "Vsoc_ir.h"
#include "Vsoc_ir___024root.h"
#include "verilated.h"
static uint16_t psram[4 << 20], bank1[4 << 20];
int main() {
    FILE *f = fopen("irfw.bin", "rb"); fread(psram, 1, 8 << 20, f); fclose(f);
    auto *t = new Vsoc_ir; int lat = 0; long cyc = 0;
    auto tick = [&]() {
        t->clk = 0; t->eval(); t->mem_ack = 0;
        if (t->mem_req && lat == 0) lat = 6;
        if (lat > 0 && --lat == 0) { uint16_t *m = t->mem_bank ? bank1 : psram;
            if (t->mem_we) m[t->mem_addr] = t->mem_wdata; else t->mem_rdata = m[t->mem_addr]; t->mem_ack = 1; lat = -1; }
        else if (lat < 0) lat = 0;
        t->clk = 1; t->eval(); cyc++; };
    t->rst = 1; for (int i = 0; i < 10; i++) tick(); t->rst = 0;
    auto *R = t->rootp;
    auto a0 = [&](int addr) -> uint8_t { return (addr & 1) ? R->soc_ir__DOT__soc__DOT__a0_hi[addr >> 1] : R->soc_ir__DOT__soc__DOT__a0_lo[addr >> 1]; };
    int pending = -1; long reply_at = 0; int seen = 0;
    while (cyc < 20000000) {
        tick();
        if (t->peer_valid) { printf("  peer got %02x\n", t->peer_rx); pending = t->peer_rx ^ 0xFF; reply_at = cyc + (getenv("FAST") ? 48 : 9600); seen++; }
        if (pending >= 0 && cyc >= reply_at) { t->peer_byte = pending; t->peer_strobe = 1; tick(); t->peer_strobe = 0; pending = -1; }
        if ((cyc & 4095) == 0 && a0(0x7F10) == 0xE0 && a0(0x7F13) == 0xD0) break;
    }
    int bad = 0;
    for (int i = 0; i < 8; i++) { int v = a0(0x7F00 + i); int exp = (0xA0 + i) ^ 0xFF; printf("  firmware stored reply %d: %02x (expected %02x)\n", i, v, exp); if (v != exp) bad++; }
    printf("SoC IrDA exchange: %s (%ld cycles, peer saw %d bytes)\n", bad ? "FAILED" : "8/8 replies received", cyc, seen);
    return bad != 0;
}
