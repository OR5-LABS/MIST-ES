# Verification and test report: MIST-ES

MIST-ES is a multi-cycle RV32IMC core with Zicsr, Zifencei and Zicntr. The default configuration has
Machine mode only; `SECURE` adds User mode, 8 PMP regions with Smepmp, and a register file with
error correction. All results below belong to RTL commit `98509d5`. Simulators: Verilator 5.036
and Icarus Verilog 12.

## 1. Summary

| Method | Default | `SECURE` |
| :--- | :--- | :--- |
| RISC-V architecture tests (`riscv-arch-test` `ff048d2`, Sail 0.17.1 reference) | **132 / 132** | **210 / 210** |
| Random programs compared with Spike | 2,000,000 instructions, 0 differences | 2,091,944 instructions, 0 differences |
| The same with random memory wait states | 500,000 instructions, 0 differences | 599,955 instructions, 0 differences |
| Upstream `riscv-tests` (`d11abcf`) | 66 / 68 | 67 / 68 |
| Formal proof of the PMP access rules | – | proved, 8 regions |
| CoreMark and Dhrystone on the Arty A7-100T | validated, 1.842 CoreMark/MHz and 0.752 DMIPS/MHz at 50 MHz | – |

## 2. Repository regression

`./tests/run_tests.sh` compares the exit code and the number of PASS and FAIL lines of every target
with `tests/expected.txt`. All 14 targets pass.

| Target of `build.sh` | What it checks |
| :--- | :--- |
| `sim`, `cosim` | Smoke program; its retired instructions against a Python RV32IM model |
| `rvfi` | Consistency of the retirement trace |
| `debug`, `debugs` | JTAG debugging in both configurations: halt, resume, register, CSR and memory access; a single step ends at the trap handler if the instruction traps, and takes no pending interrupt; `dcsr.prv` |
| `arch`, `archs` | The rules in the table below |
| `pmp`, `epmp`, `mml` | PMP, `mseccfg.MMWP` and `RLB`, Machine Mode Lockdown |
| `upriv` | User mode cannot access Machine CSRs or execute `MRET` |
| `ecc` | Every single-bit error in a stored word is corrected and every double-bit error is detected, for 8 data values |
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
| Default | 2,000,000 | – | 51,636 | 168,473 | 0 |
| Default, random wait states | 500,000 | – | 13,164 | 42,302 | 0 |
| `SECURE` | 2,091,944 | 62,054 | 88,818 | 170,956 | 0 |
| `SECURE`, random wait states | 599,955 | 17,661 | 22,796 | 49,652 | 0 |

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

## 6. Upstream riscv-tests

`rv32ui`, `rv32um`, `rv32uc` and `rv32mi`: 66 of 68 pass in the default configuration, 67 of 68 with `SECURE`.

| Test | Reason |
| :--- | :--- |
| `rv32mi/breakpoint` | Tests trigger registers, which this core does not have |
| `rv32mi/pmpaddr` | Tests PMP, which the default configuration does not have |

## 7. Benchmarks on the board

Digilent Arty A7-100T at 50 MHz, default configuration, code and data in on-chip block RAM, xPack GCC
14.2.0, `-march=rv32im_zicsr`. CoreMark uses the unmodified EEMBC sources. Dhrystone 2.1 is built
without inlining.

| Benchmark | Run | Cycles | Time from cycles | Time measured by the PC | Score |
| :--- | :--- | ---: | ---: | ---: | :--- |
| CoreMark 1.0 | 2,500 iterations, CRCs correct | 1,356,933,907 | 27.14 s | 27.15 s | **1.842 CoreMark/MHz** (92.1 CoreMark) |
| Dhrystone 2.1 | 500,000 runs | 378,000,039 | 7.56 s | 7.57 s | **0.752 DMIPS/MHz** (37.6 DMIPS) |

The time measured by the PC is the interval between the UART lines printed at the start and at the
end of the run.

**Memory timing.** The board design answers in the same cycle as the address, with block RAMs that
read on the falling clock edge. The core also works with slower memory, at a lower score.

**Compiler options.** CoreMark: `-O3 -funroll-all-loops -finline-limit=10000 --param max-inline-insns-auto=200 -mbranch-cost=1 -fno-code-hoisting -fno-if-conversion2`. Dhrystone: `-O3 -fno-inline -mbranch-cost=1 -fno-code-hoisting -fno-if-conversion2`.

Earlier versions of this report gave 1.18 CoreMark/MHz and 0.388 DMIPS/MHz, from runs of 10 iterations
and 1,000 runs. Built with older, less aggressive options, the programs score 1.42 CoreMark/MHz and 0.53
DMIPS/MHz on the present board design (simulation).

Logs: [fpga/arty_bench/results/](fpga/arty_bench/results/).

## 8. Instruction timing

Clock cycles with fetch, measured in simulation with a memory that answers in the same cycle:

| Instruction | Cycles |
| :--- | :---: |
| ALU, branch, jump, CSR access | 2 |
| Load | 3, misaligned over two words 4 |
| Store | 2, misaligned over two words 3 |
| Multiply | 4 |
| Divide, remainder | 36, by zero 4 |

A 32-bit instruction that starts in the middle of a word takes one more cycle to fetch.

## 9. FPGA implementation

AMD Vivado 2023.2, `xc7a100tcsg324-1`, benchmark SoC after place and route, timing met. Core only:

| | Default | `SECURE` |
| :--- | ---: | ---: |
| Clock | 50 MHz | 40 MHz |
| Worst setup, hold slack | +0.933, +0.083 ns | +0.096, +0.106 ns |
| LUTs | 2,430 | 4,062 |
| Registers | 646 | 992 |
| DSP blocks | 4 | 4 |
| Block RAM | 0 | 0 |

## 10. Reproducing the results

```bash
./tests/run_tests.sh                            # section 2, needs Icarus Verilog and a RISC-V GCC
tests/formal/pmp_access.sh <work dir>           # section 5, needs yosys with slang and Boolector
fpga/arty_bench/bench.sh -f 50                  # CoreMark on the board
fpga/arty_bench/bench.sh -b dhrystone -f 50    # Dhrystone on the board
```

Architecture tests and the comparison with Spike: [verif/README.md](verif/README.md).
