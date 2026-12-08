#!/usr/bin/env bash
# Copy bitstream + firmware to the RP2040 and reboot it.   usage: ./deploy.sh [port]
set -euo pipefail
cd "$(dirname "$0")"
PORT="${1:-/dev/ttyACM0}"
BIT=build/bitstream/FPGA_bitstream_MCU.bin
[ -f "$BIT" ] || { echo "run ./build.sh first"; exit 1; }
MP="$(command -v mpremote || echo "python3 -m mpremote")"
$MP connect "$PORT" cp "$BIT" :ringrng.bin + cp firmware/main.py :main.py + reset
echo "deployed; wait ~3 s then: python3 host/ringrng.py ping"
