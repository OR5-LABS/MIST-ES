#!/usr/bin/env bash
# ./sim.sh <firmware.mem>   run the benchmark SoC in Verilator (no board needed)
# SIM_DIR: where to build (default build/sim).
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd); R=$D/../../rtl; G=$D/../../rtl/common; O=${SIM_DIR:-$D/build/sim}; mkdir -p $O; M=$(realpath "$1")
verilator --cc --exe --build -j ${JOBS:-2} -O3 --x-assign fast --x-initial fast --noassert -CFLAGS -O2 -GBAUD=12500000 ${VARGS:-} --top arty_soc -Wno-fatal -Wno-lint \
  -I$G -I$R --Mdir $O/obj -o sim $G/mist_es_pkg.sv $G/mist_es_alu.sv $G/mist_es_branch.sv $G/mist_es_csr.sv $G/mist_es_decode.sv $G/mist_es_immgen.sv $G/mist_es_muldiv.sv $G/mist_es_pmp.sv $G/mist_es_regfile.sv $G/mist_es_regfile_ecc.sv $G/mist_es_rvc.sv $R/mist_es_core.sv \
  $D/rtl/arty_soc.sv $D/sim/main.cpp > $O/verilate.log 2>&1 || { grep -m10 %Error $O/verilate.log; tail -5 $O/verilate.log; exit 1; }
W=$(mktemp -d); trap 'rm -rf $W' EXIT; cp "$M" $W/firmware.mem; cd $W && $O/obj/sim
