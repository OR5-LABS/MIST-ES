// PMP access faults with SECURE=1, inserted into mist_es_core by pmp_access.sh. The rules are
// written again from the privileged and Smepmp specifications, without using mist_es_pmp.sv,
// and compared with what the core does, for any program, any rules, any mseccfg, any
// interrupts, any memory wait states and any debugger actions:
//   A  an access fault is reported only if the rules deny the access, with the right cause
//   B  a denied load or store always traps; a denied fetch always traps with cause 1
//   C  no data-bus access is made for a denied fetch, load or store, in any beat
//   D  an instruction that traps writes no register and no memory; then the trap CSRs are written
//   E  a denied fetch writes no CSR, does not execute MRET and does not start the divider
// "Denied" means: any word of the access is denied.
  function automatic logic fv_allowed(input logic [29:0] a, input logic m_mode, input logic r, w, x);
    logic hit, found, run, mr, mw, mx, ur, uw, ux; logic [7:0] c; logic [31:0] top, bot, care;
    found = 1'b0; fv_allowed = m_mode && !u_csr.mseccfg[1] && !(u_csr.mseccfg[0] && x);   // no rule matches
    for (int i = 0; i < NPMP; i++) begin
      c = pmpcfg_w[8*i +: 8]; top = pmpaddr_w[32*i +: 32]; bot = (i == 0) ? 32'd0 : pmpaddr_w[32*((i == 0) ? 0 : i-1) +: 32];
      run = 1'b1; for (int k = 0; k < 32; k++) begin care[k] = !run; if (!top[k]) run = 1'b0; end
      case (c[4:3])
        2'b00: hit = 1'b0;
        2'b01: hit = ({2'b00, a} >= bot) && ({2'b00, a} < top);
        2'b10: hit = ({2'b00, a} == top);
        default: hit = ((({2'b00, a} ^ top) & care) == 32'd0);
      endcase
      if (hit && !found) begin
        found = 1'b1;
        if (!u_csr.mseccfg[0]) fv_allowed = (m_mode && !c[7]) || ((!r || c[0]) && (!w || c[1]) && (!x || c[2]));
        else begin          // machine mode lockdown
          if (!c[0] && c[1]) begin          // W without R: shared regions
            mr = !c[7] || c[2]; mw = !c[7]; mx = c[7]; ur = !c[7]; uw = !c[7] && c[2]; ux = c[7];
          end else if (c[7] && c[2:0] == 3'b111) begin    // locked RWX: read-only for both
            mr = 1'b1; mw = 1'b0; mx = 1'b0; ur = 1'b1; uw = 1'b0; ux = 1'b0;
          end else begin                    // L: M-mode only, not L: U-mode only
            {mr, mw, mx} = c[7] ? {c[0], c[1], c[2]} : 3'b000; {ur, uw, ux} = c[7] ? 3'b000 : {c[0], c[1], c[2]};
          end
          fv_allowed = m_mode ? ((!r || mr) && (!w || mw) && (!x || mx)) : ((!r || ur) && (!w || uw) && (!x || ux));
        end
      end
    end
  endfunction
  wire         fv_im   = (cur_priv == 2'b11);
  wire         fv_dm   = u_csr.mstatus[17] ? (u_csr.mstatus[12:11] == 2'b11) : fv_im;     // MPRV
  wire         fv_x    = (state == S_EXEC);
  // address of the load or store: the sum of S_EXEC, kept here independently of ea_q
  logic [31:0] fv_eaq;
  always_ff @(posedge clk) if (state == S_EXEC) fv_eaq <= ea_sum;
  wire [31:0]  fv_ea   = (state == S_EXEC) ? ea_sum : fv_eaq;
  wire         fv_m    = (state == S_MEM) || (state == S_MEMB);
  wire         fv_two  = fv_ea[31:2] != fv_lae[31:2];
  wire [31:0]  fv_lae  = fv_ea + (d_mem_width == 2'd2 ? 32'd3 : d_mem_width == 2'd1 ? 32'd1 : 32'd0);
  wire         fv_f1   = fv_allowed(pc[31:2], fv_im, 0, 0, 1);
  wire         fv_fden = !fv_f1 || (instr_len == 3'd4 && pc[1] && !fv_allowed(pc[31:2] + 30'd1, fv_im, 0, 0, 1));
  wire         fv_d1   = fv_allowed(fv_ea[31:2], fv_dm, d_mem_re, d_mem_we, 0);
  wire         fv_dden = (d_mem_re || d_mem_we) && !(fv_d1 && fv_allowed(fv_lae[31:2], fv_dm, d_mem_re, d_mem_we, 0));
  logic        fv_past = 1'b0, fv_xt;
  always_ff @(posedge clk) begin fv_past <= 1'b1; fv_xt <= !rst && trap; end
  always_comb begin
    if (!fv_past) assume (rst);
    assert (!u_csr.mepc[0] && u_csr.mtvec[1:0] == 2'b00);      // also during a reset, which does not clear them
    if (fv_past && !rst) begin
      // supporting facts for the induction
      assert (state <= S_TRAP3);
      assert (dbg_mode == (state == S_HALTED));
      assert (cur_priv == 2'b11 || cur_priv == 2'b00);
      assert (u_csr.mstatus[12:11] == 2'b11 || u_csr.mstatus[12:11] == 2'b00);
      assert (instr_len == 3'd4 || instr_len == 3'd2);
      assert (!pc[0] && !dpc[0]);
      if (state == S_FETCH2) assert (pc[1] && fv_f1 && ea_q == {pc[31:2] + 30'd1, 2'b00});
      if (state == S_FIX) assert (!fv_fden && !if_fault);
      if (fv_m || state == S_ACC || state == S_LOAD || state == S_LOAD2 || state == S_STORE2) begin
        assert (d_mem_re != d_mem_we && !fv_fden && mis == fv_two && ea_q[1:0] == fv_ea[1:0]);
        assert (ea_q[31:2] == ((state == S_MEMB) ? fv_ea[31:2] + 30'd1 : fv_ea[31:2]));
      end
      if (state == S_MEMB) assert (mis && fv_d1);
      if (state == S_ACC)  assert (mis && !fv_dden);
      if (state == S_LOAD  || state == S_LOAD2)  assert (d_mem_re && !d_mem_we && !fv_fden && !fv_dden);
      if (state == S_STORE2) assert (d_mem_we && !d_mem_re && !fv_fden && !fv_dden);
      if (state == S_LOAD2 || state == S_STORE2) assert (mis);
      if (state == S_MD) assert (d_is_md && !d_mem_re && !d_mem_we && !fv_fden);
`ifndef FV_OLD
      if (fv_x) assert (if_fault == fv_fden);
      else assert (!if_fault);
`endif
      // the properties
      if (fv_x && ex_trap && ex_cause == 4'd1) A_fetch: assert (fv_fden);
      if (fv_x && ex_trap)                     A_exec:  assert (ex_cause != 4'd5 && ex_cause != 4'd7);
      if (data_fault && ex_cause == 4'd5)      A_load:  assert (fv_dden && d_mem_re);
      if (data_fault && ex_cause == 4'd7)      A_store: assert (fv_dden && d_mem_we);
      if (data_fault)                          A_cause: assert (ex_cause == (d_mem_re ? 4'd5 : 4'd7));
      if (fv_x && fv_fden)                     B_fetch: assert (ex_trap && ex_cause == 4'd1);
      if (state == S_MEM && !fv_d1)            B_data1: assert (trap);
      if (state == S_MEMB && fv_dden)          B_data2: assert (trap);
      if (fv_m && commit)                      B_done:  assert (trap || !fv_dden);
      if (dmem_re || dmem_we)                  C_bus:   assert (!fv_fden && !fv_dden && (dmem_re ? d_mem_re : d_mem_we) && fv_allowed(dmem_addr[31:2], fv_dm, dmem_re, dmem_we, 0));
      if (trap)                                D_reg:   assert (!rf_we && !dmem_we);
      if (fv_xt)                               D_next:  assert (state == S_TRAP1);
      if (fv_x && fv_fden)                     E_csr:   assert (!csr_we_eff && !u_csr.mret && !u_md.start);
      if (u_md.busy)                           E_div:   assert (state == S_MD);
    end
  end
`ifdef FV_COVER
  always_comb if (fv_past && !rst) begin
    V_fetch:   cover (fv_x && ex_trap && ex_cause == 4'd1);
    V_store:   cover (data_fault && ex_cause == 4'd7);
    V_span_f:  cover (fv_x && ex_trap && ex_cause == 4'd1 && fv_f1);
    V_span_d:  cover (data_fault && ex_cause == 4'd5 && fv_d1);
    V_user:    cover (dmem_re && !fv_im);
    V_span_ok: cover (state == S_LOAD2 && !fv_im);
    V_mml:     cover (fv_x && !ex_trap && u_csr.mseccfg[0]);
  end
`endif
