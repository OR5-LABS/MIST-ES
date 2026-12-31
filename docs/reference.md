# MIST-ES reference

## Memory ports

Two ports for memories that are read synchronously, such as FPGA block RAM. All signals are used on the rising clock edge.

| Signals | Use |
| :--- | :--- |
| `imem_en`, `imem_addr` → `imem_rdata` | Instruction read: address in one cycle, data in the next |
| `dmem_re`, `dmem_addr` → `dmem_rdata` | Data read, the same |
| `dmem_we`, `dmem_be`, `dmem_addr`, `dmem_wdata` | Data write, at the end of the cycle |
| `mem_stall` | 1 while the memory has not finished earlier accesses. The core waits, presents no new access, and takes read data in the first cycle with 0. Tie to 0 for a memory without wait states |

The address of the next instruction goes out in the last cycle of the one before, so a synchronous memory costs no extra cycle. An
instruction read and a data write can be presented in the same cycle.

## AXI4-Lite adapter

`mist_es_axil_master` in `rtl/mist_es_axil.sv` connects the default configuration to an AXI4-Lite bus.

| Property | Behaviour |
| :--- | :--- |
| Order | One transaction at a time; a store goes before the fetch presented with it |
| Write | Address and data are presented together; the slave accepts both in the same cycle |
| Responses | The core goes on with `RVALID` and `BVALID`; `RRESP` and `BRESP` are not evaluated |
| Interrupt inputs and debug port of the core | Tied off inside the adapter |

`mist_es_axil_soc` joins it with a memory slave for simulation.

## Memory maps

| Address | Simulation SoC (`rtl/mist_es_soc.sv`) | Demo SoC (`fpga/mist_es_fpga.sv`) | Benchmark SoC (`fpga/arty_bench/rtl/arty_soc.sv`) |
| :--- | :--- | :--- | :--- |
| `0x0000_0000` | 32 KB instruction memory | 128 KB program and data memory | 64 KB program memory |
| `0x0200_0000` | CLINT: `msip`, `mtimecmp`, `mtime` | CLINT | – |
| `0x1000_0000` | – | UART | UART |
| `0x2000_0000` | `tohost` | `tohost` | Result and LEDs; cycle counter at `0x2000_0008` |
| `0x2000_1000` | – | LEDs | – |
| `0x8000_0000` | 32 KB data memory | – | 32 KB data memory |
