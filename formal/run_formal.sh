#!/usr/bin/env bash
# formal/run_formal.sh — Run SymbiYosys BMC (or Verilator/Yosys formal elaboration check).
set -euo pipefail
cd "$(dirname "$0")/.."

if command -v sby &>/dev/null; then
  echo "Running SymbiYosys bounded model check..."
  sby -f formal/mist_es.sby
else
  echo "sby not on PATH; running Verilator --lint-only formal SVA elaboration check..."
  R=rtl; C=rtl/common
  verilator --lint-only -Wall -DFORMAL -DRISCV_FORMAL \
    -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINMISSING -Wno-PROCASSINIT \
    -I"$C" -I"$R" \
    "$C/mist_es_pkg.sv" "$C/mist_es_alu.sv" "$C/mist_es_regfile.sv" \
    "$C/mist_es_muldiv.sv" "$C/mist_es_csr.sv" "$C/mist_es_rvc.sv" \
    "$C/mist_es_immgen.sv" "$C/mist_es_branch.sv" "$C/mist_es_decode.sv" "$C/mist_es_pmp.sv" \
    "$R/mist_es_core.sv" formal/mist_es_rvfi_formal.sv --top-module mist_es_rvfi_formal
  echo "FORMAL ELABORATION: PASS (install sby + z3 to execute full BMC depth=30)"
fi
