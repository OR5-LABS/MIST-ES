#!/usr/bin/env bash
# run_coverage.sh — Aggregate Verilator RTL line coverage across all MIST-ES suites.
set -euo pipefail
cd "$(dirname "$0")/.."

R=rtl; C=rtl/common
CELLS="$C/mist_es_pkg.sv $C/mist_es_alu.sv $C/mist_es_regfile.sv \
       $C/mist_es_muldiv.sv $C/mist_es_csr.sv $C/mist_es_rvc.sv \
       $C/mist_es_immgen.sv $C/mist_es_branch.sv $C/mist_es_decode.sv $C/mist_es_pmp.sv"
CORE="$R/mist_es_core.sv $R/mist_es_debug.sv $R/mist_es_soc.sv"
VFLAGS="--binary --timing --coverage-line -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-PINMISSING -Wno-CASEINCOMPLETE -Wno-MULTITOP --timescale 1ns/1ps"
COVDIR="sim/cov_test"
mkdir -p "$COVDIR/dats" programs/build

build_cov() {
  local name="$1"; shift
  echo "[COV-BUILD] $name"
  verilator $VFLAGS --Mdir "$COVDIR/${name}_obj" -o "../tb_${name}" -I"$C" -I"$R" "$@" > /dev/null
}

# Ensure all standard regression hexes are built
./tests/run_tests.sh > /dev/null

# Run Layer 1 (cocotb) & Layer 2 (constrained-random RV32IM + golden co-sim) if available
if python3 -c "import cocotb" &>/dev/null; then
  echo "[COV] Running cocotb suite..."
  make -C dv/cocotb VLT_VERSION=5.049 > /dev/null
  [ -f sim/cov_cocotb.dat ] && cp sim/cov_cocotb.dat "$COVDIR/dats/cocotb.dat"
fi
echo "[COV] Running constrained-random RV32IM + golden co-sim (10 seeds)..."
python3 dv/riscv_dv/gen_and_cosim.py --seeds 10 > /dev/null
for f in sim/cov_rand_*.dat; do
  [ -f "$f" ] && cp "$f" "$COVDIR/dats/"
done

# Assemble coverage-closure assembly test
GCC=$(command -v riscv-none-elf-gcc || command -v riscv64-unknown-elf-gcc)
OBJCOPY=$(command -v riscv-none-elf-objcopy || command -v riscv64-unknown-elf-objcopy)
"$GCC" -march=rv32imc_zicsr -mabi=ilp32 -nostdlib -nostartfiles -ffreestanding -Wl,-Ttext=0 \
  sw/cov_closure_test.S -o programs/build/cov_closure.elf
"$OBJCOPY" -O binary programs/build/cov_closure.elf programs/build/cov_closure.bin
python3 - << 'PY'
b = open("programs/build/cov_closure.bin", "rb").read()
with open("programs/build/cov_closure.hex", "w") as f:
    for i in range(0, len(b), 4):
        w = int.from_bytes(b[i:i+4].ljust(4, b"\x00"), "little")
        f.write(f"{w:08x}\n")
PY

# 1. Default SoC (smoke + cov_closure + benchmarks)
build_cov soc $CELLS $CORE tb/tb_mist_es.sv --top-module tb_mist_es
./"$COVDIR"/tb_soc +IMEM=programs/build/smoke.hex +verilator+coverage+file+"$COVDIR"/dats/smoke.dat > /dev/null
./"$COVDIR"/tb_soc +IMEM=programs/build/cov_closure.hex +verilator+coverage+file+"$COVDIR"/dats/cov_closure_def.dat > /dev/null
[ -f bench/coremark/coremark.hex ] && ./"$COVDIR"/tb_soc +IMEM=bench/coremark/coremark.hex +MAXCYC=50000000 +verilator+coverage+file+"$COVDIR"/dats/coremark.dat > /dev/null || true
[ -f bench/dhrystone/dhrystone.hex ] && ./"$COVDIR"/tb_soc +IMEM=bench/dhrystone/dhrystone.hex +MAXCYC=50000000 +verilator+coverage+file+"$COVDIR"/dats/dhrystone.dat > /dev/null || true

