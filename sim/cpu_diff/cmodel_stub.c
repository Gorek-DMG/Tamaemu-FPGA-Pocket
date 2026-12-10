/* Minimal environment so tamaemu's cpu.c can run against a flat 1 MiB memory. */
#include "emu.h"
#include <string.h>
#define MEMSZ 0x100000u
uint8_t cmem[MEMSZ];
uint64_t c_whash;
static void wh(uint32_t a, uint32_t v, int sz){ c_whash = (c_whash ^ ((uint64_t)a<<32 ^ v ^ ((uint64_t)sz<<60))) * 0x100000001B3ull; }
uint8_t  mem_read8 (Emu *e, uint32_t a){ (void)e; return cmem[a & (MEMSZ-1)]; }
uint16_t mem_read16(Emu *e, uint32_t a){ return mem_read8(e,a) | (mem_read8(e,a+1)<<8); }
uint32_t mem_read32(Emu *e, uint32_t a){ return mem_read16(e,a) | ((uint32_t)mem_read16(e,a+2)<<16); }
void mem_write8 (Emu *e, uint32_t a, uint8_t v){ (void)e; cmem[a&(MEMSZ-1)] = v; wh(a&(MEMSZ-1),v,1); }
void mem_write16(Emu *e, uint32_t a, uint16_t v){ mem_write8(e,a,v); mem_write8(e,a+1,v>>8); }
void mem_write32(Emu *e, uint32_t a, uint32_t v){ mem_write16(e,a,v); mem_write16(e,a+2,v>>16); }
void pn512_power_on(Emu *e){ (void)e; }
void pn512_probe_set(Emu *e, int on){ (void)e; (void)on; }
const char *disasm_sym_for(uint32_t pc){ (void)pc; return ""; }
