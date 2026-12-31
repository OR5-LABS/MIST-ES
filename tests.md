# Verification and test report: MIST-ES

## 1. Summary

MIST-ES is a multi-cycle RV32IMC core with Zicsr, Zifencei and the counters `cycle` and `instret`. The default configuration has Machine mode; `SECURE` adds
User mode, 8 PMP regions with Smepmp, and a register file with error correction. The results belong to RTL commit `b8ec53e`; later
commits change only comments in `rtl/`.

| Test | What it checks | Default | `SECURE` | Section |
| :--- | :--- | :--- | :--- | :---: |
| Repository regression | All targets of `build.sh` | **15 / 15**, both configurations together | | [2](#2-repository-regression) |
| Architecture tests | Every instruction group, traps, CSRs, interrupts, User mode, PMP | **132 / 132** | **210 / 210** | [4](#4-risc-v-architecture-tests) |
| Random programs against Spike | Every instruction and the trap state | 2,500,000 instructions, 0 differences | 3,819,444 instructions, 0 differences | [5](#5-random-programs-against-spike) |
| Upstream `riscv-tests` | `rv32ui`, `um`, `uc`, `mi` | 66 / 68 | 67 / 68 | [6](#6-upstream-riscv-tests) |
| Formal proof | PMP access rules | – | proved, 8 regions | [7](#7-formal-proof-of-the-pmp-access-rules) |
| All instruction codes | Legal codes run, all others trap | no error | no error | [9](#9-check-of-all-instruction-codes) |
| Planted bugs | The tests notice an error in the RTL | 17 / 17 found, both configurations together | | [10](#10-test-bench-quality) |
| CoreMark and Dhrystone on the board | Self-checking benchmarks | validated at 120 MHz | validated at 85 MHz | [11](#11-benchmarks-on-the-board) |

**Versions.** Verilator 5.036, Icarus Verilog 12.0, xPack GCC 14.2.0, Spike `7d673bd`, `riscv-arch-test` `ff048d2` with Sail 0.17.1
and GCC 15.2.0-1, `riscv-tests` `d11abcf`, AMD Vivado 2023.2.

## 2. Repository regression

`./tests/run_tests.sh` compares the exit code and the number of PASS and FAIL lines of every target of `build.sh`
with `tests/expected.txt`. All 15 targets pass, with no FAIL line.

| Target | Configuration | What it checks | PASS lines | Result |
| :--- | :--- | :--- | :---: | :---: |
| `sim` | default | Smoke program: ALU, multiply, divide, branches, loads, stores, CSR access, trap and return | 1 | pass |
| `cosim` | default | The 142 retired instructions of the smoke program against a Python model of RV32IM | 1 | pass |
| `rvfi` | default | Retirement trace over 142 instructions: order, next address, `x0` | 2 | pass |
| `debug` | default | JTAG debugging: halt, resume, register, CSR and memory access, single step | 2 | pass |
| `debugs` | `SECURE` | The same, and `dcsr.prv` and a fault in User mode | 2 | pass |
| `arch` | default | Trap, interrupt, CSR and encoding rules, checks 0 to 9 of section 3 | 1 | pass |
| `archs` | `SECURE` | The same and checks 10 to 20: PMP and User mode | 1 | pass |
| `pmp` | `SECURE` | User mode reads and writes a granted region; a store outside it faults | 1 | pass |
| `epmp` | `SECURE` | `mseccfg.MMWP`: Machine mode is denied where no rule matches | 1 | pass |
| `upriv` | `SECURE` | User mode: Machine CSRs and `MRET` trap, `mtval` holds the instruction, `mscratch` keeps its value | 1 | pass |
| `mml` | `SECURE` | `mseccfg.MML` and `RLB`: five rules of section 3 | 1 | pass |
| `ecc` | register file | All 39 single-bit errors corrected and all 741 double-bit errors detected in a stored word, for 8 data values | 1 | pass |
| `rsel` | decoder | Early register numbers against the full expansion for all 65,536 halfwords: 22,773 numbers of `rs1` and 10,432 of `rs2` compared | 1 | pass |
| `axil` | default | Smoke program over the AXI4-Lite adapter and a memory slave | 2 | pass |
| `fpga` | default | Demo SoC: 28 characters over the UART, LED | 2 | pass |

## 3. Directed tests

`sw/arch_test.S` (`arch`, `archs`), checks 0 to 9 in both configurations, 10 to 20 with `SECURE`:

| Check | Rule |
| :---: | :--- |
| 0, 9 | Accesses to CSRs that do not exist, writes to read-only CSRs and reserved encodings trap |
| 1, 2, 3 | `mie`, `mepc` and `mtvec` keep implemented bits only; `mcycle` is writable |
| 4 | An instruction that traps does not count in `minstret` |
| 5, 6 | An interrupt enabled by a CSR write or by `MRET` is taken before the next instruction |
| 7 | A software interrupt comes before a timer interrupt |
| 8 | `WFI` and compressed HINT encodings are legal |
| 10, 11, 13 | A load, store or instruction over two words faults if only the second word is denied; `mtval` is that word; nothing is written |
| 12 | An illegal load format traps as illegal, whatever its address |
| 14 | A divide that traps does not disturb a multiply in the handler |
| 15, 16, 17 | `pmpcfg` keeps legal values only; a locked TOR rule locks the address below it; regions 8 to 15 read zero |
| 18, 19, 20 | In User mode: interrupts are enabled whatever `mstatus.MIE` says, `mstatus.TW` applies, counters are not readable |

`sw/mml_test.S` (`mml`):

| Step | Rule |
| :---: | :--- |
| 1 | A Machine-mode load from a User-mode region faults |
| 2 | A Machine-mode store where no rule matches is allowed without `MMWP` |
| 3 | A Machine-mode jump to an address without a rule faults |
| 4 | A new executable Machine-mode rule is ignored |
| 5 | `RLB` stays 0 while a locked rule exists |

`tb/tb_mist_es_debug.sv` (`debug`, `debugs`) drives the JTAG pins:

| Step | Check |
| :---: | :--- |
| 1, 2 | `IDCODE`; halt request, `dmstatus` shows the halted hart |
| 3, 4, 5 | Read of `x1`, `misa` and `dpc`; write and read of `x31` |
| 6 | Memory word written and read over the system bus |
| 7 | Resume; the program goes on |
| 8 | A single step executes one instruction and halts again |
| 9 | A single step takes no pending interrupt |
| 10 | A step over an instruction that traps ends at the trap handler |
| 11 | `SECURE`: `dcsr.prv` shows User mode; a fetch without a PMP rule traps with cause 1 |

## 4. RISC-V architecture tests

`riscv-arch-test` `ff048d2`, reference model Sail 0.17.1, GCC 15.2.0-1. Every program compares its results with values computed by the
Sail model. `mtime` advances every second clock of the core.

| Group | Default | `SECURE` |
| :--- | :---: | :---: |
| I | 39 / 39 | 39 / 39 |
| M, Zmmul | 12 / 12 | 12 / 12 |
| Zca | 26 / 26 | 26 / 26 |
| Zicsr, Zicntr, Zifencei | 9 / 9 | 9 / 9 |
| Exceptions | 5 / 5 | 6 / 6 |
| Interrupts | 12 / 12 | 22 / 22 |
| Machine-mode CSRs and trap return (Sm) | 29 / 29 | 29 / 29 |
| User mode | – | 9 / 9 |
| PMP | – | 58 / 58 |
| **Total** | **132 / 132** | **210 / 210** |

Set-up: [verif/README.md](verif/README.md).

## 5. Random programs against Spike

Random programs run at the same time on the RTL and on Spike, the RISC-V reference simulator (`verif/spike/`).

| Compared | When |
| :--- | :--- |
| Address, encoding, destination register and value, memory writes | every retired instruction |
| Privilege, `mstatus`, `mie`, `mtvec`, `mepc`, `mcause`, `mtval`, `mscratch`; with `SECURE` all PMP registers and `mseccfg` | every retired instruction |
| Cause and return address of each interrupt | every interrupt |
| The whole memory | end of each program |

The programs contain straight code, branches, loops, calls, self-modifying code, divides, CSR accesses, traps and interrupts at random
moments; with `SECURE` also User-mode sections, `MPRV`, `TW`, PMP and Smepmp rules. Each seed is one program of up to 10,000 instructions.

| Run | Seeds | Instructions | In User mode | Traps | Interrupts | Differences |
| :--- | :--- | ---: | ---: | ---: | ---: | :---: |
| Default | 10000 to 10199 | 2,000,000 | – | 55,106 | 133,427 | 0 |
| Default, random wait states | 20000 to 20049 | 500,000 | – | 14,280 | 34,708 | 0 |
| `SECURE` | 10000 to 10249 | 2,102,419 | 67,730 | 94,468 | 128,684 | 0 |
| `SECURE`, random wait states | 20000 to 20064 | 571,911 | 19,842 | 25,382 | 34,427 | 0 |
| `SECURE`, wrong register bits | 30000 to 30064 | 572,125 | 19,463 | 23,700 | 38,495 | 0 |
| `SECURE`, wrong register bits and wait states | 30000 to 30064 | 572,989 | 19,347 | 23,600 | 39,751 | 0 |

"Wrong register bits": a bit of a stored register word is inverted or restored about every 13th cycle, never two in one word. The core
repeated 798,244 instructions after a correction, and all results stay equal to Spike.

**Accepted differences.** The specification leaves these open; the bench counts each:

| Behaviour of MIST-ES | `SECURE` | `SECURE`, wait states |
| :--- | ---: | ---: |
| A misaligned access over two PMP rules is split; each word is allowed | 4,238 | 796 |
| Second word of a misaligned access denied: `mtval` is the address of that word | 1,844 | 396 |
| `mtvec.MODE` reads 0, direct mode | 125 | 32 |
| `mcycle` counts clock cycles | 367 | 122 |
| `marchid` is chosen by the implementation | 107 | 31 |
| `mip` shows the interrupt lines | 34 | 5 |

The interrupt was taken directly after the CSR write or `MRET` that enabled it 113,324 times in the default run and 111,750 times in the `SECURE` run.

## 6. Upstream riscv-tests

`riscv-tests` `d11abcf`:

| Group | Default | `SECURE` |
| :--- | :---: | :---: |
| `rv32ui` | 43 / 43 | 43 / 43 |
| `rv32um` | 8 / 8 | 8 / 8 |
| `rv32uc` | 1 / 1 | 1 / 1 |
| `rv32mi` | 14 / 16 | 15 / 16 |
| **Total** | **66 / 68** | **67 / 68** |

| Program | Reason |
| :--- | :--- |
| `rv32mi/breakpoint` | For cores with trigger registers |
| `rv32mi/pmpaddr` | For cores with PMP; passes with `SECURE` |

## 7. Formal proof of the PMP access rules

`tests/formal/pmp_access.sh`, `SECURE` with 8 regions: yosys with the slang frontend, `yosys-smtbmc`, solver Boolector. k-induction with
k = 3 and a base case of 5 steps; the proof holds for any run length. Result: **proved**.

The proof covers any program, any rules, any `mseccfg`, any interrupts, wait states and debugger actions. The rules are written a second
time from the specification, separately from the RTL. The product of the multiplier is replaced by an arbitrary value, because no
property depends on it.

| Property | Assertions in `pmp_access.sv` |
| :--- | :--- |
| An access fault is reported only if the rules deny a word of the access, with the right cause | `A_fetch`, `A_exec`, `A_load`, `A_store`, `A_cause` |
| A denied fetch, load or store always traps | `B_fetch`, `B_data1`, `B_data2`, `B_done` |
| Every access on the data bus is allowed by the rules | `C_bus` |
| An instruction that traps writes no register and no memory | `D_reg`, `D_next` |
| A denied fetch writes no CSR except those of the trap, executes no `MRET` and starts no divide | `E_csr`, `E_div` |

## 8. Instruction timing

Clock cycles with fetch, measured in simulation over 16 instructions each, memory without wait states:

| Instruction | Default | `SECURE` |
| :--- | :---: | :---: |
| ALU, shift, branch, jump, CSR access | 2 | 2 |
| Load / over two words | 3 / 4 | 4 / 7 |
| Store / over two words | 2 / 3 | 3 / 6 |
| Multiply | 4 | 4 |
| Divide / remainder | 37 / 38 | 37 / 38 |

A 32-bit instruction that starts in the middle of a word takes one more cycle to fetch. With `SECURE`, an instruction that reads
a register with a wrong bit takes two more cycles.

## 9. Check of all instruction codes

Every code goes through the decoder of the core, and its illegal-instruction signal is compared with the list of instructions made from
`riscv-opcodes`; the list itself was compared with Spike. `SECURE` ran in Machine mode and in User mode, there with `mstatus.TW` 0 and 1.

| Codes | Configuration | Codes that run without being an instruction | Instructions that trap |
| :--- | :--- | :---: | :---: |
| All 2^30 32-bit codes and all 16-bit codes | Default, RV32IMC_Zicsr_Zifencei | 0 | 0 |
| The same | `SECURE`, with User mode | 0 | 0 |

## 10. Test bench quality

**Planted bugs.** 17 errors were put into copies of the RTL, one at a time, mostly in the paths that set the clock. Each was found by at least
one of three methods: the repository tests, the PMP proof (here with 2 regions) and the comparison with Spike.

| Planted error | Repository tests | Proof | Spike, first difference |
| :--- | :--- | :---: | :--- |
| `BLTU` and `BGEU` compare signed | cosim | – | seed 40000, instruction 3,947 |
| Remainder not corrected | sim, cosim, rvfi, debug, debugs, axil, fpga | – | seed 40000, instruction 234 |
| Early register number of `C.LWSP` | rsel | – | seed 40000, instruction 75 |
| Early `x0` operand of `C.MV` | rsel | – | seed 40000, instruction 176 |
| Only the first operand is corrected | – | – | seed 40001, instruction 88 |
| New fetch while the second word of a denied instruction is still being read | – | – | access while the memory is busy |
| Second half of a straddling instruction: the first word is read again | archs, pmp, epmp, upriv, mml, fpga | found | seed 40000, instruction 76 |
| Interrupt one instruction late after a CSR write | arch, archs | – | seed 40001, instruction 3,700 |
| Wrong byte taken in a misaligned load | – | – | seed 40000, instruction 183 |
| A write to `minstret` counts itself | – | – | seed 40002, instruction 3,120 |
| `MRET` takes effect before the ECC correction | – | found | seed 40001, instruction 232 |
| Address of a denied second word lost | archs | – | – |
| Memory access before the PMP result | – | found | seed 40002, instruction 300 |
| Fetch checked with the data privilege (`MPRV`) | – | found | seed 40002, instruction 267 |
| Second word of a misaligned access not checked | archs | found | seed 40001, instruction 1,231 |
| A trapping instruction writes its result | – | found | seed 40000, instruction 110 |
| Result written half a cycle later | sim, cosim, rvfi, debug, debugs, arch, axil, fpga | found | seed 40000, instruction 8 |

**Verdicts.** `build.sh` accepts a run only if the output has the PASS line of the test and no failure, timeout or mismatch.

## 11. Benchmarks on the board

Digilent Arty A7-100T, code and data in on-chip block RAM, xPack GCC 14.2.0, `-march=rv32im_zicsr`. CoreMark uses the
unmodified EEMBC sources. Dhrystone 2.1 is built without inlining. Both check their results and print them over the UART.

| Benchmark | Configuration | Run | Cycles | Time from cycles | Time measured by the PC | Score |
| :--- | :--- | :--- | ---: | ---: | ---: | :--- |
| CoreMark 1.0 | Default, 120 MHz | 6,000 iterations, CRCs correct | 3,256,641,681 | 27.14 s | 27.14 s | **1.842 CoreMark/MHz** (221.1 CoreMark) |
| Dhrystone 2.1 | Default, 120 MHz | 500,000 runs | 378,500,039 | 3.15 s | 3.17 s | **0.752 DMIPS/MHz** (90.2 DMIPS) |
| CoreMark 1.0 | `SECURE`, 85 MHz | 4,250 iterations, CRCs correct | 2,581,425,817 | 30.37 s | 30.36 s | 1.646 CoreMark/MHz (139.9 CoreMark) |
| Dhrystone 2.1 | `SECURE`, 85 MHz | 500,000 runs | 445,000,042 | 5.24 s | 5.23 s | 0.639 DMIPS/MHz (54.4 DMIPS) |

The scores are computed from the cycle counts and rounded.
The time measured by the PC is the interval between the UART lines printed at the start and at the
end of the run.

**Memory timing.** The block RAMs are read synchronously on the rising edge, address in one cycle and data in the next, without wait
states. The core also works with memories that have wait states.

**Compiler options.** CoreMark: `-O3 -funroll-all-loops -finline-limit=10000 --param max-inline-insns-auto=200 -mbranch-cost=1 -fno-code-hoisting -fno-if-conversion2`. Dhrystone: `-O3 -fno-inline -mbranch-cost=1 -fno-code-hoisting -fno-if-conversion2`.

| CoreMark check | Default, 6,000 iterations | `SECURE`, 4,250 iterations |
| :--- | :--- | :--- |
| Seed CRC | `0xe9f5` | `0xe9f5` |
| List, matrix, state CRC | `0xe714`, `0x1fd7`, `0x8e3a` | `0xe714`, `0x1fd7`, `0x8e3a` |
| Final CRC | `0xa14c` | `0x3978` |

## 12. FPGA implementation

AMD Vivado 2023.2, `xc7a100tcsg324-1`, benchmark SoC after place and route with `fpga/arty_bench/scripts/build.tcl`. Share of the core:

| | Default | `SECURE` |
| :--- | ---: | ---: |
| Clock | 120 MHz | 85 MHz |
| Worst setup slack | +0.035 ns | +0.109 ns |
| Worst hold slack | +0.123 ns | +0.122 ns |
| LUTs | 1,793 | 3,047 |
| of these memory | 44 | 56 |
| Registers | 749 | 1,083 |
| DSP blocks | 4 | 4 |
| Block RAM | 0 | 0 |

| Part | Default: LUTs, registers | `SECURE`: LUTs, registers |
| :--- | ---: | ---: |
| Register file | 76, 0 | 172, 0 |
| CSR file | 569, 330 | 1,686, 643 |
| Multiply/divide unit | 232, 160 | 228, 160 |

## 13. Tool versions of the regression

The 15 targets pass from a fresh clone with Icarus Verilog 12.0 and GCC 13.2.0, the versions of the GitHub test (Ubuntu 24.04). Architecture
tests, Spike comparison and `riscv-tests` run with Verilator 5.036.

## 14. Errors found and fixed

The architecture tests on the version before `98509d5` gave 111 / 132 in the default configuration. Commit `98509d5` corrects:

| Error | Test that covers it |
| :--- | :--- |
| `SECURE`: the second word of a misaligned load, store or fetch was not checked by the PMP | `arch_test` 10, 11, 13 |
| `SECURE`: the lower address of a locked TOR rule could be changed; regions 8 to 15 could be written although they have no effect; `pmpcfg` kept reserved values | `arch_test` 15, 16, 17 |
| An interrupt enabled by a CSR write or `MRET` was taken late | `arch_test` 5, 6 |
| Order of software and timer interrupt | `arch_test` 7 |
| Unknown CSRs and reserved encodings did not trap | `arch_test` 0, 9 |
| `mie`, `mepc`, `mtvec` kept bits that do not exist; `mcycle` could not be written | `arch_test` 1, 2, 3 |
| `minstret` counted instructions that trap | `arch_test` 4 |
| `WFI` and compressed HINT encodings trapped | `arch_test` 8 |
| A divide that traps started the divider | `arch_test` 14 |
| User mode: interrupts depended on `mstatus.MIE`; `mstatus.TW` was missing; the counters were readable | `arch_test` 18, 19, 20 |
| A single step took interrupts; `dcsr.prv` and `dcsr.ebreaku` were missing | `debug`, `debugs` |

## 15. Reproducing the results

```bash
./tests/run_tests.sh                            # section 2, needs Icarus Verilog and a RISC-V GCC
tests/formal/pmp_access.sh <work dir>           # section 7, needs yosys with slang and Boolector
fpga/arty_bench/bench.sh -f 120                 # section 11, CoreMark
fpga/arty_bench/bench.sh -b dhrystone -f 120    # section 11, Dhrystone
fpga/arty_bench/bench.sh -s -f 85               # section 11, CoreMark with SECURE=1
fpga/arty_bench/bench.sh -s -b dhrystone -f 85  # section 11, Dhrystone with SECURE=1
```

Architecture tests and the comparison with Spike: [verif/README.md](verif/README.md).
