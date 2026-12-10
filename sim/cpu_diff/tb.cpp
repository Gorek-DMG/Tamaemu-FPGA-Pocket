// Differential test: Verilog s1c33_cpu vs tamaemu cpu.c, lock-stepped per retired instruction.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include "Vs1c33_cpu.h"
#include "Vs1c33_cpu___024root.h"
#include "verilated.h"
#include "emu.h"
extern uint8_t cmem[];
extern uint64_t c_whash;
#define MEMSZ 0x100000u
static uint8_t hmem[MEMSZ];
static uint64_t h_whash;
static void wh(uint32_t a, uint32_t v, int sz){ h_whash = (h_whash ^ ((uint64_t)a<<32 ^ v ^ ((uint64_t)sz<<60))) * 0x100000001B3ull; }
static uint8_t  r8(uint32_t a){ return hmem[a&(MEMSZ-1)]; }
static uint16_t r16(uint32_t a){ return r8(a)|(r8(a+1)<<8); }
static uint32_t r32(uint32_t a){ return r16(a)|((uint32_t)r16(a+2)<<16); }
static void w8(uint32_t a, uint8_t v){ hmem[a&(MEMSZ-1)]=v; wh(a&(MEMSZ-1),v,1); }

static uint64_t rng = 88172645463325252ull ^ (getenv("SEED") ? strtoull(getenv("SEED"),0,10) : 0);
static uint32_t rnd(){ rng ^= rng<<13; rng ^= rng>>7; rng ^= rng<<17; return (uint32_t)rng; }

static Vs1c33_cpu *top;
static long cov[8][8];
static long endr[6];
static long irqs;
static bool dfr = false; static uint32_t dvec, dlvl;
static uint32_t hist[8]; static int hist_n = 0;
static long last_inj_step = -1; static bool last_inj_dfr; static uint32_t last_inj_vec, last_inj_h, last_inj_ie, last_inj_lvl, last_inj_il;
static int ack_pending;
static uint32_t if_prev = 0;     // instruction-port address registered at the last edge
static int miss_pct = 25;        // the instruction port misses at random (forces the bus path)
static void tick(){
    // bus model: answer after 1-3 cycles
    top->clk = 0;
    // instruction port: answers for the address sampled at the previous edge
    top->if_hit  = (int)(rnd() % 100) >= miss_pct;
    top->step_en2 = (rnd() % 4) != 0;     // back-to-back issue allowed most of the time
    top->if_data = r16(if_prev);
    top->eval();
    top->bus_ack = 0;
    if (top->bus_req && !ack_pending) ack_pending = 1 + (rnd() % 3);
    if (ack_pending && --ack_pending == 0 && top->bus_req) {
        uint32_t a = top->bus_addr;
        if (top->bus_we) {
            uint32_t v = top->bus_wdata;
            int n = 1 << top->bus_size;
            for (int i=0;i<n;i++) w8(a+i, v>>(8*i));
            top->bus_rdata = 0;
        } else {
            top->bus_rdata = top->bus_size==0 ? r8(a) : top->bus_size==1 ? r16(a) : r32(a);
        }
        top->bus_ack = 1;
    }
    top->eval();
    uint32_t if_now = top->if_addr;      // combinational address requested this cycle
    top->clk = 1; top->eval();
    if_prev = if_now;
}

// is a control-transfer instruction (to avoid tamaemu's recursive delay-slot quirks)
static bool is_ctrl(uint16_t hw){
    int cls = hw>>13;
    if (cls==6) return true;
    if (cls==5 && ((hw>>10)&7)==0 && ((hw>>8)&3)==0 && (hw&0xF)==15) return true; // ld.w %pc
    if (cls!=0) return false;
    int op1=(hw>>9)&0xF;
    if (op1>=4) return true;
    if (op1<=3 && ((hw>>4)&3)==0) {
        int k = op1*8 + ((hw>>8)&1)*4 + ((hw>>6)&3);
        return k!=0 && k!=8 && k!=9; // anything but nop/pushn/popn
    }
    return false;
}
// does the instruction stream at pc start a .d form whose slot is a control op or a 2nd .d
static bool risky_at(uint32_t p);
static bool risky(Emu *e){ return risky_at(e->pc & 0x0FFFFFFF); }
static bool risky_at(uint32_t p){
    uint16_t hw = r16(p); int g=0;
    while ((hw>>13)==6 && g<3){ p+=2; hw=r16(p); g++; }
    int cls = hw>>13; bool dly=false;
    if (cls==0){ int op1=(hw>>9)&0xF;
        if (op1>=4) dly = (hw>>8)&1;
        else if (((hw>>4)&3)==0){ int k=op1*8+((hw>>8)&1)*4+((hw>>6)&3); dly = (k==15||k==28||k==29||k==30); }
    }
    if (!dly) return false;
    uint16_t s = r16(p+2); int gg=0; uint32_t q=p+2;
    while ((s>>13)==6 && gg<3){ q+=2; s=r16(q); gg++; }
    return is_ctrl(s) || gg>0; // keep ext-in-slot out too (prints warnings, same semantics)
}