# 2. Debug + Debug Coverage Closure
build_cov dbg $CELLS $CORE tb/tb_mist_es_debug.sv --top-module tb_mist_es_debug
./"$COVDIR"/tb_dbg +verilator+coverage+file+"$COVDIR"/dats/debug.dat > /dev/null
build_cov dbg_cov $CELLS $CORE tb/tb_mist_es_debug_cov.sv --top-module tb_mist_es_debug_cov
./"$COVDIR"/tb_dbg_cov +verilator+coverage+file+"$COVDIR"/dats/debug_cov.dat > /dev/null

# 3. SECURE (-DMIST_ES_SECURE: pmp, epmp, upriv, mml, cov_closure)
build_cov pmp -DMIST_ES_SECURE $CELLS $CORE tb/tb_mist_es.sv --top-module tb_mist_es
for t in pmp epmp upriv mml cov_closure; do
  [ -f "programs/build/${t}.hex" ] && ./"$COVDIR"/tb_pmp +IMEM="programs/build/${t}.hex" +verilator+coverage+file+"$COVDIR"/dats/${t}_sec.dat > /dev/null || true
done

# 4. ECC, AXIL, RVFI
build_cov ecc $C/mist_es_pkg.sv $C/mist_es_regfile.sv tb/tb_regfile_ecc.sv --top-module tb_regfile_ecc
./"$COVDIR"/tb_ecc +verilator+coverage+file+"$COVDIR"/dats/ecc.dat > /dev/null
build_cov axil $CELLS $CORE $R/mist_es_axil.sv tb/tb_mist_es_axil.sv --top-module tb_mist_es_axil
./"$COVDIR"/tb_axil +IMEM=programs/build/smoke.hex +verilator+coverage+file+"$COVDIR"/dats/axil.dat > /dev/null
build_cov rvfi -DRISCV_FORMAL $CELLS $CORE tb/tb_mist_es_rvfi.sv --top-module tb_mist_es_rvfi
./"$COVDIR"/tb_rvfi +IMEM=programs/build/smoke.hex +verilator+coverage+file+"$COVDIR"/dats/rvfi.dat > /dev/null

# 5. Arch-test (if built)
if ls arch-test/build/*/*/*.imem.hex &>/dev/null; then
  build_cov arch $CELLS $CORE tb/tb_mist_es_arch.sv --top-module tb_mist_es_arch
  i=0
  for imem in arch-test/build/*/*/*.imem.hex; do
    dram="${imem%.imem.hex}.dram.hex"
    i=$((i+1))
    ./"$COVDIR"/tb_arch +IMEM="$imem" +DRAM="$dram" +SIG=/dev/null +MAXCYC=100000 +verilator+coverage+file+"$COVDIR"/dats/arch_${i}.dat > /dev/null || true
  done
  echo "[COV] Ran $i arch-test hexes"
fi

rm -rf "$COVDIR/ann_merged"
verilator_coverage --write "$COVDIR/merged.dat" "$COVDIR"/dats/*.dat
verilator_coverage --annotate "$COVDIR/ann_merged" --annotate-min 1 "$COVDIR/merged.dat" > /dev/null

python3 - << 'PY'
import os, re
ann_dir = "sim/cov_test/ann_merged"
tot_i = 0; tot_c = 0
for fn in sorted(os.listdir(ann_dir)):
    if not fn.endswith(".sv") or fn.startswith("tb_"): continue
    inst = 0; cov = 0
    for l in open(os.path.join(ann_dir, fn)):
        m = re.match(r'^([%~ ])(\d+)\s', l)
        if m:
            inst += 1
            if int(m.group(2)) > 0:
                cov += 1
    if inst > 0:
        tot_i += inst; tot_c += cov
        print(f"{fn:25s}: {cov:4d}/{inst:4d} ({100*cov/inst:6.2f}%)")
print("-" * 45)
print(f"{'TOTAL RTL':25s}: {tot_c:4d}/{tot_i:4d} ({100*tot_c/tot_i:6.2f}%)")
PY
