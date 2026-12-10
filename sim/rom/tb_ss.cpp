// Savestate round trip on real firmware: A runs, sleeps (save) at T1; B boots fresh, wakes (load)
// with the Pocket clock DELTA seconds later; compare B's screen with A continuing, and check catch-up.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include "Vtama_soc.h"
#include "Vtama_soc___024root.h"
#include "verilated.h"
static const uint64_t SYS = 48000000ull;
struct Sim {
    Vtama_soc *t; uint16_t *mem[2]; uint16_t fb[16384]; int lat = 0; uint64_t cyc = 0;
    Sim(const uint16_t *rom, int model, uint32_t epoch) {
        t = new Vtama_soc; mem[0] = new uint16_t[4 << 20]; mem[1] = new uint16_t[4 << 20];
        memcpy(mem[0], rom, 8 << 20); memset(mem[1], 0xAA, 8 << 20);
        t->model = model; t->rtc_mult = 1; t->catch_mult = 60; t->epoch_in = epoch; t->epoch_valid = getenv("LATE_EPOCH") ? 0 : 1;
        t->rst = 1; for (int i = 0; i < 10; i++) tick(); t->rst = 0;
    }
    void tick() {
        t->clk = 0; t->clk_vid = 0; t->eval();
        t->mem_ack = 0;
        if (t->mem_req && lat == 0) lat = 6;
        if (lat > 0 && --lat == 0) {
            uint16_t *m = mem[t->mem_bank];
            if (t->mem_we) m[t->mem_addr] = t->mem_wdata; else t->mem_rdata = m[t->mem_addr];
            t->mem_ack = 1; lat = -1;
        } else if (lat < 0) lat = 0;
        t->clk = 1; t->clk_vid = 1; t->eval();
        auto *R = t->rootp;
        if (R->tama_soc__DOT__fb_we) fb[R->tama_soc__DOT__fb_addr] = R->tama_soc__DOT__fb_data;
        cyc++;
    }
    void run(double s) { uint64_t n = (uint64_t)(s * SYS); for (uint64_t i = 0; i < n; i++) tick(); }
    bool ss(bool load) {
        if (load) t->ss_load_req = 1; else t->ss_save_req = 1;
        tick(); t->ss_load_req = 0; t->ss_save_req = 0;
        for (int i = 0; i < 4000000; i++) { tick(); if (t->ss_done) return !t->ss_fail; }
        printf("ss timeout\n"); return false;
    }
    int rtcsecs() { auto *R = t->rootp; auto b = [&](int i) { return (int)((R->tama_soc__DOT__rtc_q[i/4] >> (8*(i%4))) & 0xFF); };
        auto bcd = [](int v) { return (v >> 4) * 10 + (v & 15); };
        return bcd(b(6)) * 3600 + bcd(b(5)) * 60 + bcd(b(4)); }
};
static void ppm(const uint16_t *fb, const char *fn) {
    FILE *f = fopen(fn, "wb"); fprintf(f, "P6 128 128 255\n");
    for (int i = 0; i < 16384; i++) { uint16_t p = fb[i]; uint8_t r5 = p >> 11, g6 = (p >> 5) & 63, b5 = p & 31;
        fputc((r5 << 3) | (r5 >> 2), f); fputc((g6 << 2) | (g6 >> 4), f); fputc((b5 << 3) | (b5 >> 2), f); }
    fclose(f);
}
int main(int argc, char **argv) {
    // tbss <rom> <model> save <T1> <T2>        -> blob.bin, A_screen, prints A clock
    // tbss <rom> <model> load <delta> <T2>     -> loads blob.bin after 1 s of fresh boot
    static uint16_t rom[4 << 20];
    FILE *f = fopen(argv[1], "rb"); fread(rom, 1, sizeof rom, f); fclose(f);
    int model = atoi(argv[2]); bool save = !strcmp(argv[3], "save");
    double T2 = atof(argv[5]); uint32_t E0 = 1800000000u;
    if (save) {
        Sim A(rom, model, E0);
        A.run(atof(argv[4]));
        bool ok = A.ss(false);
        uint32_t esave = E0 + (uint32_t)(A.cyc / SYS);
        printf("save %s at %.2fs (epoch %u), game clock %ds\n", ok ? "ok" : "FAIL", (double)A.cyc / SYS, esave, A.rtcsecs());
        FILE *o = fopen("blob.bin", "wb"); fwrite(A.mem[1], 2, 0xC900, o); fwrite(&esave, 4, 1, o); fclose(o);
        A.run(T2);
        ppm(A.fb, "ssA.ppm");
        printf("A after +%.1fs: game clock %ds\n", T2, A.rtcsecs());
    } else {
        uint32_t esave; FILE *i2 = fopen("blob.bin", "rb");
        static uint16_t blob[0xC900]; fread(blob, 2, 0xC900, i2); fread(&esave, 4, 1, i2); fclose(i2);
        uint32_t delta = atoi(argv[4]);
        Sim B(rom, model, esave + delta);
        bool late = getenv("LATE_EPOCH") != nullptr;
        if (late) B.t->epoch_valid = 0;       // the Pocket clock arrives only after the state
        B.run(1.0);
        memcpy(B.mem[1], blob, sizeof blob);
        bool ok = B.ss(true);
        printf("load %s, catch_rem=%u (Pocket was off %us + 1s boot)\n", ok ? "ok" : "FAIL", B.t->rootp->tama_soc__DOT__catch_rem, delta);
        for (int k = 0; k < (int)(T2 * 4); k++) { if (late && k == 1) { B.t->epoch_valid = 1; printf("  (Pocket clock arrives now)\n"); } B.run(0.25);
            printf("  B +%.2fs: game clock %ds catch_rem=%u pc=%08x halted=%d nfc_tx=%d\n", (k+1)*0.25, B.rtcsecs(), B.t->rootp->tama_soc__DOT__catch_rem, B.t->dbg_pc, B.t->rootp->tama_soc__DOT__cpu_halted, 0);
            char fn[64]; snprintf(fn, sizeof fn, "cont_%03d.ppm", k); ppm(B.fb, fn); fflush(stdout); }
        ppm(B.fb, "ssB.ppm");
    }
}
