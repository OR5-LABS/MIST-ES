// tb_mist_es_axil_wait.sv — the smoke program over the AXI4-Lite master and a memory that accepts the write
// address and the write data independently, each after a random wait, and answers after a random wait.
// Checks the AXI rules: valid and payload stay until ready; one address and one data transfer for each response.
// +SEED=<n> selects the waits, +ORDER=1 accepts the address first, 2 the data first, 0 in any order.
`timescale 1ns/1ps
module tb_mist_es_axil_wait;
  logic clk = 1'b0; always #5 clk = ~clk;
  logic rst;
  logic [31:0] awaddr, wdata, araddr, rdata; logic [3:0] wstrb;
  logic awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;

  mist_es_axil_master dut (.clk, .rst, .awaddr, .awvalid, .awready, .wdata, .wstrb, .wvalid, .wready,
    .bresp(2'b00), .bvalid, .bready, .araddr, .arvalid, .arready, .rdata, .rresp(2'b00), .rvalid, .rready);

  logic [31:0] imem [0:8191], dram [0:8191];
  logic have_aw, have_w, have_ar; logic [31:0] aw_q, w_q, ar_q; logic [3:0] s_q;
  integer seed, order, aw_n = 0, w_n = 0, b_n = 0, split = 0, errors = 0, cyc = 0, i;
  string hexf;
  logic p_aw, p_w, p_ar; logic [31:0] pa_aw, pd_w, pa_ar; logic [3:0] ps_w;

  function automatic logic coin(); coin = ($urandom(seed) % 3) == 0; endfunction
  wire aw_hs = awvalid && awready, w_hs = wvalid && wready;

  always_ff @(posedge clk) begin
    if (rst) begin
      {awready, wready, arready, bvalid, rvalid, have_aw, have_w, have_ar, p_aw, p_w, p_ar} <= '0;
    end else begin
      cyc <= cyc + 1;
      // payload and valid have to stay until ready
      if (p_aw && (!awvalid || awaddr !== pa_aw)) begin errors = errors + 1; $display("[AXI] FAIL awvalid or awaddr changed before awready"); end
      if (p_w  && (!wvalid || wdata !== pd_w || wstrb !== ps_w)) begin errors = errors + 1; $display("[AXI] FAIL wvalid or wdata changed before wready"); end
      if (p_ar && (!arvalid || araddr !== pa_ar)) begin errors = errors + 1; $display("[AXI] FAIL arvalid or araddr changed before arready"); end
      p_aw <= awvalid && !awready; pa_aw <= awaddr; p_w <= wvalid && !wready; pd_w <= wdata; ps_w <= wstrb;
      p_ar <= arvalid && !arready; pa_ar <= araddr;

      awready <= !aw_hs && !have_aw && !bvalid && (order != 2 || have_w || w_hs) && coin();
      wready  <= !w_hs && !have_w && !bvalid && (order != 1 || have_aw || aw_hs) && coin();
      arready <= !(arvalid && arready) && !have_ar && !rvalid && coin();
      if (aw_hs) begin have_aw <= 1'b1; aw_q <= awaddr; aw_n = aw_n + 1; end
      if (w_hs)  begin have_w <= 1'b1; w_q <= wdata; s_q <= wstrb; w_n = w_n + 1; end
      if (aw_hs != w_hs) split = split + 1;
      if (have_aw && have_w && !bvalid && coin()) begin
        bvalid <= 1'b1; have_aw <= 1'b0; have_w <= 1'b0;
        if (aw_q[31:28] == 4'h8) for (i = 0; i < 4; i = i + 1) if (s_q[i]) dram[aw_q[14:2]][8*i +: 8] <= w_q[8*i +: 8];
        if (aw_q == 32'h2000_0000) begin
          if (aw_n != w_n || aw_n != b_n + 1) begin errors = errors + 1; $display("[AXI] FAIL %0d addresses, %0d data, %0d responses", aw_n, w_n, b_n + 1); end
          if (split == 0) begin errors = errors + 1; $display("[AXI] FAIL address and data always came together"); end
          $display("[AXI] order %0d: %0d writes, %0d cycles, tohost %08x", order, aw_n, cyc, w_q);
          if (w_q == 32'd1 && errors == 0) $display("[TB] PASS (AXI4-Lite, waits)"); else $display("[TB] FAIL");
          $finish;
        end
      end
      if (bvalid && bready) begin bvalid <= 1'b0; b_n = b_n + 1; end
      if (arvalid && arready) begin have_ar <= 1'b1; ar_q <= araddr; end
      if (have_ar && !rvalid && coin()) begin
        rvalid <= 1'b1; have_ar <= 1'b0; rdata <= (ar_q[31:28] == 4'h8) ? dram[ar_q[14:2]] : imem[ar_q[14:2]];
      end
      if (rvalid && rready) rvalid <= 1'b0;
      if (cyc > 200000) begin $display("[TB] FAIL (timeout: %0d addresses, %0d data)", aw_n, w_n); $finish; end
    end
  end

  initial begin
    if (!$value$plusargs("IMEM=%s", hexf)) begin $display("no IMEM"); $finish; end
    if (!$value$plusargs("SEED=%d", seed)) seed = 1;
    if (!$value$plusargs("ORDER=%d", order)) order = 0;
    for (i = 0; i < 8192; i = i + 1) begin imem[i] = 32'h13; dram[i] = 32'd0; end
    $readmemh(hexf, imem);
    rst = 1'b1; repeat (4) @(posedge clk); rst <= 1'b0;
  end
endmodule
