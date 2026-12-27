<div align="center">

# MIST-ES

<p align="center">
  <img src="https://img.shields.io/badge/ISA-RV32IMC-green" alt="ISA"/>
  <img src="https://img.shields.io/badge/Extensions-Zicsr%20%7C%20Zifencei%20%7C%20Zicntr-blue" alt="Extensions"/>
  <img src="https://img.shields.io/badge/License-MIT-green" alt="License"/>
  <a href="https://www.linkedin.com/company/open-risc-v/"><img src="https://img.shields.io/badge/LinkedIn-Follow-0077B5" alt="LinkedIn Follow"/></a>
  <a href="https://or5.org"><img src="https://img.shields.io/badge/Visit-or5.org-brightgreen?logo=google-chrome" alt="Visit or5.org"/></a>
</p>

</div>

A compact **RV32IMC** core for embedded control planes, secure boot ROMs and resource-constrained FPGA soft-cores.

![diagram](diagram.svg)

---

## Overview

| | |
| :--- | :--- |
| **ISA** | `RV32IMC_Zicsr_Zifencei_Zicntr` |
| **Microarchitecture** | Multi-cycle FSM, non-pipelined, deterministic |
| **Privilege Modes** | Machine (M); optional User (U) in `SECURE` configuration |
| **Bus Interfaces** | Native ports for synchronous memory, with wait states + AXI4-Lite master/slave bridge |
| **Debug** | RISC-V External Debug via JTAG (debug spec 0.13, DTM + DM) |
| **Target FPGA** | Digilent Arty A7-100T |

---

## Features

- **Misaligned loads and stores** complete in hardware as two memory accesses, without a trap
- **Precise interrupts:** software, timer and external; one that a CSR write or `MRET` enables is taken before the next instruction
- **Debugger functions:** halt, resume, single-step, register and CSR inspection, system-bus memory access
- **PMP check of every word** of an instruction fetch, load or store, before any memory access (`SECURE`)
- **Smepmp rules:** Machine Mode Lockdown (`MML`), Machine Mode Whitelist Policy (`MMWP`), Rule Locking Bypass (`RLB`)
- **Plain SystemVerilog** without proprietary IP

---

## Performance

Measured on a Digilent Arty A7-100T, code and data in on-chip block RAM, GCC 14.2.0. CoreMark uses the unmodified EEMBC sources and runs for more than 10 seconds; Dhrystone is built without inlining.

| Benchmark | Default, 120 MHz | `SECURE`, 85 MHz |
| :--- | :---: | :---: |
| CoreMark, `rv32im` | **1.842 CoreMark/MHz**, 221 CoreMark | 1.646 CoreMark/MHz, 140 CoreMark |
| Dhrystone 2.1 | **0.751 DMIPS/MHz**, 90.1 DMIPS | 0.639 DMIPS/MHz, 54.3 DMIPS |

Board logs and the steps to reproduce the scores: [fpga/arty_bench/](fpga/arty_bench/).

---

## FPGA Implementation

Core only, placed and routed with AMD Vivado 2023.2 for the Artix-7 `xc7a100tcsg324-1` (slowest speed grade).

| | Default | `SECURE` |
| :--- | :---: | :---: |
| Clock (timing met) | 120 MHz | 85 MHz |
| LUTs | 1,793 | 3,047 |
| Registers | 749 | 1,083 |
| DSP blocks | 4 | 4 |
| Block RAM | 0 | 0 |

---

## Verification

| Method | Default | `SECURE` |
| :--- | :---: | :---: |
| RISC-V architecture tests (`riscv-arch-test`, Sail reference) | **132 / 132** | **210 / 210** |
| Random programs compared with Spike, instructions | 2,500,000 | 3,819,444 |
| Upstream `riscv-tests` | 66 / 68 | 67 / 68 |
| Formal proof: no access that the PMP or Smepmp rules deny | – | proved |

The other `riscv-tests` programs need trigger registers or, in the default configuration, PMP. Details: [tests.md](tests.md).

---

## Memory Interface

Two ports for memories that are read synchronously, such as FPGA block RAM. All signals are used on the rising clock edge.

| Signals | Use |
| :--- | :--- |
| `imem_en`, `imem_addr` → `imem_rdata` | Instruction read: address in one cycle, data in the next |
| `dmem_re`, `dmem_addr` → `dmem_rdata` | Data read, the same |
| `dmem_we`, `dmem_be`, `dmem_addr`, `dmem_wdata` | Data write, at the end of the cycle |
| `mem_stall` | 1 while the memory has not finished earlier accesses. The core waits, presents no new access, and takes read data in the first cycle with 0. Tie to 0 for a memory without wait states |

