#!/usr/bin/env bash
# ./bench.sh [-b coremark|dhrystone] [-f CLK_MHZ] [-s]      -s: SECURE=1
# Builds the firmware and bitstream (fails if timing is not met), programs the Arty
# A7-100T and records the board's own report in results/. Needs vivado and
# riscv-none-elf-gcc on PATH. Clocks: 10..120 MHz in steps of 5.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd); B=coremark; MHZ=50; SEC=0; X=
while getopts b:f:s o; do case $o in b) B=$OPTARG;; f) MHZ=$OPTARG;; s) SEC=1; X=_secure;; *) exit 1;; esac; done
T=${MHZ}MHz; O=$D/build/${B}${X}_$T; mkdir -p "$O" "$D/results"
bash "$D/sw/build.sh" $B -f $MHZ -o "$O/$B.mem"
vivado -mode batch -nojournal -log "$O/build.log" -source "$D/scripts/build.tcl" -tclargs "$O/$B.mem" $MHZ "$O" $SEC > /dev/null \
  || { grep -hE '^RESULT|^ERROR' "$O/build.log"; exit 1; }
grep '^RESULT' "$O/build.log" | tee "$D/results/${B}${X}_$T.timing.txt"
bash "$D/board.sh" "$O/core.bit" "$D/results/${B}${X}_$T.uart.log" $B
