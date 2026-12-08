#!/usr/bin/env bash
# Synthesise, place & route and package the bitstream with the Go Configure
# software hub. Output: build/bitstream/FPGA_bitstream_MCU.bin
set -euo pipefail
cd "$(dirname "$0")"
TOP=ringrng
GC=/opt/go-configure-sw-hub/bin/external
YOSYS=$GC/yosys/v59/yosys
PLACER=$GC/eda-placer/v23/eda-placer
export EFLX_COMPILER_INSTALL=$GC/eda-placer/v23
export VERILATOR_ROOT=$GC/verilator
B=$PWD/build
mkdir -p "$B"

echo "== simulate =="
iverilog -g2012 -DSIM -o "$B/tb.vvp" sim/tb.v rtl/*.v
vvp "$B/tb.vvp" | grep -q "^PASS" || { echo "simulation failed"; exit 1; }

echo "== synthesis =="
printf '1K\n\nM\n' > "$B/floorplanspec.fp"
SRCS=$(cd rtl && ls *.v | sed 's|.*|"../rtl/&"|' | tr '\n' ' ')
cat > "$B/synth.ys" <<YS
read_verilog -sv $SRCS
hierarchy -check -top $TOP
flatten -noscopeinfo
synth_xilinx -nobram -noiopad -nodsp -abc9 -top $TOP
clean
autoname
write_verilog "post_synth.v"
write_edif "netlist.edif"
tee -q -o synth_report.txt stat
YS
(cd "$B" && "$YOSYS" -e '(.*)is implicitly declared\.' -Q -s synth.ys >synth.log 2>&1) \
  || { tail -20 "$B/synth.log"; exit 1; }

echo "== place & route =="
python3 tools/gen_io_spec.py --pcf io_map.pcf --out-iospec "$B/io_spec_in.txt"
python3 tools/gen_ffpga.py --project $TOP --sources $(cd rtl && ls *.v) --pcf io_map.pcf \
  --max-cpu "$(nproc)" --out "$B/$TOP.ffpga"
RUN=$(mktemp -d)
mkdir -p "$RUN/config" "$RUN/out"
cp "$B/io_spec_in.txt" "$RUN/config/"; cp "$B/floorplanspec.fp" "$RUN/config/"
BLOB=$(python3 tools/gen_fpga_data.py --netlist "$B/netlist.edif" \
        --fp "$RUN/config/floorplanspec.fp" --io "$RUN/config/io_spec_in.txt")
(cd "$RUN/out" && "$PLACER" FPGA_DATA "$BLOB" 0) >"$B/pnr.log" 2>&1 \
  || { tail -20 "$B/pnr.log"; exit 1; }
for f in "$RUN"/out/EFLX_*.bin "$RUN"/out/EFLX_*.log "$RUN"/out/EFLX_*.sdc; do [ -f "$f" ] || continue; cp "$f" "$B/$(basename "$f" | sed 's/EFLX_/FPGA_/')"; done
for f in FPGA_bitstream.bin FPGA_bitstream_AXI.log PNR_TIMING.log PNR_RESOURCE.log; do
  [ -f "$RUN/out/$f" ] && cp "$RUN/out/$f" "$B/" || true
done
mkdir -p "$B/bitstream"
python3 tools/gen_bitstreams.py --axi "$B/FPGA_bitstream_AXI.log" --outdir "$B/bitstream" \
  --project $TOP --netlist "$B/netlist.edif" >/dev/null
rm -rf "$RUN"
ls -l "$B/bitstream"
cat "$B/synth_report.txt" | grep -iE "cells|LUT|FD" | head