The address of the next instruction goes out in the last cycle of the one before, so a synchronous memory costs no extra cycle. An instruction read and a data write can be presented in the same cycle.

---

## Requirements

| Tool | Version | Purpose |
| :--- | :--- | :--- |
| **Icarus Verilog** | 12.0 or later | Core simulation (`iverilog` / `vvp`) |
| **Python** | 3.10 or later | Test-program builders and co-simulation |
| **RISC-V GCC** | 13.0 or later (`riscv-none-elf-*` or `riscv64-unknown-elf-*`) | Compiling SECURE (`archs`/`pmp`/`epmp`/`upriv`/`mml`) and FPGA test firmware |
| **Vivado** | 2023.2 *(optional)* | FPGA builds |

Set `RISCV_TC=/path/to/toolchain/bin` to point at a non-`PATH` toolchain.

---

## Build & Test

```bash
./build.sh            # smoke test
./build.sh cosim      # co-simulate against the golden RV32IM ISA model
./build.sh rvfi       # RISC-V Formal Interface trace self-check
./build.sh debug      # JTAG DTM + Debug Module bit-bang verification
./build.sh debugs     # the same with the SECURE config
./build.sh arch       # trap, interrupt, CSR and encoding rules
./build.sh archs      # the same plus PMP and User mode rules, SECURE config
./build.sh pmp        # SECURE config: User mode + PMP test program
./build.sh epmp       # SECURE config: Smepmp (mseccfg) rules test
./build.sh upriv      # SECURE config: U-mode CSR / MRET privilege checks
./build.sh mml        # SECURE config: Smepmp Machine Mode Lockdown rules
./build.sh ecc        # Register-file SECDED ECC unit test
./build.sh rsel       # register numbers of all compressed instructions
./build.sh axil       # AXI4-Lite bridge protocol validation
./build.sh fpga       # FPGA SoC simulation (UART banner + LED blink)
./build.sh clean      # remove build artifacts
./tests/run_tests.sh  # full regression battery checked against tests/expected.txt
```

`make` runs the smoke test; `make help` lists the shortcuts for the other scripts.

Every script exits non-zero unless the test prints its `PASS` verdict.

---

## Configuration Options

MIST-ES ships in two build-time configurations, selected by the `SECURE` RTL parameter or compile-time define `-DMIST_ES_SECURE`:

| Property / Feature | Default | SECURE |
| :--- | :--- | :--- |
| **Privilege Modes** | Machine (M) only | Machine (M) + User (U) |
| **Memory Protection** | — | 8-region PMP + Smepmp (`mseccfg`: MML, MMWP, RLB) |
| **Register File** | Plain 32×32-bit GPR | SECDED (39, 32) ECC; corrects single-bit errors |
| **Loads and stores** | 3 and 2 cycles | 4 and 3 cycles (PMP check) |
| **Target Use Case** | Smallest area footprint | Isolation, security, high reliability |
| **`misa` U-bit** | Not set | Set (bit 20 = 1) |
| **Locked PMP Regions** | — | Enforced on Machine mode as well |

---

## Repository Layout

```
MIST-ES/
├── rtl/
│   ├── mist_es_core.sv         multi-cycle datapath & control FSM
│   ├── mist_es_soc.sv          minimal SoC wrapper (IMEM, DRAM, CLINT, tohost)
│   ├── mist_es_debug.sv        JTAG DTM + RISC-V Debug Module (0.13 spec)
│   ├── mist_es_axil.sv         AXI4-Lite master/slave adapter & SoC wrapper
│   └── common/                 shared leaf cells (ALU, MulDiv, RegFile, RegFile ECC,
│                               CSR, RVC, ImmGen, Branch, Decode, PMP)
├── tb/                         testbenches (tb_mist_es.sv, RVFI, debug, ECC, AXI)
├── tests/                      regression test runner and baseline
│   ├── run_tests.sh            automated regression runner (checks against tests/expected.txt)
│   ├── expected.txt            expected verdicts
│   └── formal/                 proof of the PMP access rules
├── verif/                      architecture tests and comparison with Spike: set-up and results
├── fpga/                       FPGA top-level SoC wrapper, Digilent Arty A7-100T constraints, benchmarks (arty_bench/)
├── programs/                   assembly smoke test builders
├── sw/                         firmware, binary-to-hex utilities, bring-up tests
└── tools/                      golden Python ISA model + co-simulation driver
```

---

## License

Released under the [MIT License](LICENSE) — free for commercial, research, and academic use.
