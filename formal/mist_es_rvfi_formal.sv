// ============================================================================
// formal/mist_es_rvfi_formal.sv — Formal RVFI bounded model checking wrapper
// for MIST-ES (compatible with SymbiYosys / riscv-formal).
// ============================================================================
`include "mist_es_pkg.sv"

module mist_es_rvfi_formal
  import mist_es_pkg::*;
(
  input logic        clk,
  input logic        rst,
  input logic [31:0] imem_rdata,
  input logic [31:0] dmem_rdata,
  input logic        mem_stall
);
  logic [31:0] imem_addr, dmem_addr, dmem_wdata;
  logic        dmem_re, dmem_we, mem_req;
  logic [3:0]  dmem_be;
  logic        dbg_halted, dbg_ar_done;
  logic [31:0] dbg_ar_rdata;
  logic        retire_valid, retire_rd_we;
  logic [31:0] retire_pc, retire_instr, retire_rd_val;
  logic [4:0]  retire_rd;

  logic        rvfi_valid, rvfi_trap, rvfi_halt, rvfi_intr;
  logic [63:0] rvfi_order;
  logic [31:0] rvfi_insn, rvfi_rs1_rdata, rvfi_rs2_rdata, rvfi_rd_wdata;
  logic [31:0] rvfi_pc_rdata, rvfi_pc_wdata, rvfi_mem_addr, rvfi_mem_rdata, rvfi_mem_wdata;
  logic [1:0]  rvfi_mode, rvfi_ixl;
  logic [4:0]  rvfi_rs1_addr, rvfi_rs2_addr, rvfi_rd_addr;
  logic [3:0]  rvfi_mem_rmask, rvfi_mem_wmask;

  mist_es_core dut (
    .clk(clk), .rst(rst),
    .imem_addr(imem_addr), .imem_rdata(imem_rdata),
    .dmem_addr(dmem_addr), .dmem_re(dmem_re), .dmem_we(dmem_we),
    .dmem_be(dmem_be), .dmem_wdata(dmem_wdata), .dmem_rdata(dmem_rdata),
    .irq_timer(1'b0), .irq_soft(1'b0), .irq_ext(1'b0),
    .mem_stall(mem_stall), .mem_req(mem_req),
    .retire_valid(retire_valid), .retire_pc(retire_pc), .retire_instr(retire_instr),
    .retire_rd_we(retire_rd_we), .retire_rd(retire_rd), .retire_rd_val(retire_rd_val),
    .dbg_haltreq(1'b0), .dbg_resumereq(1'b0), .dbg_halted(dbg_halted),
    .dbg_ar_valid(1'b0), .dbg_ar_write(1'b0), .dbg_ar_csr(1'b0),
    .dbg_ar_regno(12'd0), .dbg_ar_wdata(32'd0),
    .dbg_ar_rdata(dbg_ar_rdata), .dbg_ar_done(dbg_ar_done),
    .rvfi_valid(rvfi_valid), .rvfi_order(rvfi_order), .rvfi_insn(rvfi_insn),
    .rvfi_trap(rvfi_trap), .rvfi_halt(rvfi_halt), .rvfi_intr(rvfi_intr),
    .rvfi_mode(rvfi_mode), .rvfi_ixl(rvfi_ixl),
    .rvfi_rs1_addr(rvfi_rs1_addr), .rvfi_rs2_addr(rvfi_rs2_addr),
    .rvfi_rs1_rdata(rvfi_rs1_rdata), .rvfi_rs2_rdata(rvfi_rs2_rdata),
    .rvfi_rd_addr(rvfi_rd_addr), .rvfi_rd_wdata(rvfi_rd_wdata),
    .rvfi_pc_rdata(rvfi_pc_rdata), .rvfi_pc_wdata(rvfi_pc_wdata),
    .rvfi_mem_addr(rvfi_mem_addr), .rvfi_mem_rmask(rvfi_mem_rmask),
    .rvfi_mem_wmask(rvfi_mem_wmask), .rvfi_mem_rdata(rvfi_mem_rdata),
    .rvfi_mem_wdata(rvfi_mem_wdata)
  );

`ifdef FORMAL
  logic        f_past_valid = 1'b0;
  logic [63:0] f_expect_order = 64'd0;
  logic        f_have_prev = 1'b0;
  logic [31:0] f_prev_pc_wdata = 32'd0;

  always @(posedge clk) begin
    f_past_valid <= 1'b1;
    if (!f_past_valid) assume (rst);
    if (rst) begin
      f_expect_order <= 64'd0;
      f_have_prev    <= 1'b0;
    end else if (rvfi_valid) begin
      assert (rvfi_order == f_expect_order);
      if (rvfi_rd_addr == 5'd0) assert (rvfi_rd_wdata == 32'd0);
      if (f_have_prev) assert (rvfi_pc_rdata == f_prev_pc_wdata);
      f_expect_order  <= rvfi_order + 64'd1;
      f_prev_pc_wdata <= rvfi_pc_wdata;
      f_have_prev     <= 1'b1;
    end
  end
`endif
endmodule
