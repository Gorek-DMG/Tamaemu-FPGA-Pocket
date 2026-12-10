// IR PHY tests: IrDA SIR framing, pulse width, echo blanking, stretched pulses, gating, log persistence.
#include <cstdio>
#include <cstdint>
#include "Vir_pair.h"
#include "verilated.h"
static Vir_pair *t; static int fails = 0;
static void tick() { t->clk = 0; t->eval(); t->clk = 1; t->eval(); }
static void run(int n) { for (int i = 0; i < n; i++) tick(); }
static void check(bool ok, const char *what) { printf("  %-58s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }
// send one byte A->B, return received byte or -1
static int xfer(uint8_t v, int div) {
    t->a_byte = v; t->a_strobe = 1; tick(); t->a_strobe = 0;
    int got = -1;
    for (int i = 0; i < 100 * (div + 1) * 12; i++) { tick(); if (t->b_valid && got < 0) got = t->b_byte; }
    return got;
}
int main() {
    t = new Vir_pair;
    t->rst = 1; t->baud_div = 4; t->a_tx_en = 1; t->a_irda = 1; t->b_rx_en = 1; t->stretch = 0; t->echo = 0;
    run(10); t->rst = 0; run(250000);                       // receivers learn the idle level (4 ms)

    printf("framing A->B:\n");
    int divs[3] = {4, 9, 59};
    for (int d : divs) {
        t->baud_div = d; int bad = 0;
        for (int b = 0; b < 48; b++) { uint8_t v = (uint8_t)(b * 37 + d); if (xfer(v, d) != v) bad++; }
        char msg[80]; snprintf(msg, sizeof msg, "48 bytes at %d baud", 576000 / (d + 1)); check(bad == 0, msg);
    }

    printf("pulse shape at 115200 baud:\n");
    t->baud_div = 4; t->a_byte = 0x00; t->a_strobe = 1; tick(); t->a_strobe = 0;
    int hi = 0, pulses = 0, minw = 1 << 30, maxw = 0, lastrise = -1, minper = 1 << 30, maxper = 0;
    for (int i = 0; i < 6000; i++) {
        bool was = t->a_led; tick();
        if (t->a_led) hi++;
        if (!was && t->a_led) { if (lastrise >= 0) { minper = std::min(minper, i - lastrise); maxper = std::max(maxper, i - lastrise); } lastrise = i; pulses++; }
        if (was && !t->a_led) { minw = std::min(minw, hi); maxw = std::max(maxw, hi); hi = 0; }
    }
    char m2[96]; snprintf(m2, sizeof m2, "0x00 = 9 pulses (start + 8 zeros): got %d", pulses); check(pulses == 9, m2);
    snprintf(m2, sizeof m2, "pulse width %.2f-%.2f us (IrDA 3/16 bit = 1.63 us)", minw / 48.0, maxw / 48.0);
    check(minw >= 74 && maxw <= 82, m2);
    snprintf(m2, sizeof m2, "pulse spacing %.2f-%.2f us (bit = 8.68 us)", minper / 48.0, maxper / 48.0);
    check(minper >= 412 && maxper <= 420, m2);

    printf("echo blanking:\n");
    run(20000); t->echo = 1; int echoed = 0;
    for (int b = 0; b < 8; b++) { t->a_byte = 0x55 + b; t->a_strobe = 1; tick(); t->a_strobe = 0;
        for (int i = 0; i < 6000; i++) { tick(); if (t->a_valid) echoed++; } }
    check(echoed == 0, "A never decodes its own LED");
    t->echo = 0;

    printf("slow receiver (pulses stretched to ~6 us):\n");
    t->stretch = 290; int badst = 0;
    for (int b = 0; b < 48; b++) { uint8_t v = (uint8_t)(b * 53 + 7); if (xfer(v, 4) != v) badst++; }
    check(badst == 0, "48 bytes decoded with stretched pulses");
    t->stretch = 0;

    printf("gating:\n");
    t->a_tx_en = 0; t->a_byte = 0; t->a_strobe = 1; tick(); t->a_strobe = 0; int lit = 0;
    for (int i = 0; i < 6000; i++) { tick(); lit |= t->a_led; }
    check(!lit, "no light with the transmitter disabled (B13 bit 7 = 0)");
    t->a_tx_en = 1; t->a_irda = 0; t->a_strobe = 1; tick(); t->a_strobe = 0; lit = 0;
    for (int i = 0; i < 6000; i++) { tick(); lit |= t->a_led; }
    check(!lit, "no light outside IrDA mode (B14 bits 1:0 != 10)");
    t->a_irda = 1; t->b_rx_en = 0; int got = xfer(0x3C, 4);
    check(got < 0, "nothing received with the receiver disabled (B13 bit 6 = 0)");
    t->b_rx_en = 1;

    printf("log:\n");
    auto log_entries = [&]() { int n = 0; for (int a = 0; a < 16384; a++) { t->log_addr = a; tick(); tick(); tick(); if (!t->a_log_q) break; n++; } return n; };
    int n0 = log_entries();
    t->rst = 1; run(10); t->rst = 0; run(10);
    int n1 = log_entries();
    char m3[96]; snprintf(m3, sizeof m3, "log survives a core reset (%d entries before, %d after)", n0, n1);
    check(n0 > 0 && n1 == n0, m3);
    t->log_clear = 1; run(5); t->log_clear = 0; run(5);
    check(log_entries() == 0, "Clear IR Log empties it");

    printf("IR tests: %s\n", fails ? "FAILED" : "all passed");
    return fails != 0;
}
