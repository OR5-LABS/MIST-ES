// MIST-ES with synchronous memories. The outputs are registered: they describe the
// instruction that finished in the previous cycle, and the state before it.
module dut #(parameter bit SECURE = 0, STALL = 0, FLIP = 0) (
  input wire clk, rst, input wire [2:0] irq,      // external, software, timer
  output logic rv, output logic [31:0] rpc, rin, output logic rwe, output logic [4:0] rrd, output logic [31:0] rval,
  output logic rtrap, rirq, output logic [2:0] rmip, rimip, rhigh,   // it trapped; an interrupt was taken before it; lines: seen by it, at the interrupt, high all the time
  output logic wv, output logic [31:0] wa, wd, output logic [3:0] wb,
  output logic [1:0] c_prv, output logic [31:0] c_mstatus, c_mie, c_mtvec, c_mscratch, c_mepc, c_mcause, c_mtval,
  output logic [31:0] c_flips, c_fixes,              // FLIP: register bits changed; instructions repeated after a correction
  output logic [2:0] c_mseccfg, output logic [63:0] c_pmpcfg, output logic [31:0] c_pmpaddr [0:7]);
  wire [31:0] ia, da, dw; wire ien, dre, dwe; wire [3:0] dbe; wire cv, cwe; wire [31:0] cpc, cin, cval; wire [4:0] crd;
  logic [31:0] mem [0:65535] /*verilator public_flat_rw*/;
  // STALL=1: every access waits a random number of cycles (none in half of the cases). Read data is there for one
  // cycle, in all others there is garbage. An access while the memory is busy is a protocol error and is not done.
  logic [31:0] lfsr, ir, dr, iq, dq; logic busy, ip, dp; wire stall = busy;
  always_ff @(posedge clk) lfsr <= rst ? 32'h1 : {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
  wire wait_more = STALL && lfsr[0];
  always_ff @(posedge clk) begin
    ir <= 32'hDEAD_BEEF; dr <= 32'hDEAD_BEEF;
    if (rst) begin busy <= 1'b0; ip <= 1'b0; dp <= 1'b0; end
    else if (busy) begin
      if (ien || dre || dwe) begin $display("ACCESS WHILE THE MEMORY IS BUSY"); $stop; end
      if (!wait_more) begin busy <= 1'b0; if (ip) ir <= iq; if (dp) dr <= dq; end
    end else if (ien || dre || dwe) begin
      ip <= ien; dp <= dre; iq <= mem[ia[17:2]]; dq <= mem[da[17:2]];
      if (wait_more) busy <= 1'b1;
      else begin if (ien) ir <= mem[ia[17:2]]; if (dre) dr <= mem[da[17:2]]; end
    end
  end
  wire trap = c.trap, ev = !rst && cv;
  logic pend; logic [2:0] pmip, high;
  always_ff @(posedge clk) begin
    if (dwe && !rst) for (int i = 0; i < 4; i++) if (dbe[i]) mem[da[17:2]][8*i +: 8] <= dw[8*i +: 8];
    wv <= dwe && !rst; wa <= da; wd <= dw; wb <= dbe; rv <= ev; high <= ev ? '1 : high & irq;
    if (ev) begin
      rpc <= cpc; rin <= cin; rwe <= cwe; rrd <= crd; rval <= cval; rtrap <= trap; rmip <= irq; rimip <= pmip; rirq <= pend; rhigh <= high & irq; pend <= 1'b0;
      c_prv <= c.u_csr.priv; c_mie <= c.u_csr.mie; c_mtvec <= c.u_csr.mtvec; c_mscratch <= c.u_csr.mscratch; c_mepc <= c.u_csr.mepc; c_mcause <= c.u_csr.mcause; c_mtval <= c.u_csr.mtval;
      c_mstatus <= SECURE ? c.u_csr.mstatus : {c.u_csr.mstatus[31:13], 2'b11, c.u_csr.mstatus[10:0]};   // as software reads it
      c_mseccfg <= c.u_csr.mseccfg; c_pmpcfg <= c.u_csr.pmpcfg_r[63:0]; for (int i = 0; i < 8; i++) c_pmpaddr[i] <= c.u_csr.pmpaddr_r[32*i +: 32];
    end
    if (c.take_irq) begin pend <= 1'b1; pmip <= irq; end
    if (rst) begin pend <= 1'b0; rirq <= 1'b0; high <= '0; end
  end
  mist_es_core #(.SECURE(SECURE)) c (.clk, .rst, .imem_addr(ia), .imem_en(ien), .imem_rdata(ir), .mem_stall(stall),
    .dmem_addr(da), .dmem_re(dre), .dmem_we(dwe), .dmem_be(dbe), .dmem_wdata(dw), .dmem_rdata(dr), .irq_timer(irq[0]), .irq_soft(irq[1]), .irq_ext(irq[2]),
    .retire_valid(cv), .retire_pc(cpc), .retire_instr(cin), .retire_rd_we(cwe), .retire_rd(crd), .retire_rd_val(cval),
    .dbg_haltreq(1'b0), .dbg_resumereq(1'b0), .dbg_halted(), .dbg_ar_valid(1'b0), .dbg_ar_write(1'b0), .dbg_ar_csr(1'b0),
    .dbg_ar_regno(12'd0), .dbg_ar_wdata(32'd0), .dbg_ar_rdata(), .dbg_ar_done());
  // FLIP=1 (with SECURE): wrong bits in the register file. Every 13th cycle on average, one word of the storage gets one wrong
  // bit, or is restored if it has one. The ECC must hide this: each code word has at most one wrong bit at any time.
  generate if (SECURE && FLIP) begin : g_flip
    logic [38:0] good [0:31]; logic [31:0] l2; wire [4:0] k = l2[4:0]; logic [31:0] flips = 0, fixes = 0; assign c_flips = flips; assign c_fixes = fixes;
    initial for (int i = 0; i < 32; i++) good[i] = '0;
    always_ff @(posedge clk) begin
      l2 <= rst ? 32'hACE1_2468 : {l2[30:0], l2[31] ^ l2[21] ^ l2[1] ^ l2[0]} ^ {27'd0, l2[12:8]};
      if (!rst && l2[15:13] == 0 && l2[21:16] < 39) begin
        c.g_rf_ecc.u_rf.regs[k] <= (c.g_rf_ecc.u_rf.regs[k] != good[k]) ? good[k] : good[k] ^ (39'd1 << l2[21:16]);
        flips <= flips + 1;
      end
      if (!rst && c.state == 4'd12) fixes <= fixes + 1;
    end
    always_ff @(negedge clk) if (c.rf_we_eff && c.rf_wa != 0) good[c.rf_wa] <= {c.g_rf_ecc.u_rf.enc(c.rf_wd), c.rf_wd};
  end else begin : g_noflip
    assign c_flips = 0; assign c_fixes = 0;
  end endgenerate
endmodule
