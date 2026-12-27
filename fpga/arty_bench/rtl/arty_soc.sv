// arty_soc.sv - benchmark SoC for MIST-ES on the Digilent Arty A7-100T.
// The core expects read data in the same cycle as the address. The block RAMs therefore
// read on the falling edge: the address has the first half of the cycle to settle, the data
// arrives in the second half. Writes happen on the rising edge, when the cycle ends.
// A load computes its address in the cycle before it reads (S_EXEC, then S_LOAD),
// from registers that do not change in between. The data read ports are enabled in the read
// cycle only, so that address has one and a half cycles; arty_a7_100t.xdc says so to Vivado.
//   0x0000_0000 IMEM 64 KB (code, rodata, .data image; data port read-only)
//   0x8000_0000 DRAM 32 KB
//   0x1000_0000 W: UART TX byte        0x1000_0004 R: bit0 = TX busy
//   0x2000_0000 W: done/result (LEDs)  0x2000_0008 R: free-running cycle counter
module arty_soc #(
  parameter int    CLK_HZ     = 100_000_000,
  parameter int    BAUD       = 115_200,
  parameter int    IMEM_WORDS = 16384,
  parameter int    DRAM_WORDS = 8192,
  parameter bit    SECURE     = 1'b0,
  parameter        MEMFILE    = "firmware.mem"
)(
  input  wire         clk,
  input  wire         rst,
  output wire         serial_tx,
  output logic [31:0] result,
  output logic        done
);
  localparam int IAW = $clog2(IMEM_WORDS), DAW = $clog2(DRAM_WORDS);

  wire [31:0] imem_addr, dmem_wdata;
  (* keep = "true" *) wire [31:0] dmem_addr;
  wire        dmem_re, dmem_we;
  wire [3:0]  dmem_be;
  logic [31:0] imem_rdata, dmem_rdata;

  mist_es_core #(.SECURE(SECURE)) u_core (
    .clk, .rst, .imem_addr, .imem_rdata, .dmem_addr, .dmem_re, .dmem_we, .dmem_be,
    .dmem_wdata, .dmem_rdata,
    .irq_timer(1'b0), .irq_soft(1'b0), .irq_ext(1'b0), .mem_stall(1'b0), .mem_req(),
    .dbg_haltreq(1'b0), .dbg_resumereq(1'b0), .dbg_halted(), .dbg_ar_valid(1'b0), .dbg_ar_write(1'b0), .dbg_ar_csr(1'b0),
    .dbg_ar_regno(12'd0), .dbg_ar_wdata(32'd0), .dbg_ar_rdata(), .dbg_ar_done(),
    .retire_valid(), .retire_pc(), .retire_instr(), .retire_rd_we(), .retire_rd(), .retire_rd_val());

  // ---- memories ----------------------------------------------------------
  logic [31:0] imem_q, dram_q;
  (* ram_style = "block" *) logic [31:0] imem [0:IMEM_WORDS-1];
  initial $readmemh(MEMFILE, imem);
  always_ff @(negedge clk) imem_rdata <= imem[imem_addr[IAW+1:2]];
  always_ff @(negedge clk) if (dmem_re) imem_q <= imem[dmem_addr[IAW+1:2]];
  (* ram_style = "block" *) logic [31:0] dram [0:DRAM_WORDS-1];
  wire [DAW-1:0] didx = dmem_addr[DAW+1:2];
  always_ff @(negedge clk) if (dmem_re) dram_q <= dram[didx];
  always_ff @(posedge clk)
    for (int i = 0; i < 4; i++)
      if (dmem_we && !rst && dmem_addr[31] && dmem_be[i]) dram[didx][8*i +: 8] <= dmem_wdata[8*i +: 8];

  // ---- peripherals --------------------------------------------------------
  logic [31:0] cycles;
  always_ff @(posedge clk) cycles <= rst ? 32'd0 : cycles + 32'd1;
  wire tx_write   = dmem_we && dmem_addr[31:28] == 4'h1 && !dmem_addr[2];
  wire done_write = dmem_we && dmem_addr[31:28] == 4'h2 && !dmem_addr[3];

  localparam int DIV = CLK_HZ / BAUD;
  logic [9:0] tx_shift;
  logic [3:0] tx_bits;
  logic [15:0] tx_cnt;
  wire tx_busy     = (tx_bits != 0);
  assign serial_tx = tx_busy ? tx_shift[0] : 1'b1;
  always_ff @(posedge clk) begin
    if (rst) begin
      tx_bits <= 0; tx_cnt <= 0; tx_shift <= '1;
    end else if (tx_write && !tx_busy) begin
      tx_shift <= {1'b1, dmem_wdata[7:0], 1'b0}; tx_bits <= 4'd10; tx_cnt <= 16'(DIV-1);
    end else if (tx_busy) begin
      if (tx_cnt == 0) begin
        tx_shift <= {1'b1, tx_shift[9:1]}; tx_bits <= tx_bits - 4'd1; tx_cnt <= 16'(DIV-1);
      end else tx_cnt <= tx_cnt - 16'd1;
    end
  end
  always_ff @(posedge clk) begin
    if (rst) begin done <= 1'b0; result <= '0; end
    else if (done_write) begin done <= 1'b1; result <= dmem_wdata; end
  end

  assign dmem_rdata = dmem_addr[31] ? dram_q :
                      dmem_addr[28] ? {31'd0, tx_busy} :
                      dmem_addr[29] ? cycles : imem_q;

`ifdef VERILATOR
  // the timing exception holds only if nothing behind a read address changed in the last cycle
  logic [31:0] instr_q, pc_q; logic wrote_q;
  always @(posedge clk) begin
    instr_q <= u_core.instr; pc_q <= u_core.pc; wrote_q <= u_core.retire_rd_we;
    if (!rst && dmem_re && (instr_q != u_core.instr || pc_q != u_core.pc || wrote_q)) begin
      $display("TIMING ASSUMPTION VIOLATED at pc=%h", u_core.pc); $stop;
    end
  end
  always @(posedge clk) if (!rst && tx_write && !tx_busy) $write("%c", dmem_wdata[7:0]);
`endif
endmodule
