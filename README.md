<div align="center">

# MIST-ES

**Compact multi-cycle RV32IMC core with optional User mode and memory protection, for embedded control and small FPGA systems**

<p align="center">
  <img src="https://img.shields.io/badge/ISA-RV32IMC-orange" alt="ISA"/>
  <img src="https://img.shields.io/badge/Pipeline-Multi--cycle-purple" alt="Pipeline"/>
  <img src="https://img.shields.io/badge/CoreMark%2FMHz-1.84-0969da" alt="CoreMark/MHz"/>
  <img src="https://img.shields.io/badge/DMIPS%2FMHz-0.75-0969da" alt="DMIPS/MHz"/>
  <img src="https://img.shields.io/badge/Artix--7-120%20MHz-0969da" alt="Artix-7 clock"/>
  <a href="https://github.com/OR5-LABS/MIST-ES/actions/workflows/ci.yml"><img src="https://github.com/OR5-LABS/MIST-ES/actions/workflows/ci.yml/badge.svg" alt="CI"/></a>
  <img src="https://img.shields.io/badge/License-MIT-green" alt="License"/>
  <a href="https://www.linkedin.com/company/open-risc-v/"><img src="https://img.shields.io/badge/LinkedIn-Follow-0077B5" alt="LinkedIn"/></a>
  <a href="https://or5.org"><img src="https://img.shields.io/badge/Visit-or5.org-brightgreen" alt="or5.org"/></a>
</p>

</div>

![Block diagram of MIST-ES: fetch, execute, memory, multiply and divide, with registers, CSRs and memory protection](diagram.svg)

## Overview

MIST-ES executes one instruction at a time in a small state machine and runs from ordinary synchronous memories. Two configurations are built from the same source: the default Machine-mode core of 1,793 LUTs, and `SECURE` with User mode, physical memory protection and an error-correcting register file.

| | |
| :--- | :--- |
| **ISA** | `RV32IMC_Zicsr_Zifencei`, counters `cycle` and `instret` |
| **Microarchitecture** | Multi-cycle, non-pipelined: ALU, branch and jump 2 cycles, load 3, multiply 4 |
| **Memory protection** | 8 PMP regions with Smepmp (`SECURE`) |
| **Register file** | 32 × 32 bits; SECDED (39, 32) code with `SECURE` |
| **Privilege modes** | Machine (M); Machine and User (U) with `SECURE` |
| **Interrupts** | Machine timer, software and external |
| **Memory interface** | Separate instruction and data ports for synchronous memories, with a wait input; AXI4-Lite master adapter |
| **Debug** | RISC-V External Debug 0.13 over JTAG |
| **Target FPGA** | Digilent Arty A7-100T |

## Features

- **Misaligned loads and stores** complete in hardware as two memory accesses
- **Precise interrupts:** one that a CSR write or `MRET` enables is taken before the next instruction
- **PMP check of every word** of a fetch, load or store: a denied load or store makes no memory access, and a denied instruction is not executed
- **Smepmp rules:** Machine Mode Lockdown (`MML`), Machine Mode Whitelist Policy (`MMWP`), Rule Locking Bypass (`RLB`)
- **Register error correction:** single-bit errors are corrected before the instruction uses the value (`SECURE`)
- **Debugger functions:** halt, resume, single step, register and CSR access, memory access over the system bus
- **Plain SystemVerilog** without proprietary IP

## Performance

Measured on a Digilent Arty A7-100T, code and data in block RAM, GCC 14.2.0, `rv32im`, unmodified EEMBC CoreMark sources.

| Benchmark | Default, 120 MHz | Per MHz | `SECURE`, 85 MHz | Per MHz |
| :--- | :---: | :---: | :---: | :---: |
| CoreMark | **221.1** | 1.842 | **139.9** | 1.646 |
| Dhrystone 2.1 | **90.2 DMIPS** | 0.752 | **54.4 DMIPS** | 0.639 |

Steps to repeat the runs: [fpga/arty_bench/](fpga/arty_bench/README.md).

## FPGA Implementation

The core in the benchmark SoC, placed and routed with AMD Vivado 2023.2 for the Artix-7 `xc7a100tcsg324-1`.

