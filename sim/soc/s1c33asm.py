"""Tiny S1C33 assembler for the encodings used by tamaemu's cpu.c (test firmware only)."""
import struct

class Asm:
    def __init__(self, base):
        self.base = base; self.code = []; self.labels = {}; self.fix = []
    def pc(self): return self.base + 2*len(self.code)
    def label(self, n): self.labels[n] = self.pc()
    def h(self, v): self.code.append(v & 0xFFFF)
    def ext(self, v): self.h((6<<13) | (v & 0x1FFF))
    # ld.w %rd, imm32  (ext ext ld.w)
    def li(self, rd, v):
        v &= 0xFFFFFFFF
        self.ext(v >> 19); self.ext((v >> 6) & 0x1FFF)
        self.h((3<<13) | (3<<10) | ((v & 0x3F)<<4) | rd)
    def c3(self, op1, rd, imm6): self.h((3<<13)|(op1<<10)|((imm6&0x3F)<<4)|rd)
    def addi(self, rd, i): self.c3(0, rd, i)
    def subi(self, rd, i): self.c3(1, rd, i)
    def cmpi(self, rd, i): self.c3(2, rd, i)
    def andi(self, rd, i): self.c3(4, rd, i)
    def rr(self, op1, rd, rs): self.h((1<<13)|(op1<<10)|(2<<8)|(rs<<4)|rd)
    def add(self, rd, rs): self.rr(0, rd, rs)
    def sub(self, rd, rs): self.rr(1, rd, rs)
    def cmp(self, rd, rs): self.rr(2, rd, rs)
    def mov(self, rd, rs): self.rr(3, rd, rs)
    def and_(self, rd, rs): self.rr(4, rd, rs)
    def or_(self, rd, rs): self.rr(5, rd, rs)
    def xor(self, rd, rs): self.rr(6, rd, rs)
    def mem(self, op1, rd, rs, post=0): self.h((1<<13)|(op1<<10)|(post<<8)|(rs<<4)|rd)
    def ldb(self, rd, rs): self.mem(0, rd, rs)
    def ldub(self, rd, rs): self.mem(1, rd, rs)
    def lduh(self, rd, rs): self.mem(3, rd, rs)
    def ldw(self, rd, rs): self.mem(4, rd, rs)
    def stb(self, rs_addr, rd_val): self.mem(5, rd_val, rs_addr)
    def sth(self, rs_addr, rd_val): self.mem(6, rd_val, rs_addr)
    def stw(self, rs_addr, rd_val): self.mem(7, rd_val, rs_addr)
    def shl(self, rd, n): self.h((4<<13)|(3<<10)|(0<<8)|((n&0xF)<<4)|rd)
    def shr(self, rd, n): self.h((4<<13)|(2<<10)|(0<<8)|((n&0xF)<<4)|rd)
    def set_sreg(self, sd, rs): self.h((5<<13)|(0<<10)|(0<<8)|(rs<<4)|sd)   # ld.w %sd,%rs
    def psrset_ie(self): self.h((5<<13)|(7<<10)|(3<<8)|(1<<6)|4)
    def halt(self): self.h(0x0080)
    def reti(self): self.h(0x04C0)
    def ret(self): self.h(0x0640)
    def push(self, rd): self.h((0<<9)|(1<<4)|(0<<6)|rd)
    def pop(self, rd): self.h((1<<4)|(1<<6)|rd)
    def br(self, op1, lab, d=0):
        self.fix.append((len(self.code), lab)); self.h((op1<<9)|(d<<8))
    def jp(self, lab): self.br(15, lab)
    def jreq(self, lab): self.br(12, lab)
    def jrne(self, lab): self.br(13, lab)
    def jrult(self, lab): self.br(10, lab)
    def call(self, lab): self.br(14, lab)
    def word(self, v): self.h(v & 0xFFFF); self.h(v >> 16)
    def assemble(self):
        for idx, lab in self.fix:
            off = (self.labels[lab] - (self.base + 2*idx)) // 2
            assert -128 <= off < 128, (lab, off)
            self.code[idx] |= off & 0xFF
        return b''.join(struct.pack('<H', c) for c in self.code)
