/* Reference run of the synthetic firmware on tamaemu's own C core (cpu/mem/periph/lcd). */
#include "emu.h"
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
    static Emu e;
    memset(&e, 0, sizeof e);
    e.dev = *device_find(argc > 3 ? argv[3] : "ps");
    e.cmu.osc3_hz = e.dev.osc3_hz;
    e.rom = calloc(1, e.dev.rom_size);
    FILE *f = fopen(argv[1], "rb"); fread(e.rom, 1, e.dev.rom_size, f); fclose(f);
    cpu_reset(&e);
    uint64_t maxcyc = 400000000ull;
    while (e.cycles < maxcyc && !e.stopped) {
        cpu_step(&e);
        if (e.cycles - e.last_tick >= 256) { periph_tick(&e, (uint32_t)(e.cycles - e.last_tick)); e.last_tick = e.cycles; periph_buttons(&e, 0); }
        uint32_t m = e.a0ram[0x7F20] | e.a0ram[0x7F21]<<8 | e.a0ram[0x7F22]<<16 | (uint32_t)e.a0ram[0x7F23]<<24;
        if (m == 0xD0E0D0E0u) break;
    }
    fprintf(stderr, "cycles=%llu emu_secs=%.4f stopped=%d %s\n", (unsigned long long)e.cycles, e.emu_secs, e.stopped, e.stop_reason);
    FILE *o = fopen(argv[2], "wb");
    for (int y = 0; y < 128; y++) for (int x = 0; x < 128; x++) fwrite(&e.lcd.gram[y][x], 2, 1, o);
    fwrite(e.a0ram + 0x7F00, 1, 64, o);
    fwrite(e.rom + 0x10000, 1, 2, o);
    fwrite(e.rom + 0x20000, 1, 0x10000, o);
    fclose(o);
    return 0;
}
