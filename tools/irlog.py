#!/usr/bin/env python3
"""Analyse a .irlog written by the core (64 KiB, big-endian 32-bit entries).

entry = type[31:28] payload[27:16] dt[15:0]  (dt in ~1 us since the previous entry)
  1 receiver level   2 LED level   3 firmware write (reg 0-7 = B10-B17, 8 = P0)
  5 byte decoded as IrDA   F time overflow (dt = 0xFFFF, keep adding)
"""
import struct, sys
from collections import Counter

REG = {0: "B10 TX", 1: "B11 RX", 2: "B12 STAT", 3: "B13 CTL", 4: "B14 MODE",
       5: "B15 TRIG", 6: "B16 BAUD_LO", 7: "B17 BAUD_HI", 8: "P0 port"}

def load(fn):
    data = open(fn, "rb").read()
    t = 0; ev = []
    for i in range(0, len(data) - 3, 4):
        w, = struct.unpack(">I", data[i:i + 4])
        if w == 0: break
        typ, pay, dt = w >> 28, (w >> 16) & 0xFFF, w & 0xFFFF
        t += dt
        if typ != 0xF: ev.append((t, typ, pay))
    return ev

def runs(ev, typ):
    """(start, level, duration) for one signal"""
    out = []; last = None
    for t, ty, p in ev:
        if ty != typ: continue
        lvl = p & 1
        if last: out.append((last[0], last[1], t - last[0]))
        last = (t, lvl)
    return out

def main():
    ev = load(sys.argv[1])
    print(f"{len(ev)} events over {ev[-1][0]/1e6:.3f} s" if ev else "empty log")
    fw = [(t, p) for t, ty, p in ev if ty == 3]
    if fw:
        print("\nfirmware IR register writes (first 40):")
        for t, p in fw[:40]:
            print(f"  {t/1000:10.3f} ms  {REG.get(p >> 8, p >> 8):12s} = {p & 0xFF:02x}")
    for typ, name in ((1, "RECEIVER"), (2, "LED")):
        r = runs(ev, typ)
        if not r: continue
        idle = Counter(l for _, l, d in r if d > 2000).most_common(1)
        idle = idle[0][0] if idle else 1
        marks = [d for _, l, d in r if l != idle]
        gaps = [d for _, l, d in r if l == idle and d < 20000]
        print(f"\n{name}: {len(r)} runs, idle level {idle}")
        print("  pulse widths (us):", Counter(marks).most_common(10))
        print("  gaps (us)        :", Counter(gaps).most_common(10))
        if marks and gaps:
            per = Counter(m + g for m, g in zip(marks, gaps) if m + g < 60).most_common(1)
            if per: print(f"  carrier estimate : ~{1e6/per[0][0]/1000:.1f} kHz (period {per[0][0]} us)")
        # bursts: group pulses closer than 40 us = one carrier mark
        bursts = []; cur = None
        for s, l, d in r:
            if l == idle: continue
            if cur and s - cur[1] < 40: cur[1] = s + d
            else:
                if cur: bursts.append(tuple(cur))
                cur = [s, s + d]
        if cur: bursts.append(tuple(cur))
        if len(bursts) > 2:
            mk = Counter(round((b[1] - b[0]) / 50) * 50 for b in bursts).most_common(6)
            sp = Counter(round((bursts[i + 1][0] - bursts[i][1]) / 50) * 50 for i in range(len(bursts) - 1)).most_common(6)
            print("  bursts (if carrier): marks", mk, "spaces", sp)
    dec = [p & 0xFF for t, ty, p in ev if ty == 5]
    if dec: print("\nbytes decoded as IrDA:", " ".join(f"{b:02x}" for b in dec[:200]))

if __name__ == "__main__":
    main()
