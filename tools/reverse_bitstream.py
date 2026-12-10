#!/usr/bin/env python3
"""Convert Quartus' ap_core.rbf into the bit-reversed bitstream.rbf_r the Pocket loads."""
import sys
src = sys.argv[1] if len(sys.argv) > 1 else "src/fpga/output_files/ap_core.rbf"
dst = sys.argv[2] if len(sys.argv) > 2 else "dist/Cores/tamaemu.TamagotchiColor/bitstream.rbf_r"
table = bytes(int(f"{b:08b}"[::-1], 2) for b in range(256))
open(dst, "wb").write(open(src, "rb").read().translate(table))
print(f"wrote {dst}")
