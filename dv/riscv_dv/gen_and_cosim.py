#!/usr/bin/env python3
"""
Constrained-Random RV32IMC Instruction Stream Generator + Golden Co-Simulation
for MIST-ES (riscv-dv style random verification + Verilator coverage).
"""
import argparse, os, random, shutil, subprocess, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))

ALU_RR = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
ALU_RI = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SHF_RI = ["slli", "srli", "srai"]
MUL_RR = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]

def gen_asm(seed, n_insns=180):
    rng = random.Random(seed)
    lines = [
        ".section .text",
        ".globl _start",
        "_start:",
        "    # Initialize base pointer (x10 = DRAM 0x80001000) and edge-case operands",
        "    li x10, 0x80001000",
        "    li x1, 0x80000000",
        "    li x2, -1",
        "    li x3, 0",
    ]
    # Seed registers x4..x9, x11..x15 with interesting bit patterns
    for r in [4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15]:
        val = rng.choice([0, 1, -1, 0x7FFFFFFF, -0x80000000, rng.randint(-0x80000000, 0x7FFFFFFF)])
        lines.append(f"    li x{r}, {val}")

    regs = [1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15]
    lbl_id = 0
    for _ in range(n_insns):
        kind = rng.choices(["alu_rr", "alu_ri", "shf", "mul", "mem", "br"], weights=[25, 20, 10, 20, 15, 10])[0]
        rd = rng.choice(regs)
        rs1 = rng.choice(regs)
        rs2 = rng.choice(regs)
        if kind == "alu_rr":
            op = rng.choice(ALU_RR)
            lines.append(f"    {op} x{rd}, x{rs1}, x{rs2}")
        elif kind == "alu_ri":
            op = rng.choice(ALU_RI)
            imm = rng.randint(-2048, 2047)
            lines.append(f"    {op} x{rd}, x{rs1}, {imm}")
        elif kind == "shf":
            op = rng.choice(SHF_RI)
            sh = rng.randint(0, 31)
            lines.append(f"    {op} x{rd}, x{rs1}, {sh}")
        elif kind == "mul":
            op = rng.choice(MUL_RR)
            lines.append(f"    {op} x{rd}, x{rs1}, x{rs2}")
        elif kind == "mem":
            off = rng.randrange(0, 64, 4)
            st_op = rng.choice(["sw", "sh", "sb"])
            ld_op = rng.choice(["lw", "lh", "lhu", "lb", "lbu"])
            lines.append(f"    {st_op} x{rs2}, {off}(x10)")
            lines.append(f"    {ld_op} x{rd}, {off}(x10)")
        elif kind == "br":
            lbl_id += 1
            bop = rng.choice(["beq", "bne", "blt", "bge", "bltu", "bgeu"])
            lines.append(f"    {bop} x{rs1}, x{rs2}, L_skip_{lbl_id}")
            lines.append(f"    addi x{rd}, x{rs1}, 1")
            lines.append(f"L_skip_{lbl_id}:")

    lines += [
        "    li x28, 0x20000000",
        "    li x29, 1",
        "    sw x29, 0(x28)",
        "L_done:",
        "    j L_done",
    ]
    return "\n".join(lines) + "\n"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=10)
    ap.add_argument("--insns", type=int, default=180)
    args = ap.parse_args()

    gcc = shutil.which("riscv-none-elf-gcc") or shutil.which("riscv64-unknown-elf-gcc")
    objcopy = shutil.which("riscv-none-elf-objcopy") or shutil.which("riscv64-unknown-elf-objcopy")
    assert gcc and objcopy, "RISC-V GCC toolchain not found"

    workdir = os.path.join(ROOT, "sim", "rand_dv")
    os.makedirs(workdir, exist_ok=True)
    sim_bin = os.path.join(workdir, "tb_rand_cov")

    # Build Verilator coverage binary
    R, C = "rtl", "rtl/common"
    cells = [f"{C}/mist_es_pkg.sv", f"{C}/mist_es_alu.sv", f"{C}/mist_es_regfile.sv",
             f"{C}/mist_es_muldiv.sv", f"{C}/mist_es_csr.sv", f"{C}/mist_es_rvc.sv",
             f"{C}/mist_es_immgen.sv", f"{C}/mist_es_branch.sv", f"{C}/mist_es_decode.sv", f"{C}/mist_es_pmp.sv"]
    core = [f"{R}/mist_es_core.sv", f"{R}/mist_es_debug.sv", f"{R}/mist_es_soc.sv", "tb/tb_mist_es.sv"]
    vcmd = [
        "verilator", "--binary", "--timing", "--coverage-line", "-j", "4",
        "-Wno-fatal", "-Wno-WIDTHEXPAND", "-Wno-WIDTHTRUNC", "-Wno-UNUSEDSIGNAL", "-Wno-PINMISSING",
        "--timescale", "1ns/1ps", "--Mdir", os.path.join(workdir, "obj"), "-o", "../tb_rand_cov",
        f"-I{C}", f"-I{R}"
    ] + cells + core + ["--top-module", "tb_mist_es"]
    subprocess.run(vcmd, cwd=ROOT, check=True, capture_output=True)

    passed = 0
    for s in range(1, args.seeds + 1):
        asm_p = os.path.join(workdir, f"seed_{s}.S")
        elf_p = os.path.join(workdir, f"seed_{s}.elf")
        bin_p = os.path.join(workdir, f"seed_{s}.bin")
        hex_p = os.path.join(workdir, f"seed_{s}.hex")
        dat_p = os.path.join(ROOT, "sim", f"cov_rand_{s}.dat")

        with open(asm_p, "w") as f:
            f.write(gen_asm(s, args.insns))

        subprocess.run([gcc, "-march=rv32im", "-mabi=ilp32", "-nostdlib", "-nostartfiles",
                        "-ffreestanding", "-Wl,-Ttext=0", asm_p, "-o", elf_p], check=True)
        subprocess.run([objcopy, "-O", "binary", elf_p, bin_p], check=True)
        raw = open(bin_p, "rb").read()
        with open(hex_p, "w") as f:
            for i in range(0, len(raw), 4):
                w = int.from_bytes(raw[i:i+4].ljust(4, b"\x00"), "little")
                f.write(f"{w:08x}\n")

        # Run Verilator sim with coverage output + verify tohost PASS
        res = subprocess.run([sim_bin, f"+IMEM={hex_p}", f"+verilator+coverage+file+{dat_p}"],
                             cwd=ROOT, capture_output=True, text=True, check=True)
        assert "[TB] PASS" in res.stdout, f"Seed {s} failed:\n{res.stdout}"

        # Co-simulate every retired instruction against tools/golden_rv32im.py
        cosim_res = subprocess.run(
            [sys.executable, os.path.join(ROOT, "tools/cosim.py"),
             "--hex", hex_p, "--sim", sim_bin, "--vvp", "/usr/bin/env"],
            cwd=ROOT, capture_output=True, text=True
        )
        if cosim_res.returncode != 0:
            print(f"[RAND-COSIM] FAIL seed={s}:\n{cosim_res.stdout}\n{cosim_res.stderr}")
            sys.exit(1)
        passed += 1
        print(f"[RAND-COSIM] seed {s:2d}/{args.seeds}: PASS ({cosim_res.stdout.strip().splitlines()[-1]})")

    print(f"RAND-COSIM: ALL {passed}/{args.seeds} RANDOM SEEDS MATCHED GOLDEN MODEL")

if __name__ == "__main__":
    main()
