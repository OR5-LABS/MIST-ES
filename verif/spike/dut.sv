// MIST-ES with memories that answer in the same cycle. The outputs are registered: they describe the
// instruction that finished in the previous cycle, and the state before it.
module dut #(parameter bit SECURE = 0, STALL = 0) (
  input wire clk, rst, input wire [2:0] irq,      // external, software, timer
  output logic rv, output logic [31:0] rpc, rin, output logic rwe, output logic [4:0] rrd, output logic [31:0] rval,
  output logic rtrap, rirq, output logic [2:0] rmip, rimip, rhigh,   // it trapped; an interrupt was taken before it; lines: seen by it, at the interrupt, high all the time
  output logic wv, output logic [31:0] wa, wd, output logic [3:0] wb,
  output logic [1:0] c_prv, output logic [31:0] c_mstatus, c_mie, c_mtvec, c_mscratch, c_mepc, c_mcause, c_mtval,
  output logic [2:0] c_mseccfg, output logic [63:0] c_pmpcfg, output logic [31:0] c_pmpaddr [0:7]);
  wire [31:0] ia, da, dw; wire dre, dwe; wire [3:0] dbe; wire cv, cwe; wire [31:0] cpc, cin, cval; wire [4:0] crd;
  logic [31:0] mem [0:65535] /*verilator public_flat_rw*/;
  // STALL=1: every access waits a random number of cycles (none in half of the cases), with garbage until it is ready
  logic [31:0] lfsr; wire mreq, stall = STALL && mreq && lfsr[0];
  always_ff @(posedge clk) lfsr <= rst ? 32'h1 : {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
  wire [31:0] ir = stall ? 32'hDEAD_BEEF : mem[ia[17:2]], dr = dre && !stall ? mem[da[17:2]] : 32'hDEAD_BEEF;   // garbage unless requested
  wire trap = c.state == 4'd1 && c.ex_trap, ev = !rst && (cv || trap);        // a load that traps does not commit
  logic pend; logic [2:0] pmip, high;
  always_ff @(posedge clk) begin
    if (dwe && !rst && !stall) for (int i = 0; i < 4; i++) if (dbe[i]) mem[da[17:2]][8*i +: 8] <= dw[8*i +: 8];
    wv <= dwe && !rst && !stall; wa <= da; wd <= dw; wb <= dbe; rv <= ev; high <= ev ? '1 : high & irq;
    if (ev) begin
      rpc <= cpc; rin <= cin; rwe <= cwe; rrd <= crd; rval <= cval; rtrap <= trap; rmip <= irq; rimip <= pmip; rirq <= pend; rhigh <= high & irq; pend <= 1'b0;
      c_prv <= c.u_csr.priv; c_mie <= c.u_csr.mie; c_mtvec <= c.u_csr.mtvec; c_mscratch <= c.u_csr.mscratch; c_mepc <= c.u_csr.mepc; c_mcause <= c.u_csr.mcause; c_mtval <= c.u_csr.mtval;
      c_mstatus <= SECURE ? c.u_csr.mstatus : {c.u_csr.mstatus[31:13], 2'b11, c.u_csr.mstatus[10:0]};   // as software reads it
      c_mseccfg <= c.u_csr.mseccfg; c_pmpcfg <= c.u_csr.pmpcfg_r[63:0]; for (int i = 0; i < 8; i++) c_pmpaddr[i] <= c.u_csr.pmpaddr_r[32*i +: 32];
    end
    if (c.take_irq) begin pend <= 1'b1; pmip <= irq; end
    if (rst) begin pend <= 1'b0; rirq <= 1'b0; high <= '0; end
  end
  mist_es_core #(.SECURE(SECURE)) c (.clk, .rst, .imem_addr(ia), .imem_rdata(ir), .mem_stall(stall), .mem_req(mreq),
    .dmem_addr(da), .dmem_re(dre), .dmem_we(dwe), .dmem_be(dbe), .dmem_wdata(dw), .dmem_rdata(dr), .irq_timer(irq[0]), .irq_soft(irq[1]), .irq_ext(irq[2]),
    .retire_valid(cv), .retire_pc(cpc), .retire_instr(cin), .retire_rd_we(cwe), .retire_rd(crd), .retire_rd_val(cval),
    .dbg_haltreq(1'b0), .dbg_resumereq(1'b0), .dbg_halted(), .dbg_ar_valid(1'b0), .dbg_ar_write(1'b0), .dbg_ar_csr(1'b0),
    .dbg_ar_regno(12'd0), .dbg_ar_wdata(32'd0), .dbg_ar_rdata(), .dbg_ar_done());
endmodule
