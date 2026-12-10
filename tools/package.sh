#!/bin/sh
# Build the SD-card zip after compiling src/fpga/ap_core.qpf in Quartus.
set -e
cd "$(dirname "$0")/.."
python3 tools/reverse_bitstream.py
VER=$(python3 -c "import json;print(json.load(open('dist/Cores/Gorek.TamagotchiColor/core.json'))['core']['metadata']['version'])")
ZIP="Gorek.TamagotchiColor_${VER}_$(date +%Y-%m-%d).zip"
mkdir -p dist/Assets/tamagotchi/common
rm -f "$ZIP"
cd dist && zip -r "../$ZIP" Assets Cores Platforms -x '*/.keep'
echo "done: $ZIP"
