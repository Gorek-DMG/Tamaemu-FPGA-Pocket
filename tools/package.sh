#!/bin/sh
# Build the SD-card zip after compiling src/fpga/ap_core.qpf in Quartus.
set -e
cd "$(dirname "$0")/.."
python3 tools/reverse_bitstream.py
VER=$(python3 -c "import json;print(json.load(open('dist/Cores/Gorek.TamagotchiColor/core.json'))['core']['metadata']['version'])")
rm -f "Gorek.TamagotchiColor_${VER}.zip"
cd dist && zip -r "../Gorek.TamagotchiColor_${VER}.zip" Cores Platforms Assets -x '*/.keep'
echo "done: Gorek.TamagotchiColor_${VER}.zip"