static uint16_t rand_insn(){
    for(;;){
        uint16_t hw = rnd();
        int cls = hw>>13;
        if (cls==7) continue;
        if (cls==6 && (rnd()%4)) continue;   // fewer ext prefixes
        if (cls==0) {
            int op1=(hw>>9)&0xF;
            if (op1<=3 && ((hw>>4)&3)==0) {
                int k=op1*8+((hw>>8)&1)*4+((hw>>6)&3);
                if (k==1||k==2||k==16||k==17) continue;  // slp/halt/brk/retd end a run
                if (k==18) continue;                      // int: prints
            }
        }
        if (cls==5 && ((hw>>10)&7)==7 && ((hw>>8)&3)==3 && ((hw>>6)&3)==0) continue; // do.c prints
        if (cls==5 && (((hw>>10)&7)==4 || ((hw>>10)&7)==5) && ((hw>>8)&3)==1) continue; // ld.c prints
        return hw;
    }
}

static int compare(Emu *e, long step){
    auto *R = top->rootp;
    bool bad=false;
    for (int i=0;i<16;i++) if (R->s1c33_cpu__DOT__r[i] != e->r[i]) { printf("r%d hw=%08x c=%08x\n", i, R->s1c33_cpu__DOT__r[i], e->r[i]); bad=true; }
#define CK(name, hv, cv) if ((uint32_t)(hv) != (uint32_t)(cv)) { printf(name " hw=%08x c=%08x\n", (uint32_t)(hv), (uint32_t)(cv)); bad=true; }
    // architectural pc: when the next instruction was already issued back-to-back
    // (state EXEC) it is that instruction's address; an ext prefix taken early
    // (state DECODE) has advanced pc by 2 per prefix
    uint32_t hpc = R->s1c33_cpu__DOT__pc;
    if (R->s1c33_cpu__DOT__state == 4) hpc = R->s1c33_cpu__DOT__iaddr;
    else if (R->s1c33_cpu__DOT__state == 27) hpc -= 2 * R->s1c33_cpu__DOT__ext_count;
    CK("pc", hpc, e->pc);
    CK("sp", R->s1c33_cpu__DOT__sp, e->sp);
    CK("alr", R->s1c33_cpu__DOT__alr, e->alr);
    CK("ahr", R->s1c33_cpu__DOT__ahr, e->ahr);
    CK("ttbr", R->s1c33_cpu__DOT__ttbr, e->ttbr);
    uint32_t hflags = R->s1c33_cpu__DOT__f_n | R->s1c33_cpu__DOT__f_z<<1 | R->s1c33_cpu__DOT__f_v<<2 | R->s1c33_cpu__DOT__f_c<<3 | R->s1c33_cpu__DOT__f_ie<<4 | R->s1c33_cpu__DOT__il<<8;
    uint32_t cflags = e->f_n | e->f_z<<1 | e->f_v<<2 | e->f_c<<3 | e->f_ie<<4 | e->il<<8;
    CK("psr", hflags, cflags);
    if (h_whash != c_whash) { printf("memory write stream differs\n"); bad=true; }
    if (bad) {
        printf("  at step %ld: hw state=%d pc=%08x iaddr=%08x ext=%d ir=%04x | C pc=%08x\n", step, R->s1c33_cpu__DOT__state,
               R->s1c33_cpu__DOT__pc, R->s1c33_cpu__DOT__iaddr, R->s1c33_cpu__DOT__ext_count, R->s1c33_cpu__DOT__ir, e->pc);
        for (int k = 8; k >= 1; k--) { uint32_t a = hist[(hist_n - k) & 7] & 0xFFFFF; printf("    executed %05x: %04x %04x %04x\n", a, r16(a), r16(a+2), r16(a+4)); }
        printf("    last injection at step %ld deferred=%d vec=%u handler=%05x ie=%u lvl=%u il=%u (hw ttbr=%08x c ttbr=%08x, sp hw=%08x c=%08x)\n",
               last_inj_step, last_inj_dfr, last_inj_vec, last_inj_h, last_inj_ie, last_inj_lvl, last_inj_il, R->s1c33_cpu__DOT__ttbr, e->ttbr, R->s1c33_cpu__DOT__sp, e->sp);
        printf("    handler code: %04x %04x %04x %04x\n", r16(last_inj_h), r16(last_inj_h+2), r16(last_inj_h+4), r16(last_inj_h+6));
        printf("    regs hw r0=%08x c r0=%08x  hw r1=%08x c r1=%08x\n", R->s1c33_cpu__DOT__r[0], e->r[0], R->s1c33_cpu__DOT__r[1], e->r[1]);
    }
    return bad;
}

