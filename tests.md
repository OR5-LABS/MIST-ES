# Verification and test report: MIST-ES

MIST-ES is a multi-cycle RV32IMC core with Zicsr, Zifencei and Zicntr. The default configuration has
Machine mode only; `SECURE` adds User mode, 8 PMP regions with Smepmp, and a register file with
error correction. All results below belong to RTL commit `b8ec53e`. Simulators: Verilator 5.036
and Icarus Verilog 12.

## 1. Summary

| Method | Default | `SECURE` |
| :--- | :--- | :--- |
| RISC-V architecture tests (`riscv-arch-test` `ff048d2`, Sail 0.17.1 reference) | **132 / 132** | **210 / 210** |
| Random programs compared with Spike | 2,000,000 instructions, 0 differences | 2,102,419 instructions, 0 differences |
| The same with random memory wait states | 500,000 instructions, 0 differences | 571,911 instructions, 0 differences |
| The same with wrong bits in the register file | – | 1,145,114 instructions, 0 differences |
| Upstream `riscv-tests` (`d11abcf`) | 66 / 68 | 67 / 68 |
| Formal proof of the PMP access rules | – | proved, 8 regions |
| CoreMark and Dhrystone on the Arty A7-100T | validated, 1.842 CoreMark/MHz and 0.751 DMIPS/MHz at 120 MHz | validated, 1.646 CoreMark/MHz and 0.639 DMIPS/MHz at 85 MHz |

## 2. Repository regression

`./tests/run_tests.sh` compares the exit code and the number of PASS and FAIL lines of every target
with `tests/expected.txt`. All 15 targets pass.

| Target of `build.sh` | What it checks |
| :--- | :--- |
| `sim`, `cosim` | Smoke program; its retired instructions against a Python RV32IM model |
| `rvfi` | Consistency of the retirement trace |
| `debug`, `debugs` | JTAG debugging in both configurations: halt, resume, register, CSR and memory access; a single step ends at the trap handler if the instruction traps, and takes no pending interrupt; `dcsr.prv` |
| `arch`, `archs` | The rules in the table below |
| `pmp`, `epmp`, `mml` | PMP, `mseccfg.MMWP` and `RLB`, Machine Mode Lockdown |
| `upriv` | User mode cannot access Machine CSRs or execute `MRET` |
| `ecc` | Every single-bit error in a stored word is corrected and every double-bit error is detected, for 8 data values |
| `rsel` | The register numbers taken early from an instruction word, against the full expansion, for all 65,536 halfwords |
| `axil` | AXI4-Lite bridge |
| `fpga` | Demo SoC: UART text and LED |

`sw/arch_test.S`, checks 0 to 9 in both configurations, 10 to 20 with `SECURE`:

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

## 3. RISC-V architecture tests

Every test compares its results with values computed by the Sail RISC-V model.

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

## 4. Comparison with Spike

Random programs run at the same time on the RTL and on Spike, the RISC-V reference simulator. After
every instruction the bench compares the address, the register result, the memory writes and the trap
state: privilege, `mstatus`, `mie`, `mtvec`, `mepc`, `mcause`, `mtval`, `mscratch`, and with
`SECURE` all PMP registers and `mseccfg`. Interrupts arrive at random moments.

| Run | Instructions | In User mode | Traps | Interrupts | Differences |
| :--- | ---: | ---: | ---: | ---: | :---: |
| Default | 2,000,000 | – | 55,106 | 133,427 | 0 |
| Default, random wait states | 500,000 | – | 14,280 | 34,708 | 0 |
| `SECURE` | 2,102,419 | 67,730 | 94,468 | 128,684 | 0 |
| `SECURE`, random wait states | 571,911 | 19,842 | 25,382 | 34,427 | 0 |
| `SECURE`, wrong register bits | 572,125 | 19,463 | 23,700 | 38,495 | 0 |
| `SECURE`, wrong register bits and wait states | 572,989 | 19,347 | 23,600 | 39,751 | 0 |

In the runs with wrong register bits, a bit of a stored word is inverted or restored about every 13th cycle, never two in one word. The core
repeated 798,244 instructions after a correction and the results did not differ.

The bench accepts behaviour that the specification leaves open, for example that a misaligned access
is checked by the PMP word by word, and counts each case; the counts are in the log.

## 5. Formal proof of the PMP access rules

