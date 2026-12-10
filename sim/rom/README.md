# Real firmware: Verilog SoC versus tamaemu

You need your own firmware dump; none is included.

```sh
T=../tamaemu/src   # git clone https://github.com/maragotchi/tamaemu into sim/
gcc -O2 -w -include time.h -D_POSIX_C_SOURCE=200809L -D_DEFAULT_SOURCE -I$T -o romref romref.c \
  $T/cpu.c $T/device.c $T/disasm.c $T/lcd.c $T/link.c $T/mem.c $T/nfcpeer.c $T/periph.c $T/pn512.c
R=../../src/fpga/core/rtl
verilator --cc --exe --build -j 8 -O3 --x-assign fast --x-initial fast --public-flat-rw -Wno-fatal -Wno-lint \
  -Wno-style --top-module tama_soc $R/tama_soc.v $R/s1c33_cpu.v $R/pn512_lite.v tb_rom.cpp -CFLAGS "-O3 -w" -o tbrom

./romref idl my_rom.bin 9 c 1@4.6 2@5.6        # tamaemu device, seconds, frame prefix, buttons as mask@second
./obj_dir/tbrom 1 my_rom.bin 9 v 1@4.6 2@5.6   # core model (0 P's, 1 iD L, 2 iD, 3 iD Melody, 4 4U+, ...)
python3 montage.py c v 18 comparison.png
```

`tb_ss.cpp` round-trips a save state (`save` / `load` modes, `LATE_EPOCH=1` delivers the Pocket clock after the
state), and `tb_jump.cpp` checks catch-up when the Pocket clock jumps forward.
