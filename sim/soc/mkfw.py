"""Synthetic test firmware for the P's memory map (8 MiB NOR at 0x02000000, TTBR 0x02400000)."""
import struct, sys
from s1c33asm import Asm
import os
if os.environ.get('MAP') == '4':        # 4 MiB family (iD Melody, iD, Plus Color): ROM at 0x00C00000, vectors at 0
    ROM_BASE, ROM_SIZE, TTBR = 0x00C00000, 0x400000, 0x00C00000
    CODE = 0x00C00400
    FL_SRC = 0x00C50000
else:                                   # 8 MiB family (P's, iD L, 4U)
    ROM_BASE, ROM_SIZE, TTBR = 0x02000000, 0x800000, 0x02400000
    CODE = 0x02400400
    FL_SRC = 0x02410000
FL_WORDS = 160
rom = bytearray(b'\xFF' * ROM_SIZE)

a = Asm(CODE)
R0,R1,R2,R3,R4,R5,R6,R7,R8,R9 = range(10)
LCD = 0x600000
MARK = 0x7F00          # A0RAM: results
# --- stack
a.li(R0, 0x7E00); a.set_sreg(1, R0)
# --- LCD init: SLPOUT, DISPON, COLMOD 5, CASET 0..127, RASET 0..127
a.li(R8, LCD); a.li(R9, LCD+1)
def cmd(c): a.li(R0, c); a.stb(R8, R0)
def dat(d): a.li(R0, d); a.stb(R9, R0)
cmd(0x11); cmd(0x29); cmd(0x3A); dat(0x05); cmd(0x36); dat(0x00)
cmd(0x2A); dat(0); dat(0); dat(0); dat(127)
cmd(0x2B); dat(0); dat(0); dat(0); dat(127)
cmd(0x2C)
# fill 128x128: colour = (y<<11) ^ (x<<5) ^ (x*y) ; done with simple counters
a.li(R1, 0)            # y
a.label('yl')
a.li(R2, 0)            # x
a.label('xl')
a.mov(R3, R1); a.shl(R3, 11)
a.mov(R4, R2); a.shl(R4, 5); a.xor(R3, R4)
a.mov(R4, R1); a.add(R4, R2); a.xor(R3, R4)
a.mov(R4, R3); a.shr(R4, 8); a.stb(R9, R4)       # high byte first (RGB565)
a.stb(R9, R3)
a.addi(R2, 1); a.li(R5, 128); a.cmp(R2, R5); a.jrne('xl')
a.addi(R1, 1); a.cmp(R1, R5); a.jrne('yl')
# --- byte/half/word RAM + IVRAM + DSTRAM checks
a.li(R6, MARK)
a.li(R0, 0x11223344); a.stw(R6, R0)              # MARK+0 word
a.li(R7, MARK+4); a.li(R0, 0xBEEF); a.sth(R7, R0)
a.li(R7, MARK+6); a.li(R0, 0x5A); a.stb(R7, R0)
a.li(R7, 0x80010); a.li(R0, 0xCAFEF00D); a.stw(R7, R0); a.ldw(R1, R7)
a.li(R7, 0x84020); a.stw(R7, R1); a.ldw(R2, R7)
a.li(R7, MARK+8); a.stw(R7, R2)                  # copy back via IVRAM/DSTRAM
# --- timer T0: prescaler /16, CRB=200, run, interrupt B (vector 30) at level 3
a.li(R7, 0x3007E0); a.li(R0, 0x08|3); a.stb(R7, R0)           # clk ctl: enable, /16
a.li(R7, 0x300782); a.li(R0, 200); a.sth(R7, R0)              # CRB
a.li(R7, 0x300266); a.li(R0, 3); a.stb(R7, R0)                # ITC level timer0/1
a.li(R7, 0x300272); a.li(R0, 0x04); a.stb(R7, R0)             # enable T0 compare B
a.li(R7, 0x300786); a.li(R0, 0x03); a.stb(R7, R0)             # PRUN + PRESET
a.psrset_ie()
a.li(R6, MARK+12); a.li(R0, 0); a.stw(R6, R0)                 # irq counter
a.label('wait')
a.halt()
a.ldw(R0, R6); a.cmpi(R0, 20); a.jrult('wait')
# stop timer
a.li(R7, 0x300786); a.li(R0, 0); a.stb(R7, R0)
# --- memory access widths: pattern in A0RAM / IVRAM / DSTRAM, read back every way, checksum
def mix(v):                      # r0 = r0*3 + v
    a.mov(R2, R0); a.add(R0, R2); a.add(R0, R2); a.add(R0, v)
