#!/bin/sh
# Build the SD-card zip after compiling src/fpga/ap_core.qpf in Quartus.
set -e
cd "$(dirname "$0")/.."
python3 tools/reverse_bitstream.py
VER=$(python3 -c "import json;print(json.load(open('dist/Cores/tamaemu.TamagotchiColor/core.json'))['core']['metadata']['version'])")
rm -f "tamaemu.TamagotchiColor_${VER}.zip"
cd dist && zip -r "../tamaemu.TamagotchiColor_${VER}.zip" Cores Platforms Assets -x '*/.keep'
echo "done: tamaemu.TamagotchiColor_${VER}.zip"