`tests/formal/pmp_access.sh` proves with k-induction, for `SECURE` with 8 regions and for any program,
any rules, any `mseccfg`, any interrupts, wait states and debugger actions:

- an access fault is reported exactly when the rules deny a word of the access, with the right cause;
- a denied fetch, load or store makes no access on the data bus;
- an instruction that traps writes no register, and a denied one changes no CSR.

The rules in the proof are written separately from the RTL. The product of the multiplier is replaced
by an arbitrary value, because no property depends on it.

**Planted bugs.** 17 errors were put into copies of the RTL, one at a time, mostly in the paths that set the clock: early fetch
address and register numbers, registered write-back, PMP check in its own cycle, ECC correction, trap CSRs, divider. Each was found by at
least one of the repository tests, the comparison with Spike, and the proof.

## 6. Upstream riscv-tests

`rv32ui`, `rv32um`, `rv32uc` and `rv32mi`: 66 of 68 pass in the default configuration, 67 of 68 with `SECURE`.

| Test | Reason |
| :--- | :--- |
| `rv32mi/breakpoint` | Tests trigger registers, which this core does not have |
| `rv32mi/pmpaddr` | Tests PMP, which the default configuration does not have |

## 7. Benchmarks on the board

Digilent Arty A7-100T, code and data in on-chip block RAM, xPack GCC 14.2.0, `-march=rv32im_zicsr`. CoreMark uses the
unmodified EEMBC sources. Dhrystone 2.1 is built without inlining.

| Benchmark | Configuration | Run | Cycles | Time from cycles | Time measured by the PC | Score |
| :--- | :--- | :--- | ---: | ---: | ---: | :--- |
| CoreMark 1.0 | Default, 120 MHz | 6,000 iterations, CRCs correct | 3,256,641,681 | 27.14 s | 27.14 s | **1.842 CoreMark/MHz** (221.1 CoreMark) |
| Dhrystone 2.1 | Default, 120 MHz | 500,000 runs | 378,500,039 | 3.15 s | 3.17 s | **0.751 DMIPS/MHz** (90.1 DMIPS) |
| CoreMark 1.0 | `SECURE`, 85 MHz | 4,250 iterations, CRCs correct | 2,581,425,817 | 30.37 s | 30.36 s | 1.646 CoreMark/MHz (139.9 CoreMark) |
| Dhrystone 2.1 | `SECURE`, 85 MHz | 500,000 runs | 445,000,042 | 5.24 s | 5.23 s | 0.639 DMIPS/MHz (54.3 DMIPS) |

The time measured by the PC is the interval between the UART lines printed at the start and at the
end of the run.

**Memory timing.** The block RAMs are read synchronously on the rising edge, address in one cycle and data in the next, without wait
states. The core also works with slower memory, at a lower score.

**Compiler options.** CoreMark: `-O3 -funroll-all-loops -finline-limit=10000 --param max-inline-insns-auto=200 -mbranch-cost=1 -fno-code-hoisting -fno-if-conversion2`. Dhrystone: `-O3 -fno-inline -mbranch-cost=1 -fno-code-hoisting -fno-if-conversion2`.

Logs: [fpga/arty_bench/results/](fpga/arty_bench/results/).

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

## 9. FPGA implementation

AMD Vivado 2023.2, `xc7a100tcsg324-1`, benchmark SoC after place and route, timing met. Core only:

| | Default | `SECURE` |
| :--- | ---: | ---: |
| Clock | 120 MHz | 85 MHz |
| Worst setup, hold slack | +0.035, +0.123 ns | +0.109, +0.122 ns |
| LUTs | 1,793 | 3,047 |
| Registers | 749 | 1,083 |
| DSP blocks | 4 | 4 |
| Block RAM | 0 | 0 |

## 10. Reproducing the results

```bash
./tests/run_tests.sh                            # section 2, needs Icarus Verilog and a RISC-V GCC
tests/formal/pmp_access.sh <work dir>           # section 5, needs yosys with slang and Boolector
fpga/arty_bench/bench.sh -f 120                 # CoreMark on the board
fpga/arty_bench/bench.sh -b dhrystone -f 120    # Dhrystone on the board
fpga/arty_bench/bench.sh -s -f 85               # CoreMark with SECURE=1
```

Architecture tests and the comparison with Spike: [verif/README.md](verif/README.md).