pat = [0x11223344, 0x5566F788, 0x99AABBCC, 0xDDEEFF80]
for k, base in enumerate((0x7000, 0x80200, 0x84200)):
    a.li(R7, base)
    for i, w in enumerate(pat):
        a.li(R0, w); a.li(R6, base + 4*i); a.stw(R6, R0)
    a.li(R0, 0)
    for off in range(16):
        a.li(R6, base + off); a.ldub(R1, R6); mix(R1); a.ldb(R1, R6); mix(R1)
    for off in range(0, 16, 2):
        a.li(R6, base + off); a.lduh(R1, R6); mix(R1); a.mem(2, R1, R6); mix(R1)
    for off in (0, 4, 8, 12, 2, 6, 1, 3):
        a.li(R6, base + off); a.ldw(R1, R6); mix(R1)
    a.li(R6, MARK + 40 + 4*k); a.stw(R6, R0)
# ROM bytes / halves / words straight from the cache
a.li(R0, 0)
for off in range(16):
    a.li(R6, CODE + off); a.ldub(R1, R6); mix(R1); a.ldb(R1, R6); mix(R1)
for off in range(0, 16, 2):
    a.li(R6, CODE + off); a.lduh(R1, R6); mix(R1)
for off in (0, 4, 8):
    a.li(R6, CODE + off); a.ldw(R1, R6); mix(R1)
a.li(R6, MARK + 52); a.stw(R6, R0)

# --- flash code runs from IVRAM: copy it there and call it
a.li(R7, FL_SRC); a.li(R6, 0x80100); a.li(R5, FL_WORDS)
a.label('cp'); a.ldw(R0, R7); a.stw(R6, R0); a.addi(R7, 4); a.addi(R6, 4); a.subi(R5, 1); a.jrne('cp')
a.li(R4, 0x80100); a.h((3<<9) | R4)          # call %r4
# --- done marker
a.li(R7, MARK+32); a.li(R0, 0xD0E0D0E0); a.stw(R7, R0)
a.label('end'); a.halt(); a.jp('end')
main = a
a = Asm(0x80100)
# --- flash: program 0x1234 at ROM+0x10000, then autoselect read, then erase sector 0x20000
def fcmd(off, v): a.li(R7, ROM_BASE+off); a.li(R0, v); a.sth(R7, R0)
fcmd(0xAAA, 0xAA); fcmd(0x554, 0x55); fcmd(0xAAA, 0xA0)
a.li(R7, ROM_BASE+0x10000); a.li(R0, 0x1234); a.sth(R7, R0)
a.label('poll')                                                # wait while DQ6 toggles
a.lduh(R1, R7); a.lduh(R2, R7); a.cmp(R1, R2); a.jrne('poll')
a.lduh(R1, R7); a.li(R7, MARK+16); a.stw(R7, R1)               # 0x1234 expected
fcmd(0xAAA, 0xAA); fcmd(0x554, 0x55); fcmd(0xAAA, 0x90)       # autoselect
a.li(R7, ROM_BASE); a.lduh(R1, R7); a.li(R7, ROM_BASE+2); a.lduh(R2, R7)
a.shl(R2, 8); a.shl(R2, 8); a.or_(R1, R2); a.li(R7, MARK+20); a.stw(R7, R1)
fcmd(0, 0xF0)
# erase sector containing ROM+0x20000 (pre-filled with 0x00 by the image)
for off,v in ((0xAAA,0xAA),(0x554,0x55),(0xAAA,0x80),(0xAAA,0xAA),(0x554,0x55)): fcmd(off, v)
a.li(R7, ROM_BASE+0x20000); a.li(R0, 0x30); a.sth(R7, R0)
a.label('poll2')
a.lduh(R1, R7); a.lduh(R2, R7); a.cmp(R1, R2); a.jrne('poll2')
a.li(R7, ROM_BASE+0x2FFFE); a.lduh(R1, R7); a.li(R7, MARK+24); a.stw(R7, R1)   # 0xFFFF expected
a.li(R7, ROM_BASE+0x30000); a.lduh(R1, R7); a.li(R7, MARK+28); a.stw(R7, R1)   # 0x0000 expected (next sector)
a.ret()
flcode = a.assemble()
a = main
# --- timer interrupt handler
a.label('isr')
a.push(R0); a.push(R1)
a.li(R1, 0x300282); a.li(R0, 0x04); a.stb(R1, R0)             # clear T0 B flag (w1c)
a.li(R1, MARK+12); a.ldw(R0, R1); a.addi(R0, 1); a.stw(R1, R0)
a.pop(R1); a.pop(R0)
a.reti()

code = a.assemble()
rom[CODE-ROM_BASE:CODE-ROM_BASE+len(code)] = code
assert len(flcode) <= FL_WORDS*4
rom[FL_SRC-ROM_BASE:FL_SRC-ROM_BASE+len(flcode)] = flcode
def put32(addr, v): rom[addr-ROM_BASE:addr-ROM_BASE+4] = struct.pack('<I', v)
put32(TTBR, CODE)                       # reset vector
for v in range(1, 128): put32(TTBR + 4*v, a.labels['isr'])   # every vector -> isr
rom[0x30000:0x40000] = b'\x00' * 0x10000
rom[0x20000:0x30000] = b'\x00' * 0x10000
open(sys.argv[1] if len(sys.argv) > 1 else 'testfw.bin', 'wb').write(rom)
print("code bytes:", len(code))