| | Default | `SECURE` |
| :--- | :---: | :---: |
| Clock (timing met) | 120 MHz | 85 MHz |
| LUTs | 1,793 | 3,047 |
| Registers | 749 | 1,083 |
| DSP blocks | 4 | 4 |
| Block RAM | 0 | 0 |

## Verification

| Method | Default | `SECURE` |
| :--- | :---: | :---: |
| RISC-V architecture tests (Sail reference), `mtime` advancing every second clock | **132 / 132** | **210 / 210** |
| Random programs with interrupts against Spike, 0 differences | 2,500,000 instructions | 3,819,444 instructions |
| Formal proof of the PMP access rules | – | proved, 8 regions |
| Upstream `riscv-tests` | 66 / 68 | 67 / 68 |

Full report: [tests.md](tests.md).

## Getting Started

### Requirements

| Tool | Version | Purpose |
| :--- | :--- | :--- |
| **Icarus Verilog** | 12.0 or later | RTL simulation |
| **RISC-V GCC** | 13.2 or later (`riscv-none-elf-*` or `riscv64-unknown-elf-*`) | Test programs, FPGA demo, benchmarks |
| **Python** | 3.10 or later | Test programs and co-simulation |
| **Vivado** | 2023.2 *(optional)* | FPGA builds |

Set `RISCV_TC=/path/to/toolchain/bin` if the RISC-V compiler is not on `PATH`.

### Build and test

```bash
./build.sh            # smoke test
./build.sh cosim      # smoke program against a Python model of RV32IM
./build.sh rvfi       # check of the RVFI trace
./build.sh debug      # JTAG debugging; debugs: with SECURE
./build.sh arch       # trap, interrupt and CSR rules; archs: with SECURE, PMP and User mode rules added
./build.sh pmp        # SECURE: User mode and PMP
./build.sh epmp       # SECURE: Machine Mode Whitelist Policy
./build.sh mml        # SECURE: Machine Mode Lockdown and Rule Locking Bypass
./build.sh upriv      # SECURE: CSR and MRET rules in User mode
./build.sh ecc        # error correction of the register file
./build.sh rsel       # early register numbers of all 16-bit codes
./build.sh axil       # smoke program over the AXI4-Lite adapter
./build.sh fpga       # demo SoC: UART text and LED
./tests/run_tests.sh  # all targets against tests/expected.txt
```

## Configurations

`SECURE` is a parameter of the core and a compile-time define of the SoC (`-DMIST_ES_SECURE`):

| | Default | `SECURE` |
| :--- | :--- | :--- |
| Privilege modes | M | M and U, `misa` bit 20 set |
| Memory protection | – | 8 PMP regions, Smepmp; locked regions apply to Machine mode as well |
| Register file | 32 × 32 bits | SECDED (39, 32), corrects single-bit errors |
| Aligned load / store | 3 / 2 cycles | 4 / 3 cycles |

Memory ports, AXI4-Lite adapter and SoC memory maps: [docs/reference.md](docs/reference.md).

## Repository Layout

```
MIST-ES/
├── rtl/
│   ├── mist_es_core.sv         datapath and control state machine
│   ├── mist_es_soc.sv          minimal SoC wrapper (IMEM, DRAM, CLINT, tohost)
│   ├── mist_es_debug.sv        JTAG transport and RISC-V Debug Module
│   ├── mist_es_axil.sv         AXI4-Lite master adapter and simulation SoC
│   └── common/                 ALU, multiply/divide, register files, CSR file, decoder, PMP
├── tb/                         testbenches
├── tests/                      regression runner, baseline (expected.txt), PMP proof (formal/)
├── verif/                      architecture tests and comparison with Spike
├── fpga/                       demo SoC for the Arty A7-100T, benchmark SoC (arty_bench/)
├── programs/                   generator of the smoke program
├── sw/                         directed test programs, FPGA demo
├── tools/                      Python RV32IM model and co-simulation
└── docs/                       memory ports, bus adapter, memory maps
```

## Documentation

- [tests.md](tests.md): verification and test report
- [docs/reference.md](docs/reference.md): memory ports, AXI4-Lite adapter, memory maps
- [verif/README.md](verif/README.md): set-up of the architecture tests and the comparison with Spike
- [fpga/arty_bench/README.md](fpga/arty_bench/README.md): benchmarks on the board

## License

[MIT](LICENSE)
