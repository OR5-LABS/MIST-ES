// ============================================================================
// mist_es_csr.sv — Machine-mode CSR file with trap/MRET support.
//
// Single read port (combinational) + single write port (CSR instructions),
// plus a trap interface used by the EX stage. Implements the minimal M-mode
// register set needed to take ECALL/EBREAK/illegal traps and return via MRET.
// ============================================================================
`include "mist_es_pkg.sv"

module mist_es_csr
  import mist_es_pkg::*;
#(
  // misa value advertised by this core. Default RV32IM; each core overrides to
  // reflect its true extensions (C, F, X-vector, ...). base=01 (32-bit) in
  // bits[31:30]; extension bit = (letter - 'A'): I=8, M=12, C=2, F=5, X=23.
  parameter logic [XLEN-1:0] MISA_VAL =
      (32'b01 << 30) | (1 << 8) /*I*/ | (1 << 12) /*M*/,
  // Security options (default OFF -> M-mode-only cores are byte-identical):
  parameter bit U_MODE      = 1'b0,   // add User privilege mode + misa[U]
  parameter int PMP_REGIONS = 0,      // number of PMP regions (0 = no PMP)
  // Writable mie bits: MEIE (11), MTIE (7), MSIE (3). A core without an interrupt input
  // must clear its bit here: the enable of an unimplemented interrupt is read-only zero.
  parameter logic [31:0] MIE_MASK = 32'h0000_0888,
  // mstatus.TW exists; only for a core with U_MODE that uses tw_o
  parameter bit TW_BIT      = 1'b0
)(
  input  logic              clk,
  input  logic              rst,

  // CSR instruction read/write (EX stage)
  input  logic [11:0]       csr_addr,   // read and write address
  output logic [XLEN-1:0]   csr_rdata,
  input  logic              csr_we,
  input  logic [XLEN-1:0]   csr_wdata,

  // ---- privilege + PMP (only meaningful when U_MODE / PMP_REGIONS set) ------
  output logic [1:0]        priv_o,      // current privilege (11=M, 00=U)
  output logic              fetch_m_o,   // instruction-fetch priv is M
  output logic              data_m_o,    // data-access priv is M (honours MPRV)
  output logic              mmwp_o,      // mseccfg.MMWP (Smepmp M-mode whitelist)
  output logic              mml_o,       // mseccfg.MML  (Smepmp machine mode lockdown)
  output logic [127:0]      pmpcfg_o,    // 16 pmpNcfg bytes
  output logic [511:0]      pmpaddr_o,   // 16 pmpaddrN words

  // Trap interface (EX stage)
  input  logic              trap_set,
  // mepc, mcause, mtval, mtvec and mscratch share one small memory. After trap_set the core
  // writes the first three, one in each cycle (tw_we), and reads mtvec or mepc (redirect).
  input  logic              tw_we,
  input  logic [1:0]        tw_sel,           // 1 mepc, 2 mcause, 3 mtval
  input  logic [XLEN-1:0]   tw_data,
  input  logic              rd_mtvec,         // csr_rdata = mtvec
  input  logic              rd_mepc,          // csr_rdata = mepc
  input  logic              mret,
  input  logic              retire,     // an instruction completed this cycle; a trapping one does not count

  // Interrupt pending lines (tie 0 if unused). Standard M-mode interrupts.
  input  logic              irq_timer,  // MTIP
  input  logic              irq_soft,   // MSIP
  input  logic              irq_ext,    // MEIP

  output logic              tw_o,       // mstatus.TW: WFI below M-mode is illegal
  output logic [XLEN-1:0]   mtvec_o,
  output logic [XLEN-1:0]   mepc_o,
  output logic              irq_req,    // an enabled interrupt is pending+taken
  output logic [3:0]        irq_cause   // its cause code (11 ext / 7 timer / 3 soft)
);
  // Architectural registers
  logic [XLEN-1:0] mstatus;
  // index = the low three address bits: 340 mscratch, 341 mepc, 342 mcause, 343 mtval, 305 mtvec
  logic [XLEN-1:0] xr [0:7];
  initial for (int i = 0; i < 8; i++) xr[i] = '0;
  wire [XLEN-1:0] mscratch = xr[0], mepc = xr[1], mcause = xr[2], mtval = xr[3], mtvec = xr[5];
  wire       is_xr = (csr_addr == CSR_MSCRATCH) || (csr_addr == CSR_MEPC) || (csr_addr == CSR_MCAUSE) ||
                     (csr_addr == CSR_MTVAL) || (csr_addr == CSR_MTVEC);
  wire [2:0] xr_ra = rd_mtvec ? 3'd5 : rd_mepc ? 3'd1 : csr_addr[2:0];
  wire [2:0] xr_wa = rst ? 3'd2 : tw_we ? {1'b0, tw_sel} : csr_addr[2:0];       // mcause = 0 after a reset
  wire [XLEN-1:0] xr_q = xr[xr_ra], xr_d = rst ? '0 : tw_we ? tw_data : csr_wdata;
  always_ff @(posedge clk)
    if (rst || tw_we || (csr_we && is_xr))      // mepc[0] = 0 (IALIGN = 16), mtvec[1:0] = 0 (direct mode only)
      xr[xr_wa] <= {xr_d[XLEN-1:2], xr_d[1] && (xr_wa != 3'd5), xr_d[0] && (xr_wa != 3'd5) && (xr_wa != 3'd1)};
  logic [XLEN-1:0] mie;
  logic [63:0]     mcycle;
  logic [63:0]     minstret;
  logic            retire_q;

  // ---- privilege + PMP state (active only when U_MODE / PMP_REGIONS set) ----
  logic [1:0]      priv;            // current privilege: 11=M, 00=U
  logic [127:0]    pmpcfg_r;        // 16 pmpNcfg bytes
  logic [511:0]    pmpaddr_r;       // 16 pmpaddrN words
  logic [2:0]      mseccfg;         // ePMP: {RLB[2], MMWP[1], MML[0]}
  integer          jb;              // pmpcfg byte loop index
  wire             rlb = mseccfg[2];

  // mstatus bit positions we model
  localparam int MIE_BIT  = 3;
  localparam int MPIE_BIT = 7;
  // MPP = bits [12:11]; MPRV = bit 17

  assign mtvec_o = mtvec;
  assign mepc_o  = mepc;
  assign tw_o    = mstatus[21];

  // misa advertises U when User mode is configured (letter 'U' -> bit 20)
  wire [31:0] misa_eff = MISA_VAL | (U_MODE ? (32'd1 << 20) : 32'd0);

  assign priv_o    = priv;
  assign fetch_m_o = (priv == 2'b11);
  assign data_m_o  = (U_MODE && mstatus[17]) ? (mstatus[12:11]==2'b11) : (priv==2'b11);
  assign mmwp_o    = mseccfg[1];
  assign mml_o     = mseccfg[0];
  // Smepmp: with MML=1 and RLB=0, a pmpcfg write may not create a new executable
  // M-mode-only rule or a locked shared-code rule; such a write is ignored.
  function automatic logic mml_blocked(input logic [7:0] c);
    mml_blocked = c[7] && ((c[2] && !c[1]) || (!c[0] && c[1]));
  endfunction
  // Smepmp: RLB cannot be set while RLB=0 and any rule is locked.
  logic any_locked;
  always_comb begin
    any_locked = 1'b0;
    for (int k = 0; k < PMP_REGIONS; k++) any_locked |= pmpcfg_r[k*8 + 7];
  end
  wire [7:0] cfg_above = (csr_addr[3:0] == 4'd15) ? 8'd0 : pmpcfg_r[(csr_addr[3:0] + 4'd1)*8 +: 8];
  wire       tor_above_locked = cfg_above[7] && (cfg_above[4:3] == 2'b01);
  assign pmpcfg_o  = pmpcfg_r;
  assign pmpaddr_o = pmpaddr_r;

  wire is_pmpaddr = (csr_addr[11:4] == 8'h3B);                 // 0x3B0..0x3BF
  wire is_pmpcfg  = (csr_addr[11:2] == 10'h0E8);               // 0x3A0..0x3A3

  // misa is supplied by the MISA_VAL parameter (per-core true ISA advertisement).

  // hoisted const part-selects
  wire [31:0] mcycle_lo   = mcycle[31:0];
  wire [31:0] mcycle_hi   = mcycle[63:32];
  wire [31:0] minstret_lo = minstret[31:0];
  wire [31:0] minstret_hi = minstret[63:32];

  // ---- interrupts ----------------------------------------------------------
  // mip is read-only here, driven by the pending lines (MEIP/MTIP/MSIP).
  wire [31:0] mip = (irq_ext   << 11) | (irq_timer << 7) | (irq_soft << 3);
  // Below M-mode, machine interrupts are always enabled, whatever mstatus.MIE says.
  wire        glob_ie = mstatus[MIE_BIT] | (U_MODE && (priv != 2'b11));
  // priority (privileged spec): external > software > timer
  assign irq_req   = glob_ie & ( (mip[11] & mie[11]) | (mip[7] & mie[7]) | (mip[3] & mie[3]) );
  assign irq_cause = (mip[11] & mie[11]) ? 4'd11 :
                     (mip[3]  & mie[3])  ? 4'd3  : 4'd7;

  // ---- read ----------------------------------------------------------------
  always_comb begin
    if (rd_mtvec || rd_mepc || is_xr)
      csr_rdata = xr_q;
    else if (PMP_REGIONS > 0 && is_pmpaddr)
      csr_rdata = pmpaddr_r[csr_addr[3:0]*32 +: 32];
    else if (PMP_REGIONS > 0 && is_pmpcfg)
      csr_rdata = pmpcfg_r[csr_addr[1:0]*32 +: 32];
    else if (PMP_REGIONS > 0 && csr_addr == 12'h747)   // mseccfg
      csr_rdata = {29'b0, mseccfg};
    else unique case (csr_addr)
      // Without U-mode MPP can only hold M.
      CSR_MSTATUS  : csr_rdata = U_MODE ? mstatus : {mstatus[31:13], 2'b11, mstatus[10:0]};
      CSR_MISA     : csr_rdata = misa_eff;
      CSR_MIE      : csr_rdata = mie;
      CSR_MIP      : csr_rdata = mip;
      CSR_MCYCLE,   12'hC00 : csr_rdata = mcycle_lo;     // C00..C82: read-only cycle/instret
      CSR_MCYCLEH,  12'hC80 : csr_rdata = mcycle_hi;
      CSR_MINSTRET, 12'hC02 : csr_rdata = minstret_lo;
      CSR_MINSTRETH,12'hC82 : csr_rdata = minstret_hi;
      CSR_MVENDORID: csr_rdata = '0;
      CSR_MARCHID  : csr_rdata = 32'h41535452;   // "ASTR"
      CSR_MHARTID  : csr_rdata = '0;
      default      : csr_rdata = '0;
    endcase
  end

  // Machine counters are writable; a write replaces the increment of its cycle, for both halves.
  // One operand mux in front of the adder.
  // The write itself happens one cycle later, before any instruction can read the counter.
  logic            cyc_we_l, cyc_we_h, ins_we_l, ins_we_h;
  logic [XLEN-1:0] cnt_wdata;
  wire             ins_we = csr_we && (csr_addr == CSR_MINSTRET || csr_addr == CSR_MINSTRETH);
  always_ff @(posedge clk) begin
    cnt_wdata <= csr_wdata;
    cyc_we_l  <= !rst && csr_we && (csr_addr == CSR_MCYCLE);
    cyc_we_h  <= !rst && csr_we && (csr_addr == CSR_MCYCLEH);
    ins_we_l  <= !rst && csr_we && (csr_addr == CSR_MINSTRET);
    ins_we_h  <= !rst && csr_we && (csr_addr == CSR_MINSTRETH);
  end

  // ---- write / trap / counters --------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      mstatus  <= '0;
      mie      <= '0;
      mcycle   <= '0;
      minstret <= '0;
      retire_q <= 1'b0;
      priv      <= 2'b11;                      // start in M-mode
      pmpcfg_r  <= '0;
      pmpaddr_r <= '0;
      mseccfg   <= 3'b0;
    end else begin
      mcycle <= {cyc_we_h ? cnt_wdata : mcycle[63:32], cyc_we_l ? cnt_wdata : mcycle[31:0]} + 64'(!(cyc_we_h | cyc_we_l));
      // The count of an instruction is added one cycle after it: no instruction reads a CSR
      // in the cycle after another one finished (it is fetched then).
      minstret <= {ins_we_h ? cnt_wdata : minstret[63:32], ins_we_l ? cnt_wdata : minstret[31:0]} + 64'(retire_q);
      retire_q <= retire && !ins_we;       // the instruction that writes minstret does not count

      if (trap_set) begin
        // Enter trap: save context+priv, disable interrupts, vector to mtvec.
        mstatus[MPIE_BIT] <= mstatus[MIE_BIT];
        mstatus[MIE_BIT]  <= 1'b0;
        mstatus[12:11]    <= U_MODE ? priv : 2'b11;   // MPP = interrupted priv
        if (U_MODE) priv  <= 2'b11;                    // traps run in M
      end else if (mret) begin
        mstatus[MIE_BIT]  <= mstatus[MPIE_BIT];
        mstatus[MPIE_BIT] <= 1'b1;
        if (U_MODE) begin
          priv           <= mstatus[12:11];            // restore interrupted priv
          mstatus[12:11] <= 2'b00;                      // MPP = U (least privilege)
          if (mstatus[12:11] != 2'b11) mstatus[17] <= 1'b0;  // MRET to <M clears MPRV
        end else mstatus[12:11] <= 2'b11;
      end else if (csr_we) begin
        if (PMP_REGIONS > 0 && is_pmpaddr) begin
          // a locked entry is immutable unless mseccfg.RLB (ePMP)
          // unimplemented entries read 0 (software counts regions this way);
          // a locked TOR entry also locks the address below it (its lower bound)
          if ((int'(csr_addr[3:0]) < PMP_REGIONS) &&
              ((!pmpcfg_r[csr_addr[3:0]*8 + 7] && !tor_above_locked) || rlb))
            pmpaddr_r[csr_addr[3:0]*32 +: 32] <= csr_wdata;
        end
        else if (PMP_REGIONS > 0 && is_pmpcfg) begin
          for (jb = 0; jb < 4; jb = jb + 1)
            if ((int'(csr_addr[1:0])*4 + jb < PMP_REGIONS) &&
                (!pmpcfg_r[(csr_addr[1:0]*4 + jb)*8 + 7] || rlb) &&   // per-entry lock
                !(mseccfg[0] && !rlb && mml_blocked(csr_wdata[jb*8 +: 8])))
              // bits 6:5 are reserved; R=0,W=1 is reserved unless MML gives it a meaning
              pmpcfg_r[(csr_addr[1:0]*4 + jb)*8 +: 8] <=
                {csr_wdata[jb*8+7], 2'b00, csr_wdata[jb*8+2 +: 3],
                 csr_wdata[jb*8+1] & (csr_wdata[jb*8] | mseccfg[0]), csr_wdata[jb*8]};
        end
        else if (PMP_REGIONS > 0 && csr_addr == 12'h747) begin    // mseccfg
          mseccfg[0] <= mseccfg[0] | csr_wdata[0];   // MML  sticky
          mseccfg[1] <= mseccfg[1] | csr_wdata[1];   // MMWP sticky
          if (rlb || !any_locked)                     // RLB (Smepmp lock rule)
            mseccfg[2] <= csr_wdata[2];
        end
        else unique case (csr_addr)
          CSR_MSTATUS  : begin
            // Implemented fields only (no S-mode, no FP): the others read 0.
            mstatus <= csr_wdata & (U_MODE ? (32'h0002_1888 | (32'(TW_BIT) << 21)) : 32'h0000_1888);
            // MPP WARL: an unimplemented mode (S=01, reserved=10) keeps the old value
            if (csr_wdata[12:11] == 2'b01 || csr_wdata[12:11] == 2'b10)
              mstatus[12:11] <= mstatus[12:11];
          end
          CSR_MIE      : mie      <= csr_wdata & MIE_MASK;
          default      : /* read-only or unimplemented: ignore */ ;
        endcase
      end
    end
  end
endmodule
