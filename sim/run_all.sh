#!/bin/sh
# Regression: CPU differential test, SoC vs tamaemu, bridge/PSRAM path.
# Needs verilator (>= 5), iverilog, gcc, python3, git.
set -e
cd "$(dirname "$0")"
R=../src/fpga/core/rtl
[ -d tamaemu ] || git clone -q https://github.com/maragotchi/tamaemu
T=$(pwd)/tamaemu/src

echo "== 1. CPU: Verilog vs tamaemu cpu.c on random code"
cd cpu_diff
cp $T/cpu.c $T/emu.h .
verilator --cc --exe --build -j 8 -O2 --public-flat-rw -Wno-fatal -Wno-lint -Wno-style \
  -CFLAGS "-I$(pwd) -O2 -w -fpermissive" ../$R/s1c33_cpu.v tb.cpp cpu.c cmodel_stub.c -o cpudiff > build.log 2>&1
./obj_dir/cpudiff ${RUNS:-20000} 2>/dev/null | tail -2
cd ..

echo "== 2. SoC: synthetic firmware on Verilog SoC vs full tamaemu (P's, 4U+, iD Melody, iD memory maps)"
cd soc
gcc -O2 -w -include time.h -D_POSIX_C_SOURCE=200809L -D_DEFAULT_SOURCE -I$T -o cref cref.c \
  $T/cpu.c $T/device.c $T/disasm.c $T/lcd.c $T/link.c $T/mem.c $T/nfcpeer.c $T/periph.c $T/pn512.c
verilator --cc --exe --build -j 8 -O3 --public-flat-rw -Wno-fatal -Wno-lint -Wno-style --top-module tama_soc \
  ../$R/tama_soc.v ../$R/s1c33_cpu.v ../$R/pn512_lite.v tb_soc.cpp -CFLAGS "-O2 -w" -o socsim > build.log 2>&1
for cfg in "8 ps 0 Ps" "8 4u 4 4U+" "4 id-melody 3 iD-Melody" "4 id 2 iD"; do
  set -- $cfg
  MAP=$1 python3 mkfw.py testfw.bin > /dev/null
  ./cref testfw.bin cref.out $2 2>/dev/null
  ./obj_dir/socsim testfw.bin hw.out $3 2>/dev/null
  cmp -s cref.out hw.out && echo "  $4: SoC output identical to tamaemu" || { echo "  $4: SoC output DIFFERS from tamaemu"; exit 1; }
done
cd ..

echo "== 3. Bridge load / save unload / PSRAM"
cd mem
iverilog -g2012 -o tbmem tb_mem.v psram_model.v ../$R/tama_mem.v ../$R/async_fifo.v ../$R/psram.sv 2>/dev/null
vvp -n tbmem | grep "done"
cd ..

echo "== 4. IR: PHY pair (framing, pulse shape, echo, slow receiver, gating, log)"
cd ir
verilator --cc --exe --build -j 8 -O2 -Wno-fatal -Wno-lint -Wno-style --top-module ir_pair ir_pair.v ../$R/ir_phy.v tb_ir.cpp -o tbir > build.log 2>&1
./obj_dir/tbir | tail -1

echo "== 5. IR: SoC firmware exchanging IrDA bytes with a peer (normal and immediate replies)"
python3 mkirfw.py
verilator --cc --exe --build -j 8 -O2 --public-flat-rw -Wno-fatal -Wno-lint -Wno-style --Mdir obj_soc --top-module soc_ir \
  soc_ir.v ../$R/tama_soc.v ../$R/s1c33_cpu.v ../$R/pn512_lite.v ../$R/ir_phy.v tb_soc_ir.cpp -CFLAGS "-O2 -w" -o tbsocir > build_socir.log 2>&1
./obj_soc/tbsocir | tail -1
FAST=1 ./obj_soc/tbsocir | tail -1
