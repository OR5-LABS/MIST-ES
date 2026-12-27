# MIST-ES benchmarks on the Digilent Arty A7-100T

A minimal SoC around the core in this repository: 64 KB program and 32 KB data memory in block RAM,
a cycle counter and a UART. The block RAMs connect directly to the synchronous memory ports of the core.

```bash
./bench.sh -f 120                # CoreMark: firmware, bitstream, program, capture the board's report
./bench.sh -b dhrystone -f 120   # Dhrystone 2.1
./bench.sh -s -f 85              # the same with SECURE=1

sw/build.sh coremark -n 10 -o build/cm.mem && ./sim.sh build/cm.mem    # same SoC in Verilator, no board
```

The report is timed twice: by the cycle counter of the SoC, and by the PC, which records when each UART
line arrives (`results/*.times.txt`).

`bench.sh` needs Vivado and `riscv-none-elf-gcc` on `PATH` and the board on USB. It stops if timing is not met.
Clocks: 10 to 120 MHz in steps of 5. CoreMark runs for more than 10 seconds, as its rules require.

The CoreMark sources (`core_*.c`, `coremark.h`) are the unmodified EEMBC files; the build checks their MD5 sums.
Only `sw/coremark/port/` is ours. CoreMark is (c) EEMBC; see [LICENSE.md](sw/coremark/LICENSE.md).