int main(int argc, char **argv){
    Verilated::commandArgs(argc, argv);
    long runs = argc>1 ? atol(argv[1]) : 2000;
    if (argc > 2) miss_pct = atoi(argv[2]);
    long total_insn = 0, mism = 0;
    top = new Vs1c33_cpu;
    static Emu e;
    for (long run=0; run<runs; run++){
        // random program image
        for (uint32_t a=0; a<MEMSZ; a+=2){ uint16_t hw = rand_insn(); cmem[a]=hmem[a]=hw; cmem[a+1]=hmem[a+1]=hw>>8; }
        uint32_t start = (0x1000 + (rnd() % 0xF0000)) & ~1u;
        for (int i=0;i<4;i++) cmem[i]=hmem[i]=start>>(8*i);
        h_whash = c_whash = 0;
        memset(&e, 0, sizeof e);
        e.dev.rom_base = 0; e.dev.rom_size = MEMSZ; e.dev.ttbr_reset = 0;
        e.dev.a0ram_size = 0; e.dev.ivram_size=0; e.dev.dstram_size=0;
        cpu_reset(&e);
        // HW reset
        top->rst = 1; top->ttbr_reset = 0; top->irq_pending = 0; top->mclk_tick = 0; top->cmu_opt_armed = 0; top->step_en = 1;
        ack_pending = 0;
        for (int i=0;i<4;i++) tick();
        top->rst = 0;
        long steps = 0; dfr = false;
        while (steps < 3000) {
            if (risky(&e)) { endr[0]++; break; }
            // an interrupt deferred from the previous step reaches the C model now
            bool c_now = false;
            if (dfr) { e.pending_irq = dvec; e.pending_level = dlvl; dfr = false; c_now = true; }
            bool inj = !c_now && (rnd() % 50) == 0;
            if (inj) {
                uint32_t vec = 16 + rnd()%70, lvl = 1 + rnd()%7;
                // keep the handler address inside memory so the run continues
                uint32_t h = (0x1000 + rnd()%0xF0000) & ~1u;
                while (risky_at(h)) h = (0x1000 + rnd()%0xF0000) & ~1u;   // same exclusion at the handler
                for (int i=0;i<4;i++) { cmem[(e.ttbr + vec*4 + i)&(MEMSZ-1)] = hmem[(e.ttbr+vec*4+i)&(MEMSZ-1)] = h>>(8*i); }
                if (rnd()%2) { e.f_ie = 1; top->rootp->s1c33_cpu__DOT__f_ie = 1; }
                top->irq_pending = 1; top->irq_vec = vec; top->irq_level = lvl;
                // If the hardware already issued the next instruction back-to-back (or took
                // its ext prefix), the interrupt arrived after that boundary: the C model
                // gets it one step later. Otherwise both see it before the next instruction.
                auto *R0 = top->rootp;
                bool started = (R0->s1c33_cpu__DOT__state == 4) ||
                               (R0->s1c33_cpu__DOT__state == 27 && R0->s1c33_cpu__DOT__ext_count > 0);
                if (started) { dfr = true; dvec = vec; dlvl = lvl; }
                else { e.pending_irq = vec; e.pending_level = lvl; }
                last_inj_step = steps; last_inj_dfr = started; last_inj_vec = vec; last_inj_h = h;
                last_inj_ie = e.f_ie; last_inj_lvl = lvl; last_inj_il = e.il;
                if (e.f_ie && lvl > e.il) irqs++;
            }
            // run HW to next retire
            int guard = 0;
            do { tick(); } while (!top->retire && !top->stopped && ++guard < 2000);
            { uint32_t p=e.pc&0x0FFFFFFF; uint16_t hw=r16(p); while((hw>>13)==6){p+=2;hw=r16(p);} cov[hw>>13][(hw>>10)&7]++; }
            hist[hist_n++ & 7] = e.pc;
            cpu_step(&e);
            e.pending_irq = 0;
            if (!dfr) top->irq_pending = 0;      // a deferred one stays asserted for the next step
            if (e.stopped || top->stopped) {
                if (e.stopped != (bool)top->stopped) {
                    // tamaemu stops on fetch outside mapped memory; HW keeps going - not a CPU mismatch
                    if (!strstr(e.stop_reason, "unmapped")) { printf("stop mismatch: c=%d(%s) hw=%d\n", e.stopped, e.stop_reason, top->stopped); mism++; }
                }
                endr[1]++; break;
            }
            if (guard >= 2000) { printf("HW hang at pc=%08x\n", e.pc); mism++; break; }
            steps++; total_insn++;
            if (compare(&e, steps)) { mism++; break; }
            if (e.halted) { endr[2]++; break; }
        }
    }
    for(int c=0;c<6;c++){printf("class%d:",c);for(int o=0;o<8;o++)printf(" %ld",cov[c][o]);printf("\n");}
    printf("end: risky=%ld stop=%ld halt=%ld\n",endr[0],endr[1],endr[2]);
    printf("interrupts taken=%ld\n", irqs);
    printf("runs=%ld instructions compared=%ld mismatches=%ld\n", runs, total_insn, mism);
    delete top;
    return mism ? 1 : 0;
}
