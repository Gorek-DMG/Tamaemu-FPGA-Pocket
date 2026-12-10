"""Firmware that talks IrDA like the P's: B13=C3, B14=6A, B16=04, B15=01; sends 8 bytes, stores each reply."""
import struct, sys
sys.path.insert(0, '../soc')
from s1c33asm import Asm
ROM_BASE, ROM_SIZE, TTBR, CODE = 0x02000000, 0x800000, 0x02400000, 0x02400400
rom = bytearray(b'\xFF' * ROM_SIZE)
a = Asm(CODE); R0,R1,R2,R3,R4,R5,R6,R7 = range(8)
MARK = 0x7F00
a.li(R0, 0x7E00); a.set_sreg(1, R0)
def wr8(addr, v): a.li(R7, addr); a.li(R0, v); a.stb(R7, R0)
wr8(0x300B16, 0x04); wr8(0x300B17, 0x00); wr8(0x300B14, 0x6A); wr8(0x300B13, 0xC3); wr8(0x300B15, 0x01)
a.li(R6, MARK); a.li(R5, 0)                       # R5 = index
a.li(R4, 0x300B12)                                 # status
a.label('loop')
a.li(R1, 0xA0); a.add(R1, R5); a.li(R7, 0x300B10); a.stb(R7, R1)   # send 0xA0+i
a.label('txw'); a.ldub(R0, R4); a.andi(R0, 2); a.jreq('txw')      # wait TX ready (bit 1)
a.li(R3, 400000)                                                   # RX timeout
a.label('rxw'); a.ldub(R0, R4); a.andi(R0, 1); a.jrne('rxok'); a.subi(R3, 1); a.jrne('rxw')
a.li(R1, 0xEE); a.jp('store')                                      # timeout marker
a.label('rxok'); a.li(R7, 0x300B11); a.ldub(R1, R7)
a.label('store'); a.mov(R2, R6); a.add(R2, R5); a.stb(R2, R1)
a.addi(R5, 1); a.cmpi(R5, 8); a.jrne('loop')
a.li(R7, MARK + 16); a.li(R0, 0xD0E0D0E0); a.stw(R7, R0)
a.label('end'); a.halt(); a.jp('end')
code = a.assemble()
rom[CODE-ROM_BASE:CODE-ROM_BASE+len(code)] = code
rom[TTBR-ROM_BASE:TTBR-ROM_BASE+4] = struct.pack('<I', CODE)
open('irfw.bin', 'wb').write(rom)
